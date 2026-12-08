import Foundation
import LoomCore

let ranges: [TimeInterval] = [60, 300, 900, 3600]
private let barColumns = 36

func rate(_ perSecond: Double) -> String {
    "\(bytes(UInt64(max(0, perSecond))))/s"
}

func watts(_ value: Double) -> String {
    value < 1 ? String(format: "%.0f mW", value * 1000) : String(format: "%.1f W", value)
}

func percent(_ value: Double) -> String {
    String(format: "%.0f%%", value)
}

func thermalTitle(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: return "Nominal"
    case .fair: return "Fair"
    case .serious: return "Serious"
    case .critical: return "Critical"
    @unknown default: return "Unknown"
    }
}

private func split(_ text: String) -> (String, String) {
    guard let space = text.lastIndex(of: " ") else { return (text, "") }
    return (String(text[..<space]), String(text[text.index(after: space)...]))
}

private func stat(_ label: String, _ value: String) -> Value {
    ["label": .string(label), "value": .string(value)]
}

private func tile(_ id: String, icon: String, title: String, label: String, value: (String, String), stats: [Value], bars: [Double]) -> Value {
    [
        "id": .string(id),
        "icon": .string(icon),
        "title": .string(title),
        "label": .string(label),
        "value": .string(value.0),
        "unit": .string(value.1),
        "stats": .list(stats),
        "bars": .list(bars.map { .double($0) }),
    ]
}

private func share(_ id: String, _ name: String, _ value: String, _ fraction: Double) -> Value {
    ["id": .string(id), "name": .string(name), "value": .string(value), "share": .double(min(1, max(0, fraction)))]
}

struct OverviewInput {
    var reading: MachineReading
    var history: History
    var range: Int
    var chip: String
    var groups: [Group]
}

func overviewValue(_ input: OverviewInput) -> Value {
    let r = input.reading
    let span = ranges[min(max(0, input.range), ranges.count - 1)]
    let h = input.history
    let power = input.groups.reduce(0) { $0 + $1.power }
    let memory = r.memory
    let tiles: [Value] = [
        tile("cpu", icon: "cpu", title: "CPU", label: "Now", value: (String(format: "%.0f", r.cpu), "%"),
             stats: [stat("User", percent(r.cpuUser)), stat("System", percent(r.cpuSystem)), stat("Temperature", "–")],
             bars: h.bars(span, \.cpu, columns: barColumns, ceiling: 100)),
        tile("memory", icon: "memorychip", title: "Memory", label: "In use of \(bytes(memory.total))", value: split(bytes(memory.used)),
             stats: [stat("App", bytes(memory.app)), stat("Wired", bytes(memory.wired)), stat("Compressed", bytes(memory.compressed))],
             bars: h.bars(span, \.memory, columns: barColumns, ceiling: 100)),
        tile("gpu", icon: "cube", title: "GPU", label: input.chip, value: (String(format: "%.1f", r.gpu), "%"),
             stats: [stat("Memory", bytes(r.gpuMemory)), stat("Average", percent(h.average(span, \.gpu))), stat("Peak", percent(h.peak(span, \.gpu)))],
             bars: h.bars(span, \.gpu, columns: barColumns, ceiling: 100)),
        tile("disk", icon: "internaldrive", title: "Disk", label: "Free of \(bytes(r.diskTotal))", value: split(bytes(r.diskFree)),
             stats: [stat("Reading", rate(r.diskRead)), stat("Writing", rate(r.diskWrite)), stat("Written", bytes(r.diskWritten))],
             bars: h.bars(span, \.disk, columns: barColumns, ceiling: nil)),
        tile("network", icon: "network", title: "Network", label: "Downloading", value: split(rate(r.netIn)),
             stats: [stat("Uploading", rate(r.netOut)), stat("Received", bytes(r.netReceived)), stat("Sent", bytes(r.netSent))],
             bars: h.bars(span, \.network, columns: barColumns, ceiling: nil)),
        tile("energy", icon: "bolt.fill", title: "Power", label: "Apps drawing", value: split(watts(power)),
             stats: [stat("Average", watts(h.average(span, \.power))), stat("Processor", "–"), stat("Thermal", thermalTitle(r.thermal))],
             bars: h.bars(span, \.power, columns: barColumns, ceiling: nil)),
    ]
    let total = Double(max(1, memory.total))
    let types: [Value] = [
        share("app", "App", bytes(memory.app), Double(memory.app) / total),
        share("wired", "Wired", bytes(memory.wired), Double(memory.wired) / total),
        share("compressed", "Compressed", bytes(memory.compressed), Double(memory.compressed) / total),
        share("cached", "Cached", bytes(memory.cached), Double(memory.cached) / total),
        share("free", "Free", bytes(memory.free), Double(memory.free) / total),
    ]
    let appMemory = input.groups.reduce(UInt64(0)) { $0 + $1.memory }
    let byMemory = input.groups.sorted { $0.memory > $1.memory }.prefix(5)
    let topMemory = Double(max(1, byMemory.first?.memory ?? 1))
    let byPower = input.groups.sorted { $0.power > $1.power }.prefix(4)
    let topPower = max(0.001, byPower.first?.power ?? 0)
    return [
        "tiles": .list(tiles),
        "inUse": .string(percent(Double(memory.used) / total * 100)),
        "types": .list(types),
        "appMemory": .string(bytes(appMemory)),
        "apps": .list(byMemory.map { share("m:\($0.key)", $0.name, bytes($0.memory), Double($0.memory) / topMemory) }),
        "power": .string(watts(power)),
        "energy": .list(byPower.map { share("e:\($0.key)", $0.name, watts($0.power), $0.power / topPower) }),
    ]
}
