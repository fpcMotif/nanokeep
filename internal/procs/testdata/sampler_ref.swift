import Darwin
import Foundation

var timebase = mach_timebase_info_data_t()
mach_timebase_info(&timebase)
let ticksToNanoseconds = Double(timebase.numer) / Double(max(1, timebase.denom))

while let line = readLine() {
    guard let pid = Int32(line) else { continue }
    var info = rusage_info_v4()
    let status = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    guard status == 0 else { continue }
    var task = proc_taskinfo()
    var threads: Int32 = 0
    if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, Int32(MemoryLayout<proc_taskinfo>.size)) == Int32(MemoryLayout<proc_taskinfo>.size) {
        threads = task.pti_threadnum
    }
    let cpu = UInt64(Double(info.ri_user_time + info.ri_system_time) * ticksToNanoseconds)
    print("\(pid)\t\(info.ri_phys_footprint)\t\(cpu)\t\(threads)")
}
