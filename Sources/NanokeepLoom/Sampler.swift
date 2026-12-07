import Darwin
import Foundation

struct ProcessSample {
    var pid: Int32
    var name: String
    var bundle: String
    var user: String
    var uid: UInt32
    var cpu: Double
    var memory: UInt64
    var threads: Int32
    var diskRate: Double
    var cpuTimeNanoseconds: UInt64
    var known: Bool
}

struct SystemSample {
    var cpu: Double
    var memoryUsed: UInt64
    var memoryTotal: UInt64
}

struct Footprint {
    var now: UInt64
    var peak: UInt64
}

func rusage(_ pid: Int32) -> rusage_info_v4? {
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return status == 0 ? info : nil
}

func ownFootprint() -> Footprint {
    guard let info = rusage(getpid()) else { return Footprint(now: 0, peak: 0) }
    return Footprint(now: info.ri_phys_footprint, peak: info.ri_lifetime_max_phys_footprint)
}

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
    return String(cString: buffer)
}

func sysctlValue<T: FixedWidthInteger>(_ name: String, as type: T.Type) -> T {
    var value: T = 0
    var size = MemoryLayout<T>.size
    _ = sysctlbyname(name, &value, &size, nil, 0)
    return value
}

func bootTime() -> Int {
    var boot = timeval()
    var size = MemoryLayout<timeval>.size
    _ = sysctlbyname("kern.boottime", &boot, &size, nil, 0)
    return boot.tv_sec
}

func usedMemory() -> UInt64 {
    var stats = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let status = withUnsafeMutablePointer(to: &stats) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
    }
    guard status == KERN_SUCCESS else { return 0 }
    let pages = UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
    return pages * UInt64(vm_kernel_page_size)
}

func outerBundle(_ path: String) -> String {
    guard let range = path.range(of: ".app/") else { return path.hasSuffix(".app") ? path : "" }
    return String(path[..<range.lowerBound]) + ".app"
}

func appName(_ bundle: String) -> String {
    let last = (bundle as NSString).lastPathComponent
    return last.hasSuffix(".app") ? String(last.dropLast(4)) : last
}

final class Sampler {
    private struct Known {
        var name: String
        var bundle: String
    }

    private var pids = [Int32](repeating: 0, count: 8192)
    private var previousTicks: [Int32: UInt64] = [:]
    private var previousDisk: [Int32: UInt64] = [:]
    private var previousWall: UInt64 = 0
    private var users: [UInt32: String] = [:]
    private var known: [Int32: Known] = [:]
    private let ticksToNanoseconds: Double
    private let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
    let memoryTotal = sysctlValue("hw.memsize", as: UInt64.self)

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        ticksToNanoseconds = Double(timebase.numer) / Double(max(1, timebase.denom))
    }

    func read() -> ([ProcessSample], SystemSample) {
        let byteCount = Int32(pids.count * MemoryLayout<Int32>.size)
        let got = Int(proc_listallpids(&pids, byteCount))
        let count = min(pids.count, max(0, got))
        let wall = mach_absolute_time()
        let elapsed = Double(wall &- previousWall) * ticksToNanoseconds
        let fresh = previousWall > 0 && elapsed > 0
        var ticks: [Int32: UInt64] = [:]
        var disk: [Int32: UInt64] = [:]
        ticks.reserveCapacity(count)
        disk.reserveCapacity(count)
        var samples: [ProcessSample] = []
        samples.reserveCapacity(count)
        for pid in pids[0..<count] where pid > 0 {
            let identity = identify(pid)
            var sample = ProcessSample(pid: pid, name: identity.name, bundle: identity.bundle, user: "", uid: 0, cpu: 0, memory: 0, threads: 0, diskRate: 0, cpuTimeNanoseconds: 0, known: false)
            var short = proc_bsdshortinfo()
            if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, Int32(MemoryLayout<proc_bsdshortinfo>.size)) == Int32(MemoryLayout<proc_bsdshortinfo>.size) {
                sample.uid = short.pbsi_uid
                sample.user = user(short.pbsi_uid)
            }
            if let info = rusage(pid) {
                let busy = info.ri_user_time + info.ri_system_time
                let io = info.ri_diskio_bytesread + info.ri_diskio_byteswritten
                ticks[pid] = busy
                disk[pid] = io
                if fresh, let before = previousTicks[pid], busy >= before {
                    sample.cpu = Double(busy - before) * ticksToNanoseconds / elapsed * 100
                }
                if fresh, let before = previousDisk[pid], io >= before {
                    sample.diskRate = Double(io - before) / (elapsed / 1_000_000_000)
                }
                sample.cpuTimeNanoseconds = UInt64(Double(busy) * ticksToNanoseconds)
                sample.memory = info.ri_phys_footprint
                sample.known = true
                var task = proc_taskinfo()
                if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, Int32(MemoryLayout<proc_taskinfo>.size)) == Int32(MemoryLayout<proc_taskinfo>.size) {
                    sample.threads = task.pti_threadnum
                }
            }
            samples.append(sample)
        }
        let live = Set(samples.map(\.pid))
        known = known.filter { live.contains($0.key) }
        previousTicks = ticks
        previousDisk = disk
        previousWall = wall
        let cpu = samples.reduce(0) { $0 + $1.cpu } / cores
        return (samples, SystemSample(cpu: cpu, memoryUsed: usedMemory(), memoryTotal: memoryTotal))
    }

    private func identify(_ pid: Int32) -> Known {
        if let found = known[pid] { return found }
        var nameBuffer = [CChar](repeating: 0, count: 256)
        let nameLength = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let path = pathLength > 0 ? String(cString: pathBuffer) : ""
        var name = nameLength > 0 ? String(cString: nameBuffer) : ""
        if name.isEmpty { name = path.isEmpty ? "pid \(pid)" : (path as NSString).lastPathComponent }
        let found = Known(name: name, bundle: outerBundle(path))
        known[pid] = found
        return found
    }

    private func user(_ uid: UInt32) -> String {
        if let found = users[uid] { return found }
        let found = getpwuid(uid).flatMap { $0.pointee.pw_name.map { String(cString: $0) } } ?? "\(uid)"
        users[uid] = found
        return found
    }
}
