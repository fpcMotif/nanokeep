import AppKit
import CoreServices
import LoomCore

struct InstalledApp {
    var path: String
    var name: String
    var version: String
    var kind: String
    var appStore: Bool
    var lastOpened: Date?
    var bytes: UInt64?
}

enum AppSort: String {
    case name, version, size, kind, opened, source
}

private func architecture(_ bundle: Bundle?) -> String {
    let found = Set((bundle?.executableArchitectures ?? []).map(\.intValue))
    let arm = found.contains(NSBundleExecutableArchitectureARM64)
    let intel = found.contains(NSBundleExecutableArchitectureX86_64)
    return arm && intel ? "Universal" : arm ? "Apple silicon" : intel ? "Intel" : "–"
}

private func lastUsed(_ path: String) -> Date? {
    guard let item = MDItemCreate(kCFAllocatorDefault, path as CFString) else { return nil }
    guard let date = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date, date.timeIntervalSinceReferenceDate > 0 else { return nil }
    return date
}

func listApps(_ roots: [URL]) -> [InstalledApp] {
    var found: [InstalledApp] = []
    var queue = roots.map { ($0, 1) }
    while !queue.isEmpty {
        let (folder, depth) = queue.removeFirst()
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        for url in entries {
            if url.pathExtension == "app" {
                let bundle = Bundle(url: url)
                let info = bundle?.infoDictionary ?? [:]
                let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String ?? url.deletingPathExtension().lastPathComponent
                let version = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"] as? String ?? ""
                let receipt = url.appendingPathComponent("Contents/_MASReceipt/receipt").path
                found.append(InstalledApp(path: url.path, name: name, version: version, kind: architecture(bundle),
                                          appStore: FileManager.default.fileExists(atPath: receipt), lastOpened: lastUsed(url.path)))
            } else if depth > 0, (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                queue.append((url, depth - 1))
            }
        }
    }
    return found
}

final class Inventory {
    var apps: [InstalledApp] = []
    var loaded = false
    var loading = false
    var query = ""
    var sort = AppSort.name
    var reversed = false
    private let roots = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Applications")]
    private let queue = DispatchQueue(label: "nanokeep.apps", qos: .utility)
    private var generation = 0

    func load(update: @escaping () -> Void) {
        guard !loading else { return }
        loading = true
        generation += 1
        let generation = generation
        let roots = roots
        update()
        queue.async {
            let listed = listApps(roots)
            DispatchQueue.main.async {
                guard generation == self.generation else { return }
                self.apps = listed
                self.loaded = true
                self.loading = false
                update()
            }
            for app in listed {
                let size = measureTree(URL(fileURLWithPath: app.path)).bytes
                DispatchQueue.main.async {
                    guard generation == self.generation, let index = self.apps.firstIndex(where: { $0.path == app.path }) else { return }
                    self.apps[index].bytes = size
                    update()
                }
            }
        }
    }

    func remove(_ path: String) -> String {
        guard let app = apps.first(where: { $0.path == path }) else { return "Couldn't find that app" }
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.path == path }) {
            return "\(app.name) is open. Quit it first, then uninstall it."
        }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
        } catch {
            return "Couldn't move \(app.name) to the Trash"
        }
        apps.removeAll { $0.path == path }
        return "Moved \(app.name) to the Trash"
    }

    private func ordered() -> [InstalledApp] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = needle.isEmpty ? apps : apps.filter { $0.name.lowercased().contains(needle) }
        let ascending: [InstalledApp] = shown.sorted { a, b in
            switch sort {
            case .name: return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            case .version: return a.version.compare(b.version, options: .numeric) == .orderedAscending
            case .size: return (a.bytes ?? 0) < (b.bytes ?? 0)
            case .kind: return a.kind < b.kind
            case .opened: return (a.lastOpened ?? .distantPast) < (b.lastOpened ?? .distantPast)
            case .source: return a.appStore && !b.appStore
            }
        }
        let descendingFirst = sort == .size || sort == .opened
        return descendingFirst != reversed ? ascending.reversed() : ascending
    }

    func value() -> Value {
        let rows: [Value] = ordered().map { app in
            [
                "id": .string(app.path),
                "name": .string(app.name),
                "version": .string(app.version.isEmpty ? "–" : app.version),
                "size": .string(app.bytes.map { bytes($0) } ?? "…"),
                "kind": .string(app.kind),
                "opened": .string(app.lastOpened.map { ago($0) } ?? "Never"),
                "source": .string(app.appStore ? "App Store" : "Other"),
            ]
        }
        let total = apps.reduce(UInt64(0)) { $0 + ($1.bytes ?? 0) }
        return [
            "loaded": .bool(loaded),
            "loading": .bool(loading),
            "count": .int(apps.count),
            "summary": .string("\(apps.count) apps · \(bytes(total))"),
            "rows": .list(rows),
        ]
    }
}
