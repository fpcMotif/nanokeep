import AppKit
import LoomCompiler
import LoomCore
import LoomUI

let arguments = CommandLine.arguments
func argument(_ flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}
let measureSeconds = argument("--measure").flatMap(Int.init)
let shotPath = argument("--shot")
let startPage = argument("--page")
let forcedAppearance = argument("--appearance")
let windowSize = NSSize(width: 1100, height: 720)

guard let url = Bundle.module.url(forResource: "Nanokeep", withExtension: "loom"),
      let source = try? String(contentsOf: url, encoding: .utf8)
else {
    FileHandle.standardError.write(Data("nanokeep-loom: Nanokeep.loom is missing\n".utf8))
    exit(1)
}

func uptimeText(_ seconds: Int) -> String {
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)m" }
    if minutes < 24 * 60 { return "\(minutes / 60)h \(minutes % 60)m" }
    return "\(minutes / (24 * 60))d \((minutes / 60) % 24)h"
}

final class Controller {
    let view: LoomView
    let sampler = Sampler()
    let ownUID = getuid()
    let ownPID = getpid()
    let boot = bootTime()
    let queue = DispatchQueue(label: "nanokeep.sampler", qos: .utility)
    var options = TableOptions()
    var table = Table()
    var expanded: Set<String> = []
    var samples: [ProcessSample] = []
    let metrics = MetricsSampler()
    var reading = MachineReading()
    var history = History()
    var everyone = Table()
    var range = 3
    var paused = false
    let cleaner = Cleaner()
    let inventory = Inventory()
    let facts = MachineFacts()
    var chip: String { facts.chip }
    var accessPoll: Timer?
    var toastClear: DispatchWorkItem?

    init(view: LoomView) {
        self.view = view
        options.uid = ownUID
        view.onEmit = { [weak self] name, values in self?.handle(name, values) }
        view.publish("machine", .string(facts.name))
        view.publish("chip", .string(chip))
    }

    func sample(then done: (() -> Void)? = nil) {
        if paused {
            done?()
            return
        }
        queue.async {
            let samples = self.sampler.read()
            let reading = self.metrics.read()
            DispatchQueue.main.async {
                self.samples = samples
                self.reading = reading
                self.record()
                self.publish()
                done?()
            }
        }
    }

    func record() {
        let memory = reading.memory
        history.append(HistoryPoint(
            time: ProcessInfo.processInfo.systemUptime,
            cpu: reading.cpu,
            memory: Double(memory.used) / Double(max(1, memory.total)) * 100,
            gpu: reading.gpu.utilization,
            disk: reading.diskRead + reading.diskWrite,
            network: reading.netIn + reading.netOut,
            power: samples.reduce(0) { $0 + $1.power }
        ))
    }

    func publish() {
        table.build(samples, options)
        everyone.build(samples, TableOptions(show: .all, uid: ownUID))
        let memory = reading.memory
        view.publish("rows", table.rows(expanded: expanded, uid: ownUID))
        view.publish("total", .int(samples.count))
        view.publish("shownCount", .int(table.shown))
        view.publish("groupCount", .int(table.groups.count))
        view.publish("cpu", .string(String(format: "%.1f%%", reading.cpu)))
        view.publish("memory", .string(bytes(memory.used)))
        view.publish("cpuShare", .string(percent(reading.cpu)))
        view.publish("memoryShare", .string(percent(Double(memory.used) / Double(max(1, memory.total)) * 100)))
        view.publish("gpuShare", .string(percent(reading.gpu.utilization)))
        view.publish("diskRate", .string(rate(reading.diskRead + reading.diskWrite)))
        view.publish("netRate", .string(rate(reading.netIn + reading.netOut)))
        view.publish("overview", overviewValue(OverviewInput(reading: reading, history: history, range: range, chip: chip, groups: everyone.groups)))
        let uptime = uptimeText(Int(Date().timeIntervalSince1970) - boot)
        view.publish("uptime", .string(uptime))
        view.publish("details", detailsValue(DetailInput(reading: reading, history: history, range: range, facts: facts, groups: everyone.groups,
                                                         processes: samples.count, threads: samples.reduce(0) { $0 + Int($1.threads) }, uptime: uptime, power: powerSource())))
        view.publish("about", aboutValue(facts, reading: reading, boot: boot, uptime: uptime, processes: samples.count))
        view.publish("fullDiskAccess", .bool(fullDiskAccessGranted()))
        view.publish("cleanup", cleaner.value(diskFree: reading.diskFree))
        view.publish("apps", inventory.value())
        view.updateNow()
    }

    func publishCleanup() {
        view.publish("cleanup", cleaner.value(diskFree: reading.diskFree))
        view.updateNow()
    }

    func publishApps() {
        view.publish("apps", inventory.value())
        view.updateNow()
    }

    func requestFullDiskAccess() {
        let settings = ["x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
                        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]
        if !settings.contains(where: { URL(string: $0).map { NSWorkspace.shared.open($0) } ?? false }) {
            showToast("Couldn't open Privacy & Security")
        }
        accessPoll?.invalidate()
        accessPoll = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self, fullDiskAccessGranted() else { return }
            timer.invalidate()
            self.showToast("Full Disk Access is on")
            self.view.publish("fullDiskAccess", true)
            self.cleaner.scan { [weak self] in self?.publishCleanup() }
        }
    }

    func handleSystemPages(_ name: String, _ values: [Value]) -> Bool {
        let first: String? = if case let .string(text)? = values.first { text } else { nil }
        switch (name, first) {
        case ("page", "apps"?):
            if !inventory.loaded { inventory.load { [weak self] in self?.publishApps() } }
        case ("scan", _):
            cleaner.scan { [weak self] in self?.publishCleanup() }
        case ("clean", _):
            cleaner.clean { [weak self] freed, failed in
                guard let self else { return }
                self.showToast(failed > 0 ? "Cleaned \(bytes(freed)), \(failed) items couldn't go" : "Cleaned \(bytes(freed))")
                self.cleaner.scan { [weak self] in self?.publishCleanup() }
            }
        case let ("cleanup-select", id?):
            if let index = cleaner.categories.firstIndex(where: { $0.spec.id == id }) { cleaner.categories[index].selected.toggle() }
        case let ("cleanup-open", id?):
            if let index = cleaner.categories.firstIndex(where: { $0.spec.id == id }) { cleaner.categories[index].open.toggle() }
        case let ("cleanup-skip", path?):
            if let index = cleaner.categories.firstIndex(where: { $0.items.contains { $0.path == path } }) {
                if cleaner.categories[index].skipped.remove(path) == nil { cleaner.categories[index].skipped.insert(path) }
            }
        case let ("apps-query", text?):
            inventory.query = text
        case let ("apps-sort", key?):
            inventory.sort = AppSort(rawValue: key) ?? .name
            if values.count > 1, case let .bool(reversed) = values[1] { inventory.reversed = reversed }
        case ("reload", _):
            inventory.load { [weak self] in self?.publishApps() }
        case let ("uninstall", path?):
            showToast(inventory.remove(path))
        case let ("reveal", path?):
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case ("allow-access", _):
            requestFullDiskAccess()
        default:
            return false
        }
        return true
    }

    func handle(_ name: String, _ values: [Value]) {
        if handleSystemPages(name, values) {
            publishCleanup()
            publishApps()
            return
        }
        switch (name, values.first) {
        case let ("query", .string(text)?):
            options.query = text
        case let ("show", .int(index)?):
            options.show = Show(rawValue: index) ?? .mine
        case let ("sort", .string(key)?):
            options.sort = Sort(rawValue: key) ?? .memory
            if values.count > 1, case let .bool(reversed) = values[1] { options.reversed = reversed }
        case let ("range", .int(index)?):
            range = index
        case let ("pause", .bool(flag)?):
            paused = flag
        case let ("toggle", .string(key)?):
            if expanded.contains(key) { expanded.remove(key) } else { expanded.insert(key) }
        case let ("quit", .string(id)?):
            var force = false
            if values.count > 1, case let .bool(flag) = values[1] { force = flag }
            quit(id, force: force)
        default:
            return
        }
        publish()
    }

    func quit(_ id: String, force: Bool) {
        let targets: [ProcessSample]
        var title: String
        if id.hasPrefix("p:"), let pid = Int32(id.dropFirst(2)), let found = samples.first(where: { $0.pid == pid }) {
            targets = [found]
            title = found.name
        } else if id.hasPrefix("g:"), let group = table.group(String(id.dropFirst(2))) {
            targets = group.members
            title = group.name
        } else {
            return
        }
        var failed = 0
        for target in targets {
            if target.pid == ownPID || target.uid != ownUID {
                failed += 1
                continue
            }
            if !force, !target.bundle.isEmpty, let app = NSRunningApplication(processIdentifier: target.pid) {
                if !app.terminate() { failed += 1 }
            } else if kill(target.pid, force ? SIGKILL : SIGTERM) != 0, errno != ESRCH {
                failed += 1
            }
        }
        if failed > 0 {
            title = targets.count == 1 ? "Couldn't quit \(title)" : "Couldn't quit \(failed) of \(targets.count)"
        } else {
            title = force ? "Force quit \(title)" : "Asked to quit \(title)"
        }
        showToast(title)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.sample() }
    }

    func showToast(_ text: String) {
        toastClear?.cancel()
        view.publish("toast", .string(text))
        let clear = DispatchWorkItem { [weak self] in
            self?.view.publish("toast", .string(""))
            self?.view.updateNow()
        }
        toastClear = clear
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: clear)
    }
}

final class AppearanceObserver: NSObject {
    let view: LoomView
    var observation: NSKeyValueObservation?

    init(view: LoomView) {
        self.view = view
        super.init()
        observation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] app, _ in
            guard let self, forcedAppearance == nil else { return }
            self.view.theme = nanokeepTheme(for: app.effectiveAppearance)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(measureSeconds == nil && shotPath == nil ? .regular : .accessory)
let beforeWindow = ownFootprint()
let document = try LoomCompiler.compile(source)
let origin = measureSeconds == nil && shotPath == nil ? NSPoint(x: 160, y: 140) : NSPoint(x: -12000, y: -12000)
let window = NSWindow(contentRect: NSRect(origin: origin, size: windowSize), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
window.title = "nanokeep"
window.titleVisibility = .hidden
window.titlebarAppearsTransparent = true
window.isMovableByWindowBackground = true
window.minSize = NSSize(width: 860, height: 520)
window.isReleasedWhenClosed = false
let initialTheme = forcedAppearance == "dark" ? nanokeepDark : forcedAppearance == "light" ? nanokeepLight : nanokeepTheme(for: NSApp.effectiveAppearance)
var initialState: [String: Value] = [:]
if let startPage { initialState["page"] = .string(startPage) }
let view = LoomView(document: document, theme: initialTheme, initialState: initialState, frame: NSRect(origin: .zero, size: windowSize))
window.contentView = view
window.orderFrontRegardless()
if measureSeconds == nil, shotPath == nil { app.activate() }

let controller = Controller(view: view)
let appearance = AppearanceObserver(view: view)
if let startPage { controller.handle("page", [.string(startPage)]) }
var steady: [UInt64] = []
var tick = 0

func step() {
    controller.sample {
        tick += 1
        guard let seconds = measureSeconds else { return }
        if tick > 3 { steady.append(ownFootprint().now) }
        if tick >= seconds {
            let end = ownFootprint()
            let floor = steady.min() ?? end.now
            let mean = steady.isEmpty ? Double(end.now) : Double(steady.reduce(0, +)) / Double(steady.count)
            print(String(format: "{\"before_window_mb\": %.2f, \"idle_mb\": %.2f, \"idle_mean_mb\": %.2f, \"peak_mb\": %.2f, \"processes\": %d}",
                         Double(beforeWindow.now) / 1_048_576, Double(floor) / 1_048_576, mean / 1_048_576, Double(end.peak) / 1_048_576, controller.samples.count))
            exit(0)
        }
    }
}

if let shotPath {
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", shotPath]
        try? capture.run()
        capture.waitUntilExit()
        exit(capture.terminationStatus)
    }
}

step()
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in step() }
app.run()
