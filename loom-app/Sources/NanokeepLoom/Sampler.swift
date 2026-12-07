import Darwin
import Foundation

struct ProcessSample {
    var pid: Int32
    var name: String
    var user: String
    var uid: UInt32
    var cpu: Double
    var memory: UInt64
    var threads: Int32
    var known: Bool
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

final class Sampler {
    private var pids = [Int32](repeating: 0, count: 8192)
    private var previousTicks: [Int32: UInt64] = [:]
    private var previousWall: UInt64 = 0
    private var users: [UInt32: String] = [:]
    private var names: [Int32: String] = [:]
    private let ticksToNanoseconds: Double

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        ticksToNanoseconds = Double(timebase.numer) / Double(max(1, timebase.denom))
    }

    func read() -> [ProcessSample] {
        let byteCount = Int32(pids.count * MemoryLayout<Int32>.size)
        let got = Int(proc_listallpids(&pids, byteCount))
        let count = min(pids.count, max(0, got))
        let wall = mach_absolute_time()
        let elapsed = Double(wall &- previousWall) * ticksToNanoseconds
        var ticks: [Int32: UInt64] = [:]
        ticks.reserveCapacity(count)
        var samples: [ProcessSample] = []
        samples.reserveCapacity(count)
        for pid in pids[0..<count] where pid > 0 {
            var sample = ProcessSample(pid: pid, name: name(pid), user: "", uid: 0, cpu: 0, memory: 0, threads: 0, known: false)
            var short = proc_bsdshortinfo()
            if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &short, Int32(MemoryLayout<proc_bsdshortinfo>.size)) == Int32(MemoryLayout<proc_bsdshortinfo>.size) {
                sample.uid = short.pbsi_uid
                sample.user = user(short.pbsi_uid)
            }
            if let info = rusage(pid) {
                let busy = info.ri_user_time + info.ri_system_time
                ticks[pid] = busy
                if previousWall > 0, elapsed > 0, let before = previousTicks[pid], busy >= before {
                    sample.cpu = Double(busy - before) * ticksToNanoseconds / elapsed * 100
                }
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
        names = names.filter { live.contains($0.key) }
        previousTicks = ticks
        previousWall = wall
        return samples
    }

    private func name(_ pid: Int32) -> String {
        if let known = names[pid] { return known }
        var buffer = [CChar](repeating: 0, count: 256)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        let found = length > 0 ? String(cString: buffer) : "pid \(pid)"
        names[pid] = found
        return found
    }

    private func user(_ uid: UInt32) -> String {
        if let known = users[uid] { return known }
        let found = getpwuid(uid).flatMap { $0.pointee.pw_name.map { String(cString: $0) } } ?? "\(uid)"
        users[uid] = found
        return found
    }
}
