import CoreServices
import Darwin
import Foundation

struct TreeSize {
    var bytes: UInt64 = 0
    var files: Int = 0
    var newest: Double = 0
}

enum Tree {
    static func measure(_ path: String) -> TreeSize {
        var size = TreeSize()
        guard let root = strdup(path) else { return size }
        defer { free(root) }
        var argv: [UnsafeMutablePointer<CChar>?] = [root, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return size }
        defer { fts_close(fts) }
        var linked = Set<UInt64>()
        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            if info == FTS_DP || info == FTS_DNR || info == FTS_ERR || info == FTS_NS || info == FTS_NSOK || info == FTS_DC {
                continue
            }
            guard let st = ent.pointee.fts_statp?.pointee else { continue }
            let modified = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
            size.newest = max(size.newest, modified)
            if info == FTS_D { continue }
            if st.st_nlink > 1 && !linked.insert(UInt64(st.st_ino)).inserted { continue }
            size.bytes += UInt64(max(0, st.st_blocks)) * 512
            if info == FTS_F { size.files += 1 }
        }
        return size
    }

    static func measureAll(_ paths: [String]) -> [TreeSize] {
        var out = [TreeSize](repeating: TreeSize(), count: paths.count)
        out.withUnsafeMutableBufferPointer { buffer in
            let base = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: paths.count) { i in
                base[i] = measure(paths[i])
            }
        }
        return out
    }
}

enum Git {
    static func run(_ args: [String]) -> (code: Int32, out: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}

enum Removal {
    static func perform(_ request: RemovalRequest) async -> RemovalOutcome {
        await Task.detached(priority: .userInitiated) { execute(request) }.value
    }

    static func execute(_ request: RemovalRequest) -> RemovalOutcome {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.standardizedFileURL.path
        var moved: UInt64 = 0
        var deleted: UInt64 = 0
        var failed = 0
        for item in request.items {
            guard allowed(item.path, home: home) else {
                failed += 1
                continue
            }
            let url = URL(fileURLWithPath: item.path)
            do {
                if item.forever {
                    try fm.removeItem(at: url)
                    deleted += item.bytes
                } else {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                    moved += item.bytes
                }
            } catch {
                failed += 1
            }
        }
        for tree in request.worktrees {
            guard allowed(tree.path, home: home), allowed(tree.repo, home: home) else {
                failed += 1
                continue
            }
            if let done = Git.run(["-C", tree.repo, "worktree", "remove", tree.path]), done.code == 0 {
                deleted += tree.bytes
            } else {
                failed += 1
            }
        }
        return RemovalOutcome(id: request.id, moved: moved, deleted: deleted, failed: failed)
    }

    static func allowed(_ path: String, home: String) -> Bool {
        guard path.hasPrefix("/") else { return false }
        let standard = URL(fileURLWithPath: path).standardizedFileURL.path
        return standard != home && standard.hasPrefix(home + "/")
    }
}

enum AppInventory {
    static let folderDepth = 1

    static func list(dirs: [URL]) -> [AppEntry] {
        var apps: [AppEntry] = []
        for dir in dirs { listDir(dir.path, depth: folderDepth, into: &apps) }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func measure(_ apps: [AppEntry]) -> [AppEntry] {
        let sizes = Tree.measureAll(apps.map(\.path))
        return zip(apps, sizes).map { app, size in
            AppEntry(path: app.path, name: app.name, version: app.version, kind: app.kind, appStore: app.appStore, lastOpened: app.lastOpened, size: size.bytes)
        }
    }

    static func listDir(_ dir: String, depth: Int, into apps: inout [AppEntry]) {
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        guard let children = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: []) else { return }
        for child in children {
            let name = child.lastPathComponent
            if name.isEmpty || name.hasPrefix(".") { continue }
            guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true else { continue }
            let path = dir + "/" + name
            if name.hasSuffix(".app") {
                apps.append(entry(path))
            } else if depth > 0 {
                listDir(path, depth: depth - 1, into: &apps)
            }
        }
    }

    static func entry(_ path: String) -> AppEntry {
        let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any] ?? [:]
        let base = (path as NSString).lastPathComponent
        let fallback = base.hasSuffix(".app") ? String(base.dropLast(4)) : base
        let name = firstString(info, ["CFBundleDisplayName", "CFBundleName"]) ?? fallback
        let version = firstString(info, ["CFBundleShortVersionString", "CFBundleVersion"]) ?? ""
        var kind = "–"
        if let exe = info["CFBundleExecutable"] as? String {
            kind = kindOf(readHeader(path + "/Contents/MacOS/" + exe))
        }
        let appStore = FileManager.default.fileExists(atPath: path + "/Contents/_MASReceipt/receipt")
        return AppEntry(path: path, name: name, version: version, kind: kind, appStore: appStore, lastOpened: lastOpened(path), size: nil)
    }

    static func firstString(_ info: [String: Any], _ keys: [String]) -> String? {
        for key in keys {
            if let s = info[key] as? String, !s.isEmpty { return s }
        }
        return nil
    }

    static func lastOpened(_ path: String) -> Double? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, URL(fileURLWithPath: path) as CFURL),
              let value = MDItemCopyAttribute(item, kMDItemLastUsedDate),
              let date = value as? Date else { return nil }
        return date.timeIntervalSince1970
    }

    static func readHeader(_ path: String) -> [UInt8] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        return [UInt8]((try? handle.read(upToCount: 512)) ?? Data())
    }

    static func kindOf(_ h: [UInt8]) -> String {
        let cpuArm: UInt32 = 0x0100000c
        let cpuX86: UInt32 = 0x01000007
        guard h.count >= 8 else { return "–" }
        func little(_ at: Int) -> UInt32 { UInt32(h[at]) | UInt32(h[at + 1]) << 8 | UInt32(h[at + 2]) << 16 | UInt32(h[at + 3]) << 24 }
        func big(_ at: Int) -> UInt32 { UInt32(h[at]) << 24 | UInt32(h[at + 1]) << 16 | UInt32(h[at + 2]) << 8 | UInt32(h[at + 3]) }
        if little(0) == 0xfeedfacf {
            let cpu = little(4)
            return archKind(arm: cpu == cpuArm, x86: cpu == cpuX86)
        }
        let magic = big(0)
        guard magic == 0xcafebabe || magic == 0xcafebabf else { return "–" }
        let count = Int(min(big(4), 16))
        let step = magic == 0xcafebabf ? 32 : 20
        var arm = false
        var x86 = false
        for i in 0..<count {
            let off = 8 + i * step
            if off + 4 > h.count { break }
            let cpu = big(off)
            arm = arm || cpu == cpuArm
            x86 = x86 || cpu == cpuX86
        }
        return archKind(arm: arm, x86: x86)
    }

    static func archKind(arm: Bool, x86: Bool) -> String {
        if arm && x86 { return "Universal" }
        if arm { return "Apple silicon" }
        if x86 { return "Intel" }
        return "–"
    }
}

enum CleanupScanner {
    enum Filter { case any, notApple, installer }
    enum Source {
        case children(String, Filter)
        case temp
        case sessions(String)
        case worktrees
    }
    struct Spec {
        let kind: String
        let doing: String
        let minAge: Double?
        let sources: [Source]
    }

    static let day: Double = 86_400

    static let specs: [Spec] = [
        Spec(kind: "caches", doing: "Measuring caches…", minAge: nil, sources: [.children("Library/Caches", .notApple)]),
        Spec(kind: "packages", doing: "Measuring package caches…", minAge: nil, sources: [
            .children(".npm/_cacache", .any),
            .children(".bun/install/cache", .any),
            .children(".cache/uv", .any),
            .children(".cache/zig", .any),
            .children(".cargo/registry/cache", .any),
            .children(".gradle/caches", .any),
        ]),
        Spec(kind: "developer", doing: "Measuring git worktrees…", minAge: nil, sources: [
            .children("Library/Developer/Xcode/DerivedData", .any),
            .children("Library/Developer/Xcode/iOS DeviceSupport", .any),
            .children("Library/Developer/Xcode/macOS DeviceSupport", .any),
            .children("Library/Developer/Xcode/UserData/Previews", .any),
            .children("Library/Developer/CoreSimulator/Caches", .any),
            .worktrees,
        ]),
        Spec(kind: "agents", doing: "Looking through agent sessions…", minAge: 30 * day, sources: [
            .sessions(".claude/projects"),
            .sessions(".codex/sessions"),
            .sessions(".codex/archived_sessions"),
        ]),
        Spec(kind: "installers", doing: "Looking for installers in Downloads…", minAge: nil, sources: [.children("Downloads", .installer)]),
        Spec(kind: "logs", doing: "Measuring logs…", minAge: nil, sources: [.children("Library/Logs", .any)]),
        Spec(kind: "temporary", doing: "Measuring temporary files…", minAge: 3 * day, sources: [.temp]),
        Spec(kind: "trash", doing: "Measuring the Trash…", minAge: nil, sources: [.children(".Trash", .any)]),
    ]

    static let maxSessionDepth = 4
    static let repoDepth = 2
    static let worktreeRoots = ["devv", "Developer", "Projects", "projects", "code", "Code", "src", "work", "repos", "git", "GitHub", "github", "Documents/GitHub", ".codex/worktrees", ".claude/worktrees"]
    static let skippedDirs: Set<String> = ["node_modules", "target", "zig-out", "build", "dist", "vendor", "DerivedData", "Library", "Pods"]

    struct Found {
        let path: String
        let repo: String?
    }

    static func scan(home: URL, progress: @Sendable (String, [CleanupCategory]) -> Void) -> [CleanupCategory] {
        let homePath = home.standardizedFileURL.path
        var categories: [CleanupCategory] = []
        for (index, spec) in specs.enumerated() {
            categories.append(category(spec, home: homePath))
            let next = index + 1 < specs.count ? specs[index + 1].doing : ""
            progress(next, categories)
        }
        return categories
    }

    static func category(_ spec: Spec, home: String) -> CleanupCategory {
        var found: [Found] = []
        for source in spec.sources { found += list(source, home: home) }
        let sizes = Tree.measureAll(found.map(\.path))
        let now = Date().timeIntervalSince1970
        var items: [CleanupItem] = []
        for (f, size) in zip(found, sizes) {
            if size.bytes == 0 { continue }
            if let age = spec.minAge, now - size.newest < age { continue }
            let leaf = (f.path as NSString).lastPathComponent
            let name = f.repo.map { ($0 as NSString).lastPathComponent + "/" + leaf } ?? leaf
            items.append(CleanupItem(path: f.path, name: name, bytes: size.bytes, files: size.files, modified: size.newest, repo: f.repo))
        }
        items.sort { $0.bytes > $1.bytes }
        return CleanupCategory(kind: spec.kind, items: items)
    }

    static func list(_ source: Source, home: String) -> [Found] {
        switch source {
        case let .children(dir, filter):
            return children(home + "/" + dir, filter: filter)
        case .temp:
            var tmp = NSTemporaryDirectory()
            while tmp.count > 1 && tmp.hasSuffix("/") { tmp.removeLast() }
            if tmp.isEmpty { return [] }
            return children(tmp, filter: .notApple)
        case let .sessions(dir):
            var out: [Found] = []
            sessions(home + "/" + dir, depth: 0, into: &out)
            return out
        case .worktrees:
            return worktrees(home: home)
        }
    }

    static func keep(_ name: String, _ filter: Filter) -> Bool {
        if name == "." || name == ".." { return false }
        switch filter {
        case .any: return true
        case .notApple: return !name.hasPrefix("com.apple.")
        case .installer: return name.hasSuffix(".dmg") || name.hasSuffix(".pkg")
        }
    }

    static func names(_ dir: String) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
    }

    static func fileType(_ path: String) -> mode_t? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return st.st_mode & S_IFMT
    }

    static func children(_ dir: String, filter: Filter) -> [Found] {
        names(dir).filter { keep($0, filter) }.map { Found(path: dir + "/" + $0, repo: nil) }
    }

    static func sessions(_ dir: String, depth: Int, into out: inout [Found]) {
        for name in names(dir) where keep(name, .any) {
            let path = dir + "/" + name
            let type = fileType(path)
            if type == S_IFDIR && depth < maxSessionDepth {
                sessions(path, depth: depth + 1, into: &out)
            } else if type == S_IFREG && name.hasSuffix(".jsonl") {
                out.append(Found(path: path, repo: nil))
            }
        }
    }

    static func worktrees(home: String) -> [Found] {
        var repos: [String] = []
        for root in worktreeRoots { collectRepos(home + "/" + root, depth: repoDepth, into: &repos) }
        var seen = Set<String>()
        var out: [Found] = []
        for dir in repos {
            guard let listed = Git.run(["-C", dir, "worktree", "list", "--porcelain"]), listed.code == 0 else { continue }
            let entries = parseList(listed.out)
            guard entries.count > 1 else { continue }
            let main = entries[0].path
            guard seen.insert(main).inserted else { continue }
            for e in entries.dropFirst() where !e.locked && !e.prunable && !e.bare {
                guard FileManager.default.fileExists(atPath: e.path), isClean(e.path) else { continue }
                out.append(Found(path: e.path, repo: main))
            }
        }
        return out
    }

    struct WorktreeEntry {
        let path: String
        var locked = false
        var prunable = false
        var bare = false
    }

    static func parseList(_ text: String) -> [WorktreeEntry] {
        var out: [WorktreeEntry] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("worktree ") {
                out.append(WorktreeEntry(path: String(line.dropFirst("worktree ".count))))
                continue
            }
            guard !out.isEmpty else { continue }
            if line == "bare" { out[out.count - 1].bare = true }
            if line.hasPrefix("locked") { out[out.count - 1].locked = true }
            if line.hasPrefix("prunable") { out[out.count - 1].prunable = true }
        }
        return out
    }

    static func isClean(_ path: String) -> Bool {
        guard let status = Git.run(["-C", path, "status", "--porcelain"]) else { return false }
        return status.code == 0 && status.out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func collectRepos(_ dir: String, depth: Int, into out: inout [String]) {
        if access(dir + "/.git", F_OK) == 0 { out.append(dir) }
        if depth == 0 { return }
        for name in names(dir) {
            if name.isEmpty || name.hasPrefix(".") || skipped(name) { continue }
            let path = dir + "/" + name
            if fileType(path) != S_IFDIR { continue }
            collectRepos(path, depth: depth - 1, into: &out)
        }
    }

    static func skipped(_ name: String) -> Bool {
        skippedDirs.contains(name) || name.hasSuffix("-cache") || name == ".zig-cache"
    }
}
