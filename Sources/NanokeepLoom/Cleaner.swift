import Foundation
import LoomCore

enum CleanupSource {
    case children(String, notApple: Bool = false)
    case installers(String)
    case temporary
    case sessions(String)
}

struct CleanupSpec {
    var id: String
    var title: String
    var desc: String
    var note: String
    var icon: String
    var selected = true
    var forever = false
    var minimumAge: TimeInterval = 0
    var sources: [CleanupSource]
}

let cleanupSpecs: [CleanupSpec] = [
    CleanupSpec(id: "caches", title: "Caches", desc: "Apps make them again as they need them", note: "Open apps may rebuild some of them right away.",
                icon: "archivebox", sources: [.children("Library/Caches", notApple: true)]),
    CleanupSpec(id: "packages", title: "Package Caches", desc: "Downloads package managers fetch again as they install", note: "The next install downloads these packages again.",
                icon: "shippingbox", selected: false,
                sources: [".npm/_cacache", ".bun/install/cache", ".cache/uv", ".cache/zig", ".cargo/registry/cache", ".gradle/caches"].map { .children($0) }),
    CleanupSpec(id: "developer", title: "Developer", desc: "Xcode's builds, previews and simulator caches", note: "Xcode builds from scratch the next time.",
                icon: "hammer", selected: false,
                sources: ["Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/Xcode/macOS DeviceSupport",
                          "Library/Developer/Xcode/UserData/Previews", "Library/Developer/CoreSimulator/Caches"].map { .children($0) }),
    CleanupSpec(id: "agents", title: "Agent Sessions", desc: "Claude Code's and Codex's sessions over a month old", note: "You can't resume these conversations after they go.",
                icon: "bubble.left.and.bubble.right", selected: false, minimumAge: 30 * 86400,
                sources: [.sessions(".claude/projects"), .sessions(".codex/sessions"), .sessions(".codex/archived_sessions")]),
    CleanupSpec(id: "installers", title: "Installers", desc: "Disk images and packages left in Downloads", note: "Download them again to install the apps again.",
                icon: "arrow.down.circle", selected: false, sources: [.installers("Downloads")]),
    CleanupSpec(id: "logs", title: "Logs", desc: "Apps' logs and crash reports", note: "Crash reports you have not sent go too.",
                icon: "doc.text", sources: [.children("Library/Logs")]),
    CleanupSpec(id: "temporary", title: "Temporary Files", desc: "Left by apps, unchanged for three days", note: "Only files nothing changed for three days.",
                icon: "clock", minimumAge: 3 * 86400, sources: [.temporary]),
    CleanupSpec(id: "trash", title: "Trash", desc: "Deleted for good", note: "What is in the Trash is deleted for good.",
                icon: "trash", selected: false, forever: true, sources: [.children(".Trash")]),
]

struct CleanupItem {
    var path: String
    var name: String
    var bytes: UInt64
    var files: Int
    var newest: Date
}

struct CleanupCategory {
    var spec: CleanupSpec
    var items: [CleanupItem] = []
    var measured = false
    var selected: Bool
    var open = false
    var skipped: Set<String> = []

    var chosen: [CleanupItem] { items.filter { !skipped.contains($0.path) } }
    var bytes: UInt64 { items.reduce(0) { $0 + $1.bytes } }
    var files: Int { items.reduce(0) { $0 + $1.files } }
    var newest: Date? { items.map(\.newest).max() }
}

enum CleanupPhase: String {
    case idle, scanning, found, cleaning
}

private let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "iso", "xip"]

func measureTree(_ url: URL) -> (bytes: UInt64, files: Int, newest: Date) {
    let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey, .contentModificationDateKey]
    var bytes: UInt64 = 0
    var files = 0
    var newest = Date.distantPast
    func add(_ values: URLResourceValues?) {
        guard let values, values.isRegularFile == true else { return }
        bytes += UInt64(values.totalFileAllocatedSize ?? 0)
        files += 1
        if let date = values.contentModificationDate, date > newest { newest = date }
    }
    add(try? url.resourceValues(forKeys: Set(keys)))
    if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: { _, _ in true }) {
        for case let child as URL in walker { add(try? child.resourceValues(forKeys: Set(keys))) }
    }
    if newest == .distantPast { newest = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date() }
    return (bytes, files, newest)
}

private func children(_ url: URL) -> [URL] {
    (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [])) ?? []
}

func scanCategory(_ spec: CleanupSpec, home: URL, now: Date) -> [CleanupItem] {
    var urls: [URL] = []
    for source in spec.sources {
        switch source {
        case let .children(path, notApple):
            urls += children(home.appendingPathComponent(path)).filter { !notApple || !$0.lastPathComponent.hasPrefix("com.apple.") }
        case let .installers(path):
            urls += children(home.appendingPathComponent(path)).filter { installerExtensions.contains($0.pathExtension.lowercased()) }
        case .temporary:
            urls += children(FileManager.default.temporaryDirectory).filter { !$0.lastPathComponent.hasPrefix("com.apple.") }
        case let .sessions(path):
            let walker = FileManager.default.enumerator(at: home.appendingPathComponent(path), includingPropertiesForKeys: [.isRegularFileKey])
            while let url = walker?.nextObject() as? URL {
                if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { urls.append(url) }
            }
        }
    }
    return urls.compactMap { url in
        let size = measureTree(url)
        if spec.minimumAge > 0, now.timeIntervalSince(size.newest) < spec.minimumAge { return nil }
        if size.files == 0, size.bytes == 0 { return nil }
        return CleanupItem(path: url.path, name: url.lastPathComponent, bytes: size.bytes, files: size.files, newest: size.newest)
    }.sorted { $0.bytes > $1.bytes }
}

func ago(_ date: Date, now: Date = Date()) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    if seconds < 60 { return "Just now" }
    if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
    if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
    return "\(Int(seconds / 86400))d ago"
}

final class Cleaner {
    var categories = cleanupSpecs.map { CleanupCategory(spec: $0, selected: $0.selected) }
    var phase = CleanupPhase.idle
    var scannedAt: Date?
    var doing = ""
    private let home = URL(fileURLWithPath: NSHomeDirectory())
    private let queue = DispatchQueue(label: "nanokeep.cleaner", qos: .utility)

    var found: UInt64 { categories.reduce(0) { $0 + $1.bytes } }
    var chosen: [CleanupItem] { categories.filter(\.selected).flatMap(\.chosen) }

    func scan(update: @escaping () -> Void) {
        guard phase != .scanning, phase != .cleaning else { return }
        phase = .scanning
        for index in categories.indices {
            categories[index].items = []
            categories[index].measured = false
            categories[index].skipped = []
        }
        update()
        let specs = categories.map(\.spec)
        let home = home
        queue.async {
            let now = Date()
            for (index, spec) in specs.enumerated() {
                DispatchQueue.main.async {
                    self.doing = spec.title
                    update()
                }
                let items = scanCategory(spec, home: home, now: now)
                DispatchQueue.main.async {
                    self.categories[index].items = items
                    self.categories[index].measured = true
                    update()
                }
            }
            DispatchQueue.main.async {
                self.phase = .found
                self.doing = ""
                self.scannedAt = Date()
                update()
            }
        }
    }

    func clean(done: @escaping (_ freed: UInt64, _ failed: Int) -> Void) {
        guard phase == .found else { return }
        let work = categories.filter(\.selected).flatMap { category in category.chosen.map { ($0, category.spec.forever) } }
        phase = .cleaning
        queue.async {
            var freed: UInt64 = 0
            var failed = 0
            for (item, forever) in work {
                let url = URL(fileURLWithPath: item.path)
                do {
                    if forever { try FileManager.default.removeItem(at: url) } else { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
                    freed += item.bytes
                } catch {
                    failed += 1
                }
            }
            DispatchQueue.main.async {
                self.phase = .idle
                done(freed, failed)
            }
        }
    }

    func value(diskFree: UInt64) -> Value {
        var rows: [Value] = []
        for category in categories {
            let empty = category.measured && category.items.isEmpty
            rows.append([
                "id": .string("c:\(category.spec.id)"),
                "header": true,
                "category": .string(category.spec.id),
                "title": .string(category.spec.title),
                "desc": .string(category.spec.desc),
                "note": .string(category.spec.note),
                "icon": .string(category.spec.icon),
                "selected": .bool(category.selected),
                "open": .bool(category.open && !category.items.isEmpty),
                "empty": .bool(!category.measured || empty),
                "skipped": false,
                "size": .string(category.measured && !empty ? bytes(category.bytes) : "–"),
                "files": .string(category.measured && !empty ? "\(category.files)" : "–"),
                "modified": .string(category.newest.map { ago($0) } ?? "–"),
            ])
            guard category.open else { continue }
            for item in category.items.prefix(500) {
                rows.append([
                    "id": .string("i:\(item.path)"),
                    "header": false,
                    "category": .string(category.spec.id),
                    "title": .string(item.name),
                    "desc": .string(item.path),
                    "note": "",
                    "icon": "",
                    "selected": .bool(category.selected),
                    "open": false,
                    "empty": false,
                    "skipped": .bool(category.skipped.contains(item.path)),
                    "size": .string(bytes(item.bytes)),
                    "files": .string("\(item.files)"),
                    "modified": .string(ago(item.newest)),
                ])
            }
        }
        let found = self.found
        let whole = Double(max(1, found + diskFree))
        var bars: [Value] = categories.filter { $0.bytes > 0 }.map {
            ["id": .string($0.spec.id), "title": .string($0.spec.title), "value": .string(bytes($0.bytes)), "share": .double(Double($0.bytes) / whole)]
        }
        bars.append(["id": "free", "title": "Free", "value": .string(bytes(diskFree)), "share": .double(Double(diskFree) / whole)])
        let chosen = self.chosen
        let chosenBytes = chosen.reduce(UInt64(0)) { $0 + $1.bytes }
        let when = scannedAt.map { " · \(ago($0))" } ?? ""
        return [
            "phase": .string(phase.rawValue),
            "doing": .string(doing),
            "found": .string(phase == .idle && scannedAt == nil ? "" : bytes(found)),
            "badge": .string(scannedAt == nil ? "" : bytes(found)),
            "summary": .string(phase == .idle && scannedAt == nil ? "Not scanned yet" : "\(bytes(found)) to clean\(when)"),
            "chosen": .string(bytes(chosenBytes)),
            "chosenCount": .int(chosen.count),
            "bars": .list(bars),
            "rows": .list(rows),
        ]
    }
}
