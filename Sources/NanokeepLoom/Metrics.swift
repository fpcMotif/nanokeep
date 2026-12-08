import Darwin
import Foundation
import IOKit

struct MemoryBreakdown {
    var app: UInt64 = 0
    var wired: UInt64 = 0
    var compressed: UInt64 = 0
    var cached: UInt64 = 0
    var total: UInt64 = 0

    var used: UInt64 { app + wired + compressed }
    var free: UInt64 { total > used + cached ? total - used - cached : 0 }
}

struct MachineReading {
    var cpuUser: Double = 0
    var cpuSystem: Double = 0
    var memory = MemoryBreakdown()
    var gpu: Double = 0
    var gpuMemory: UInt64 = 0
    var diskFree: UInt64 = 0
    var diskTotal: UInt64 = 0
    var diskRead: Double = 0
    var diskWrite: Double = 0
    var diskWritten: UInt64 = 0
    var netIn: Double = 0
    var netOut: Double = 0
    var netReceived: UInt64 = 0
    var netSent: UInt64 = 0
    var thermal = ProcessInfo.ThermalState.nominal

    var cpu: Double { cpuUser + cpuSystem }
}

private struct Counters {
    var cpuUser: UInt64 = 0
    var cpuSystem: UInt64 = 0
    var cpuAll: UInt64 = 0
    var diskRead: UInt64 = 0
    var diskWritten: UInt64 = 0
    var netIn: UInt64 = 0
    var netOut: UInt64 = 0
    var wall: TimeInterval = 0
}

final class MetricsSampler {
    private var previous: Counters?
    private let memoryTotal = sysctlValue("hw.memsize", as: UInt64.self)
    private let home = NSHomeDirectory()

    func read() -> MachineReading {
        var now = Counters(wall: ProcessInfo.processInfo.systemUptime)
        var reading = MachineReading()
        readCPU(&now)
        let disk = diskBytes()
        now.diskRead = disk.read
        now.diskWritten = disk.written
        let net = networkBytes()
        now.netIn = net.in
        now.netOut = net.out
        if let before = previous {
            let all = Double(now.cpuAll &- before.cpuAll)
            if all > 0 {
                reading.cpuUser = Double(now.cpuUser &- before.cpuUser) / all * 100
                reading.cpuSystem = Double(now.cpuSystem &- before.cpuSystem) / all * 100
            }
            let wall = now.wall - before.wall
            if wall > 0 {
                reading.diskRead = rate(now.diskRead, before.diskRead, wall)
                reading.diskWrite = rate(now.diskWritten, before.diskWritten, wall)
                reading.netIn = rate(now.netIn, before.netIn, wall)
                reading.netOut = rate(now.netOut, before.netOut, wall)
            }
        }
        previous = now
        reading.memory = memoryBreakdown()
        let gpu = gpuStatistics()
        reading.gpu = gpu.utilization
        reading.gpuMemory = gpu.memory
        reading.diskWritten = now.diskWritten
        reading.netReceived = now.netIn
        reading.netSent = now.netOut
        var fs = statfs()
        if statfs(home, &fs) == 0 {
            reading.diskFree = fs.f_bavail * UInt64(fs.f_bsize)
            reading.diskTotal = fs.f_blocks * UInt64(fs.f_bsize)
        }
        reading.thermal = ProcessInfo.processInfo.thermalState
        return reading
    }

    private func rate(_ now: UInt64, _ before: UInt64, _ seconds: Double) -> Double {
        now >= before ? Double(now - before) / seconds : 0
    }

    private func readCPU(_ counters: inout Counters) {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return }
        let user = UInt64(load.cpu_ticks.0) + UInt64(load.cpu_ticks.3)
        let system = UInt64(load.cpu_ticks.1)
        let idle = UInt64(load.cpu_ticks.2)
        counters.cpuUser = user
        counters.cpuSystem = system
        counters.cpuAll = user + system + idle
    }

    private func memoryBreakdown() -> MemoryBreakdown {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return MemoryBreakdown(total: memoryTotal) }
        let page = UInt64(vm_kernel_page_size)
        let purgeable = UInt64(stats.purgeable_count)
        let anonymous = UInt64(stats.internal_page_count)
        return MemoryBreakdown(
            app: (anonymous > purgeable ? anonymous - purgeable : 0) * page,
            wired: UInt64(stats.wire_count) * page,
            compressed: UInt64(stats.compressor_page_count) * page,
            cached: (UInt64(stats.external_page_count) + purgeable) * page,
            total: memoryTotal
        )
    }
}

private func registryInt(_ dictionary: NSDictionary, _ key: String) -> Int64 {
    (dictionary[key] as? NSNumber)?.int64Value ?? 0
}

private func eachService(_ className: String, _ body: (io_registry_entry_t) -> Void) {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return }
    defer { IOObjectRelease(iterator) }
    while case let entry = IOIteratorNext(iterator), entry != 0 {
        body(entry)
        IOObjectRelease(entry)
    }
}

private func registryDictionary(_ entry: io_registry_entry_t, _ key: String) -> NSDictionary? {
    IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSDictionary
}

func gpuStatistics() -> (utilization: Double, memory: UInt64) {
    var utilization = 0.0
    var memory: UInt64 = 0
    eachService("IOAccelerator") { entry in
        guard let stats = registryDictionary(entry, "PerformanceStatistics") else { return }
        utilization = Double(registryInt(stats, "Device Utilization %"))
        memory = UInt64(max(0, registryInt(stats, "In use system memory")))
    }
    return (utilization, memory)
}

func diskBytes() -> (read: UInt64, written: UInt64) {
    var read: UInt64 = 0
    var written: UInt64 = 0
    eachService("IOBlockStorageDriver") { entry in
        guard let stats = registryDictionary(entry, "Statistics") else { return }
        read += UInt64(max(0, registryInt(stats, "Bytes (Read)")))
        written += UInt64(max(0, registryInt(stats, "Bytes (Write)")))
    }
    return (read, written)
}

func networkBytes() -> (in: UInt64, out: UInt64) {
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
    var length = 0
    guard sysctl(&mib, UInt32(mib.count), nil, &length, nil, 0) == 0, length > 0 else { return (0, 0) }
    var buffer = [UInt8](repeating: 0, count: length + 4096)
    length = buffer.count
    guard sysctl(&mib, UInt32(mib.count), &buffer, &length, nil, 0) == 0 else { return (0, 0) }
    var received: UInt64 = 0
    var sent: UInt64 = 0
    buffer.withUnsafeBytes { raw in
        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= length {
            let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
            let size = Int(header.ifm_msglen)
            guard size > 0 else { break }
            if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                if info.ifm_flags & IFF_UP != 0, info.ifm_flags & IFF_LOOPBACK == 0 {
                    received += info.ifm_data.ifi_ibytes
                    sent += info.ifm_data.ifi_obytes
                }
            }
            offset += size
        }
    }
    return (received, sent)
}

struct HistoryPoint {
    var time: TimeInterval
    var cpu: Double
    var memory: Double
    var gpu: Double
    var disk: Double
    var network: Double
    var power: Double
}

struct History {
    static let capacity = 3600
    private(set) var points: [HistoryPoint] = []

    mutating func append(_ point: HistoryPoint) {
        points.append(point)
        if points.count > Self.capacity + 600 { points.removeFirst(points.count - Self.capacity) }
    }

    func window(_ seconds: TimeInterval) -> ArraySlice<HistoryPoint> {
        guard let last = points.last else { return [] }
        let start = points.firstIndex { $0.time >= last.time - seconds } ?? points.endIndex
        return points[start...]
    }

    func average(_ seconds: TimeInterval, _ field: KeyPath<HistoryPoint, Double>) -> Double {
        let slice = window(seconds)
        return slice.isEmpty ? 0 : slice.reduce(0) { $0 + $1[keyPath: field] } / Double(slice.count)
    }

    func peak(_ seconds: TimeInterval, _ field: KeyPath<HistoryPoint, Double>) -> Double {
        window(seconds).map { $0[keyPath: field] }.max() ?? 0
    }

    func bars(_ seconds: TimeInterval, _ field: KeyPath<HistoryPoint, Double>, columns: Int, ceiling: Double?) -> [Double] {
        let slice = window(seconds)
        guard let last = slice.last else { return Array(repeating: 0, count: columns) }
        let span = seconds / Double(columns)
        var sums = [Double](repeating: 0, count: columns)
        var counts = [Int](repeating: 0, count: columns)
        for point in slice {
            let column = columns - 1 - min(columns - 1, Int((last.time - point.time) / span))
            sums[column] += point[keyPath: field]
            counts[column] += 1
        }
        let values = zip(sums, counts).map { $1 > 0 ? $0 / Double($1) : 0 }
        let top = ceiling ?? max(values.max() ?? 0, 1)
        return values.map { min(1, max(0, $0 / top)) }
    }
}
