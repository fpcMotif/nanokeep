import Foundation
import LoomCore

enum Show: Int {
    case all, apps, mine, system
}

enum Sort: String {
    case name, cpu, memory, threads, disk, time, pid, user

    var isText: Bool { self == .name || self == .user || self == .pid }
}

struct Group {
    var key: String
    var name: String
    var user: String
    var pid: Int32
    var members: [ProcessSample] = []
    var cpu: Double = 0
    var memory: UInt64 = 0
    var threads: Int32 = 0
    var disk: Double = 0
    var timeNanoseconds: UInt64 = 0
    var power: Double = 0
    var known = false
}

struct TableOptions {
    var show: Show = .mine
    var sort: Sort = .memory
    var reversed = false
    var query = ""
    var uid: UInt32 = 0
}

func bytes(_ count: UInt64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(count)
    var unit = 0
    while value >= 1000, unit + 1 < units.count {
        value /= 1000
        unit += 1
    }
    if unit == 0 { return "\(count) B" }
    return value >= 100 ? String(format: "%.0f %@", value, units[unit]) : String(format: "%.1f %@", value, units[unit])
}

func duration(_ nanoseconds: UInt64) -> String {
    let centiseconds = nanoseconds / 10_000_000
    let seconds = centiseconds / 100
    let hours = seconds / 3600
    let minutes = (seconds % 3600) / 60
    if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds % 60) }
    return String(format: "%d:%02d.%02d", minutes, seconds % 60, centiseconds % 100)
}

struct Table {
    var groups: [Group] = []
    var shown = 0

    mutating func build(_ samples: [ProcessSample], _ options: TableOptions) {
        let query = options.query.trimmingCharacters(in: .whitespaces).lowercased()
        var byKey: [String: Group] = [:]
        shown = 0
        for sample in samples {
            switch options.show {
            case .all: break
            case .apps: if sample.bundle.isEmpty { continue }
            case .mine: if sample.uid != options.uid { continue }
            case .system: if sample.uid == options.uid { continue }
            }
            let name = sample.bundle.isEmpty ? sample.name : appName(sample.bundle)
            if !query.isEmpty, !sample.name.lowercased().contains(query), !name.lowercased().contains(query) { continue }
            shown += 1
            let key = sample.bundle.isEmpty ? sample.name : sample.bundle
            var group = byKey[key] ?? Group(key: key, name: name, user: sample.user, pid: sample.pid)
            group.members.append(sample)
            group.cpu += sample.cpu
            group.memory += sample.memory
            group.threads += sample.threads
            group.disk += sample.diskRate
            group.timeNanoseconds += sample.cpuTimeNanoseconds
            group.power += sample.power
            group.known = group.known || sample.known
            group.pid = min(group.pid, sample.pid)
            byKey[key] = group
        }
        let sort = options.sort
        let descending = sort.isText ? options.reversed : !options.reversed
        groups = byKey.values.map { group in
            var sorted = group
            sorted.members.sort { sort == .cpu && $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.memory > $1.memory }
            return sorted
        }
        groups.sort { a, b in
            let order = compare(a, b, sort)
            if order == .orderedSame { return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
            return descending ? order == .orderedDescending : order == .orderedAscending
        }
    }

    func group(_ key: String) -> Group? {
        groups.first { $0.key == key }
    }

    func rows(expanded: Set<String>, uid: UInt32) -> Value {
        let most = Double(max(1, groups.map(\.memory).max() ?? 1))
        var rows: [Value] = []
        rows.reserveCapacity(groups.count)
        for group in groups {
            let open = expanded.contains(group.key) && group.members.count > 1
            rows.append(row(id: "g:\(group.key)", group: group.key, member: false, name: group.name, count: group.members.count, open: open,
                            cpu: group.cpu, memory: group.memory, threads: group.threads, disk: group.disk, time: group.timeNanoseconds,
                            pid: group.pid, user: group.user, mine: group.members.contains { $0.uid == uid }, known: group.known, most: most))
            guard open else { continue }
            for member in group.members {
                rows.append(row(id: "p:\(member.pid)", group: group.key, member: true, name: member.name, count: 1, open: false,
                                cpu: member.cpu, memory: member.memory, threads: member.threads, disk: member.diskRate, time: member.cpuTimeNanoseconds,
                                pid: member.pid, user: member.user, mine: member.uid == uid, known: member.known, most: most))
            }
        }
        return .list(rows)
    }

    private func row(id: String, group: String, member: Bool, name: String, count: Int, open: Bool, cpu: Double, memory: UInt64, threads: Int32,
                     disk: Double, time: UInt64, pid: Int32, user: String, mine: Bool, known: Bool, most: Double) -> Value {
        let dash = "–"
        return [
            "id": .string(id),
            "group": .string(group),
            "member": .bool(member),
            "name": .string(name),
            "count": .int(count),
            "open": .bool(open),
            "cpu": .string(known ? String(format: "%.1f", cpu) : dash),
            "idle": .bool(cpu < 0.05),
            "memory": .string(known ? bytes(memory) : dash),
            "meter": .double(known ? max(2, 36 * Double(memory) / most) : 0),
            "threads": .string(known ? "\(threads)" : dash),
            "disk": .string(known ? (disk >= 1 ? "\(bytes(UInt64(disk)))/s" : "0") : dash),
            "busyDisk": .bool(disk >= 1),
            "time": .string(known ? duration(time) : dash),
            "pid": .int(Int(pid)),
            "user": .string(user),
            "mine": .bool(mine),
        ]
    }
}

private func compare(_ a: Group, _ b: Group, _ sort: Sort) -> ComparisonResult {
    func order<T: Comparable>(_ x: T, _ y: T) -> ComparisonResult { x < y ? .orderedAscending : (x > y ? .orderedDescending : .orderedSame) }
    switch sort {
    case .name: return a.name.localizedCaseInsensitiveCompare(b.name)
    case .user: return a.user.localizedCaseInsensitiveCompare(b.user)
    case .cpu: return order(a.cpu, b.cpu)
    case .memory: return order(a.memory, b.memory)
    case .threads: return order(a.threads, b.threads)
    case .disk: return order(a.disk, b.disk)
    case .time: return order(a.timeNanoseconds, b.timeNanoseconds)
    case .pid: return order(a.pid, b.pid)
    }
}
