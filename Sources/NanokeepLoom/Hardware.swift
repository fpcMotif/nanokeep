import AppKit
import IOKit
import IOKit.ps
import LoomCore

struct PowerSource {
    var adapter = true
    var battery: Int?
    var charging = false
}

func powerSource() -> PowerSource {
    var source = PowerSource()
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return source }
    if let kind = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String? { source.adapter = kind != kIOPSBatteryPowerValue }
    guard let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef], let first = list.first,
          let description = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any],
          let capacity = description[kIOPSCurrentCapacityKey] as? Int
    else { return source }
    let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
    source.battery = min(100, max(0, capacity * 100 / max(1, maximum)))
    source.charging = description[kIOPSIsChargingKey] as? Bool ?? false
    return source
}

func fullDiskAccessGranted() -> Bool {
    let descriptor = open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
    guard descriptor >= 0 else { return false }
    close(descriptor)
    return true
}

private func registryString(service: io_service_t, key: String) -> String? {
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    if let text = value as? String { return text }
    if let data = value as? Data { return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self) }
    return nil
}

struct MachineFacts {
    var name = Host.current().localizedName ?? "Mac"
    var product = registryString(service: IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("product")), key: "product-name") ?? "Mac"
    var model = sysctlString("hw.model") ?? "–"
    var chip = sysctlString("machdep.cpu.brand_string") ?? "Mac"
    var performanceCores = Int(sysctlValue("hw.perflevel0.logicalcpu", as: Int32.self))
    var efficiencyCores = Int(sysctlValue("hw.perflevel1.logicalcpu", as: Int32.self))
    var logicalCores = ProcessInfo.processInfo.activeProcessorCount
    var memory = sysctlValue("hw.memsize", as: UInt64.self)
    var arm = sysctlValue("hw.optional.arm64", as: Int32.self) == 1
    var build = sysctlString("kern.osversion") ?? "–"
    var kernel = "Darwin " + (sysctlString("kern.osrelease") ?? "")
    var serial = registryString(service: IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice")), key: kIOPlatformSerialNumberKey) ?? "–"

    var cores: String {
        performanceCores > 0 ? "\(performanceCores) Performance + \(efficiencyCores) Efficiency cores" : "\(logicalCores) cores"
    }

    var system: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return version.patchVersion > 0 ? "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)" : "macOS \(version.majorVersion).\(version.minorVersion)"
    }
}

private func row(_ id: String, _ label: String, _ value: String, share: Double = -1) -> Value {
    ["id": .string(id), "label": .string(label), "value": .string(value), "share": .double(share < 0 ? -1 : min(1, max(0, share)))]
}

private func panel(_ id: String, _ title: String, icon: String, note: String = "", rows: [Value]) -> Value {
    ["id": .string(id), "title": .string(title), "icon": .string(icon), "note": .string(note), "rows": .list(rows)]
}

private func axis(_ span: TimeInterval) -> [Value] {
    (0..<4).map { step in
        let back = span * Double(4 - step) / 4
        return .string(back >= 60 ? "-\(Int(back / 60))m" : "-\(Int(back))s")
    } + ["now"]
}

struct DetailInput {
    var reading: MachineReading
    var history: History
    var range: Int
    var facts: MachineFacts
    var groups: [Group]
    var processes: Int
    var threads: Int
    var uptime: String
    var power: PowerSource
}

private func top(_ title: String, _ groups: [Group], by measure: (Group) -> Double, format: (Double) -> String) -> Value {
    let ranked = groups.map { ($0, measure($0)) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(5)
    let most = max(ranked.first?.1 ?? 1, 0.000_001)
    return ["title": .string(title), "rows": .list(ranked.map { group, value in row("top:\(group.key)", group.name, format(value), share: value / most) })]
}

private let noTop: Value = ["title": "", "rows": []]

private func detail(title: String, subtitle: String, icon: String, chart: String, value: (String, String), stats: [Value], bars: [Double],
                    span: TimeInterval, panels: [Value], top: Value) -> Value {
    [
        "title": .string(title), "subtitle": .string(subtitle), "icon": .string(icon), "chart": .string(chart),
        "value": .string(value.0), "unit": .string(value.1), "stats": .list(stats),
        "bars": .list(bars.map { .double($0) }), "axis": .list(axis(span)), "panels": .list(panels), "top": top,
    ]
}

private let detailColumns = 60

func detailsValue(_ input: DetailInput) -> Value {
    let r = input.reading
    let h = input.history
    let facts = input.facts
    let span = ranges[min(max(0, input.range), ranges.count - 1)]
    let memory = r.memory
    let total = Double(max(1, memory.total))
    let power = input.groups.reduce(0) { $0 + $1.power }
    let efficiency = facts.efficiencyCores
    let cores: [Value] = r.cores.enumerated().map { index, load in
        row("core-\(index + 1)", "Core \(index + 1)\(efficiency > 0 ? (index < efficiency ? " · E" : " · P") : "")", percent(load), share: load / 100)
    }
    let cpu = detail(
        title: "CPU", subtitle: "\(facts.chip) · \(facts.cores)", icon: "cpu", chart: "Processor Load", value: (String(format: "%.0f", r.cpu), "%"),
        stats: [stat("User", percent(r.cpuUser)), stat("System", percent(r.cpuSystem)), stat("Average", percent(h.average(span, \.cpu))), stat("Peak", percent(h.peak(span, \.cpu)))],
        bars: h.bars(span, \.cpu, columns: detailColumns, ceiling: 100), span: span,
        panels: [
            panel("cores", "Cores", icon: "square.grid.3x3", note: "\(r.cores.count) logical processors", rows: cores),
            panel("activity", "Activity", icon: "waveform.path.ecg", rows: [
                row("load1", "Load, last minute", String(format: "%.1f", r.load[0])),
                row("load5", "Load, 5 minutes", String(format: "%.1f", r.load[1])),
                row("load15", "Load, 15 minutes", String(format: "%.1f", r.load[2])),
                row("processes", "Processes", "\(input.processes)"),
                row("threads", "Threads", "\(input.threads)"),
                row("uptime", "Uptime", input.uptime),
            ]),
        ],
        top: top("Using the Most CPU", input.groups, by: \.cpu) { String(format: "%.1f%%", $0) })
    let memoryPage = detail(
        title: "Memory", subtitle: "\(bytes(memory.total)) · pressure \(r.pressure.lowercased())", icon: "memorychip", chart: "Memory Used",
        value: split(bytes(memory.used)),
        stats: [stat("App", bytes(memory.app)), stat("Wired", bytes(memory.wired)), stat("Compressed", bytes(memory.compressed)), stat("Cached", bytes(memory.cached))],
        bars: h.bars(span, \.memory, columns: detailColumns, ceiling: 100), span: span,
        panels: [
            panel("types", "Memory by Type", icon: "memorychip", note: percent(Double(memory.used) / total * 100) + " in use", rows: [
                row("app", "App", bytes(memory.app), share: Double(memory.app) / total),
                row("wired", "Wired", bytes(memory.wired), share: Double(memory.wired) / total),
                row("compressed", "Compressed", bytes(memory.compressed), share: Double(memory.compressed) / total),
                row("cached", "Cached", bytes(memory.cached), share: Double(memory.cached) / total),
                row("free", "Free", bytes(memory.free), share: Double(memory.free) / total),
            ]),
            panel("pressure", "Pressure and Swap", icon: "gauge.medium", rows: [
                row("pressure", "Pressure", r.pressure),
                row("swap", "Swap used", r.swapTotal > 0 ? "\(bytes(r.swapUsed)) of \(bytes(r.swapTotal))" : "None"),
                row("total", "Installed", bytes(memory.total)),
            ]),
        ],
        top: top("Using the Most Memory", input.groups, by: { Double($0.memory) }) { bytes(UInt64($0)) })
    let gpu = detail(
        title: "GPU", subtitle: facts.chip + (r.gpu.cores > 0 ? " · \(r.gpu.cores)-core GPU" : ""), icon: "cube", chart: "GPU Load",
        value: (String(format: "%.1f", r.gpu.utilization), "%"),
        stats: [stat("Memory", bytes(r.gpu.memory)), stat("Average", percent(h.average(span, \.gpu))), stat("Peak", percent(h.peak(span, \.gpu))), stat("Cores", r.gpu.cores > 0 ? "\(r.gpu.cores)" : "–")],
        bars: h.bars(span, \.gpu, columns: detailColumns, ceiling: 100), span: span,
        panels: [
            panel("engines", "Engines", icon: "cube", rows: [
                row("device", "Device", percent(r.gpu.utilization), share: r.gpu.utilization / 100),
                row("renderer", "Renderer", percent(r.gpu.renderer), share: r.gpu.renderer / 100),
                row("tiler", "Tiler", percent(r.gpu.tiler), share: r.gpu.tiler / 100),
            ]),
            panel("gpu-memory", "Memory", icon: "memorychip", rows: [
                row("in-use", "In use", bytes(r.gpu.memory)),
                row("unified", "Unified memory", bytes(memory.total)),
            ]),
        ],
        top: noTop)
    let used = r.diskTotal > r.diskFree ? r.diskTotal - r.diskFree : 0
    let disk = detail(
        title: "Disk", subtitle: "Macintosh HD · \(bytes(r.diskTotal))", icon: "internaldrive", chart: "Disk Activity", value: split(bytes(r.diskFree)),
        stats: [stat("Reading", rate(r.diskRead)), stat("Writing", rate(r.diskWrite)), stat("Read", bytes(r.diskReadTotal)), stat("Written", bytes(r.diskWritten))],
        bars: h.bars(span, \.disk, columns: detailColumns, ceiling: nil), span: span,
        panels: [
            panel("volume", "Macintosh HD", icon: "internaldrive", note: "\(bytes(r.diskFree)) free", rows: [
                row("used", "Used", bytes(used), share: Double(used) / Double(max(1, r.diskTotal))),
                row("free", "Free", bytes(r.diskFree), share: Double(r.diskFree) / Double(max(1, r.diskTotal))),
                row("capacity", "Capacity", bytes(r.diskTotal)),
            ]),
            panel("io", "Since Startup", icon: "arrow.up.arrow.down", rows: [
                row("read", "Read", bytes(r.diskReadTotal)),
                row("written", "Written", bytes(r.diskWritten)),
            ]),
        ],
        top: top("Using the Most Disk", input.groups, by: \.disk) { "\(bytes(UInt64($0)))/s" })
    let busiest = Double(max(1, r.interfaces.map { $0.received + $0.sent }.max() ?? 1))
    let network = detail(
        title: "Network", subtitle: "\(r.interfaces.count) interfaces up", icon: "network", chart: "Network Traffic", value: split(rate(r.netIn)),
        stats: [stat("Uploading", rate(r.netOut)), stat("Received", bytes(r.netReceived)), stat("Sent", bytes(r.netSent)), stat("Peak", rate(h.peak(span, \.network)))],
        bars: h.bars(span, \.network, columns: detailColumns, ceiling: nil), span: span,
        panels: [
            panel("interfaces", "Interfaces", icon: "network", note: "since startup", rows: r.interfaces.sorted { $0.received + $0.sent > $1.received + $1.sent }.prefix(8).map {
                row("if-\($0.name)", $0.name, "↓ \(bytes($0.received))  ↑ \(bytes($0.sent))", share: Double($0.received + $0.sent) / busiest)
            }),
            panel("totals", "Totals", icon: "arrow.up.arrow.down", rows: [
                row("received", "Received", bytes(r.netReceived)),
                row("sent", "Sent", bytes(r.netSent)),
            ]),
        ],
        top: noTop)
    let battery = input.power.battery.map { "\($0)%\(input.power.charging ? ", charging" : "")" } ?? "No battery"
    let energy = detail(
        title: "Energy", subtitle: input.power.adapter ? "On power adapter" : "On battery", icon: "bolt.fill", chart: "Power Drawn by Apps", value: split(watts(power)),
        stats: [stat("Average", watts(h.average(span, \.power))), stat("Peak", watts(h.peak(span, \.power))), stat("Thermal", thermalTitle(r.thermal)), stat("Battery", battery)],
        bars: h.bars(span, \.power, columns: detailColumns, ceiling: nil), span: span,
        panels: [
            panel("source", "Power Source", icon: "powerplug", rows: [
                row("adapter", "Source", input.power.adapter ? "Power adapter" : "Battery"),
                row("battery", "Battery", battery),
                row("thermal", "Thermal state", thermalTitle(r.thermal)),
            ]),
            panel("draw", "Drawing Now", icon: "bolt.fill", rows: [
                row("apps", "All apps", watts(power)),
                row("average", "Average", watts(h.average(span, \.power))),
            ]),
        ],
        top: top("Using the Most Energy", input.groups, by: \.power) { watts($0) })
    return ["cpu": cpu, "memory": memoryPage, "gpu": gpu, "disk": disk, "network": network, "energy": energy]
}

func aboutValue(_ facts: MachineFacts, reading: MachineReading, boot: Int, uptime: String, processes: Int) -> Value {
    let displays: [Value] = NSScreen.screens.enumerated().map { index, screen in
        let scale = screen.backingScaleFactor
        let size = "\(Int(screen.frame.width * scale)) × \(Int(screen.frame.height * scale)) @\(Int(scale))x"
        return row("display-\(index)", index == 0 ? "Main display" : screen.localizedName, size)
    }
    let started = Date(timeIntervalSince1970: TimeInterval(boot)).formatted(date: .abbreviated, time: .shortened)
    let gpuCores = reading.gpu.cores
    return [
        "name": .string(facts.name),
        "summary": .string([facts.chip, bytes(facts.memory), "\(facts.logicalCores)-core CPU", gpuCores > 0 ? "\(gpuCores)-core GPU" : ""].filter { !$0.isEmpty }.joined(separator: " · ")),
        "system": .string(facts.system),
        "build": .string(facts.build),
        "uptime": .string(uptime),
        "serial": .string(facts.serial),
        "hardware": .list([
            row("model", "Model", facts.product),
            row("identifier", "Model identifier", facts.model),
            row("chip", "Chip", facts.chip),
            row("cpu", "CPU cores", facts.performanceCores > 0 ? "\(facts.logicalCores) (\(facts.performanceCores) Performance, \(facts.efficiencyCores) Efficiency)" : "\(facts.logicalCores)"),
            row("gpu", "GPU cores", gpuCores > 0 ? "\(gpuCores)" : "–"),
            row("memory", "Memory", bytes(facts.memory)),
            row("architecture", "Architecture", facts.arm ? "Apple silicon" : "Intel"),
        ]),
        "software": .list([
            row("system", "System", facts.system),
            row("build", "Build", facts.build),
            row("kernel", "Kernel", facts.kernel),
            row("name", "Computer name", facts.name),
            row("started", "Started", started),
            row("uptime", "Uptime", uptime),
            row("processes", "Processes", "\(processes)"),
        ]),
        "displays": .list(displays),
        "storage": .list([row("volume", "Macintosh HD", "\(bytes(reading.diskFree)) free of \(bytes(reading.diskTotal))")]),
    ]
}
