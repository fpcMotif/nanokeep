import AppKit
import Darwin
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

struct ProcessSample: Encodable, Sendable {
    let pid: Int32
    let name: String
    let user: String
    let mine: Bool
    let app: Bool
    let cpu: Double
    let memory: UInt64
    let threads: Int32
    let cpuTime: Double
    let disk: Double
    let bundle: String
}

private struct Fixed {
    let machine: String
    let chip: String
    let model: String
    let modelId: String
    let os: String
    let build: String
    let kernel: String
    let booted: Double
    let performance: Int
    let efficiency: Int
    let total: UInt64
    let format: String
    let device: String
    let displays: [DisplaySample]
}

private struct ChartPoint {
    let t: Double
    let values: [Double]
}

private struct ProcessPrevious {
    let cpuTime: Double
    let energy: UInt64
    let disk: UInt64
}

private struct ProcessTotals {
    var count = 0
    var cpu = 0.0
    var memory = 0.0
    var energy = 0.0
    var disk = 0.0
}

final class MachineSampler: @unchecked Sendable {
    private let lock = NSLock()
    private var lastTicks: (user: UInt64, system: UInt64, idle: UInt64)?
    private var lastCoreTicks: [(busy: UInt64, all: UInt64)] = []
    private var lastProcess: [Int32: (cpuTime: Double, disk: UInt64)] = [:]
    private var lastWall: Double?
    private var machineWall: Double?
    private var machinePrevious: [Int32: ProcessPrevious] = [:]
    private var lastPageIns: UInt64?
    private var lastSwapOuts: UInt64?
    private var lastDisk: (read: UInt64, written: UInt64)?
    private var lastNet: (down: UInt64, up: UInt64)?
    private var history: [ChartPoint] = []
    private var fixedInfo: Fixed?
    private var serialNumber: String??
    private let thermometer = Thermometer()
    private var users: [uid_t: String] = [:]
    private let ownUid = getuid()
    private let timebase: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom) / 1e9
    }()

    init() {}

    func readMachine(range: Double, showSerial: Bool) -> MachineSample {
        lock.lock()
        defer { lock.unlock() }
        let fixed = fixedInfo ?? readFixed()
        fixedInfo = fixed
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = machineWall.map { now - $0 } ?? 0
        let first = machineWall == nil
        machineWall = now

        let cpu = readCpu(fixed: fixed)
        let memory = readMemory(total: fixed.total, elapsed: elapsed)
        let gpu = Self.readGpu()
        let disk = readDisk(fixed: fixed, elapsed: elapsed)
        let net = readNet(elapsed: elapsed)
        let pass = processPass(elapsed: elapsed)
        let power = readPower(apps: pass.watts, now: now)

        if !first {
            let total = Double(max(1, fixed.total))
            history.append(ChartPoint(t: now, values: [
                cpu.user, cpu.system,
                Double(memory.app) / total, Double(memory.wired) / total, Double(memory.compressed) / total,
                gpu.device, disk.read, disk.write, net.down, net.up, pass.watts,
            ]))
            if history.count > 1800 { history.removeFirst(history.count - 1800) }
        }

        let serial: String?
        if showSerial {
            if serialNumber == nil { serialNumber = .some(Self.readSerial()) }
            serial = serialNumber ?? nil
        } else {
            serial = nil
        }

        let about = AboutSample(
            model: fixed.model, modelId: fixed.modelId, os: fixed.os, build: fixed.build, kernel: fixed.kernel,
            computer: fixed.machine, booted: fixed.booted, serial: serial, displays: fixed.displays
        )
        return MachineSample(
            machine: fixed.machine, chip: fixed.chip, uptime: now, load: loadAverage(),
            processCount: pass.count, threads: pass.threads,
            cpu: cpu, memory: memory, gpu: gpu, disk: disk, net: net, power: power,
            tops: pass.tops, charts: charts(now: now, range: range), about: about
        )
    }

    func readProcesses(appPids: Set<Int32>) -> [ProcessSample] {
        lock.lock()
        defer { lock.unlock() }
        let wall = ProcessInfo.processInfo.systemUptime
        let elapsed = lastWall.map { wall - $0 } ?? 0
        lastWall = wall
        return processes(appPids: appPids, elapsed: elapsed)
    }

    private static func pids() -> [Int32] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [Int32](repeating: 0, count: capacity)
        let n = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<Int32>.size)))
        return n > 0 ? pids.prefix(n).filter { $0 > 0 } : []
    }

    private func readFixed() -> Fixed {
        let modelId = Self.sysctlString("hw.model") ?? ""
        let version = ProcessInfo.processInfo.operatingSystemVersion
        var os = "macOS \(version.majorVersion).\(version.minorVersion)"
        if version.patchVersion != 0 { os += ".\(version.patchVersion)" }
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        let booted = sysctlbyname("kern.boottime", &boot, &size, nil, 0) == 0
            ? Double(boot.tv_sec) + Double(boot.tv_usec) / 1e6 : 0
        var format = ""
        var device = ""
        var fs = Darwin.statfs()
        if statfs("/", &fs) == 0 {
            format = Self.text(&fs.f_fstypename).uppercased()
            let from = Self.text(&fs.f_mntfromname)
            device = from.hasPrefix("/dev/") ? String(from.dropFirst(5)) : from
        }
        let performance = Int(Self.sysctlInt("hw.perflevel0.logicalcpu") ?? 0)
        let efficiency = Int(Self.sysctlInt("hw.perflevel1.logicalcpu") ?? 0)
        return Fixed(
            machine: Host.current().localizedName ?? "Mac",
            chip: Self.sysctlString("machdep.cpu.brand_string") ?? "Mac",
            model: Self.family(of: modelId), modelId: modelId, os: os,
            build: Self.sysctlString("kern.osversion") ?? "",
            kernel: "Darwin " + (Self.sysctlString("kern.osrelease") ?? ""),
            booted: booted, performance: performance, efficiency: efficiency,
            total: UInt64(Self.sysctlInt("hw.memsize") ?? 0),
            format: format, device: device, displays: Self.readDisplays()
        )
    }

    private static func family(of model: String) -> String {
        let families = [
            ("MacBookPro", "MacBook Pro"), ("MacBookAir", "MacBook Air"), ("MacBook", "MacBook"),
            ("Macmini", "Mac mini"), ("MacPro", "Mac Pro"), ("iMac", "iMac"),
        ]
        return families.first { model.hasPrefix($0.0) }?.1 ?? "Mac"
    }

    private static func readDisplays() -> [DisplaySample] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var n: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &n) == .success else { return [] }
        let main = CGMainDisplayID()
        return ids.prefix(Int(n)).compactMap { id in
            guard let mode = CGDisplayCopyDisplayMode(id) else { return nil }
            let width = mode.pixelWidth
            return DisplaySample(
                width: width, height: mode.pixelHeight,
                scale: max(1, width / max(1, mode.width)), main: id == main
            )
        }
    }

    private static func readSerial() -> String? {
        let entry = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard entry != 0 else { return nil }
        defer { IOObjectRelease(entry) }
        return property(entry, "IOPlatformSerialNumber") as? String
    }

    private func readCpu(fixed: Fixed) -> CpuSample {
        var user = 0.0
        var system = 0.0
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        if status == KERN_SUCCESS {
            let u = UInt64(info.cpu_ticks.0) + UInt64(info.cpu_ticks.3)
            let s = UInt64(info.cpu_ticks.1)
            let i = UInt64(info.cpu_ticks.2)
            if let last = lastTicks {
                let du = Double(u &- last.user), ds = Double(s &- last.system), di = Double(i &- last.idle)
                let total = du + ds + di
                if total > 0 { user = du / total; system = ds / total }
            }
            lastTicks = (u, s, i)
        }
        return CpuSample(
            user: user, system: system, cores: readCores(efficiency: fixed.efficiency),
            performanceCores: fixed.performance, efficiencyCores: fixed.efficiency
        )
    }

    private func readCores(efficiency: Int) -> [CoreLoad] {
        var cpus: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpus, &info, &count) == KERN_SUCCESS,
              let data = info else { return [] }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: data), vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        }
        let n = Int(cpus)
        var now: [(busy: UInt64, all: UInt64)] = []
        now.reserveCapacity(n)
        var cores: [CoreLoad] = []
        cores.reserveCapacity(n)
        for i in 0..<n {
            let base = i * Int(CPU_STATE_MAX)
            let u = UInt64(UInt32(bitPattern: data[base + Int(CPU_STATE_USER)]))
            let s = UInt64(UInt32(bitPattern: data[base + Int(CPU_STATE_SYSTEM)]))
            let idle = UInt64(UInt32(bitPattern: data[base + Int(CPU_STATE_IDLE)]))
            let nice = UInt64(UInt32(bitPattern: data[base + Int(CPU_STATE_NICE)]))
            let busy = u + s + nice
            let ticks = (busy: busy, all: busy + idle)
            now.append(ticks)
            var load = 0.0
            if i < lastCoreTicks.count {
                let before = lastCoreTicks[i]
                let db = ticks.busy >= before.busy ? ticks.busy - before.busy : 0
                let da = ticks.all >= before.all ? ticks.all - before.all : 0
                if da > 0 { load = min(1, Double(db) / Double(da)) }
            }
            cores.append(CoreLoad(busy: load, performance: efficiency == 0 || i >= efficiency))
        }
        lastCoreTicks = now
        return cores
    }

    private func readMemory(total: UInt64, elapsed: Double) -> MemorySample {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        var app: UInt64 = 0, wired: UInt64 = 0, compressed: UInt64 = 0, cached: UInt64 = 0, free: UInt64 = 0
        var pageIns = 0.0, swapOuts = 0.0
        if status == KERN_SUCCESS {
            let page = UInt64(vm_kernel_page_size)
            let internalPages = UInt64(stats.internal_page_count)
            let purgeable = UInt64(stats.purgeable_count)
            app = (internalPages >= purgeable ? internalPages - purgeable : 0) * page
            wired = UInt64(stats.wire_count) * page
            compressed = UInt64(stats.compressor_page_count) * page
            cached = (UInt64(stats.external_page_count) + purgeable) * page
            free = UInt64(stats.free_count) * page
            if elapsed > 0 {
                if let last = lastPageIns, stats.pageins >= last { pageIns = Double(stats.pageins - last) / elapsed }
                if let last = lastSwapOuts, stats.swapouts >= last { swapOuts = Double(stats.swapouts - last) / elapsed }
            }
            lastPageIns = stats.pageins
            lastSwapOuts = stats.swapouts
        }
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        let hasSwap = sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0
        let level = Self.sysctlInt("kern.memorystatus_level").map { min(100, max(0, $0)) }
        return MemorySample(
            total: total, used: app + wired + compressed, app: app, wired: wired, compressed: compressed,
            cached: cached, free: free,
            swapUsed: hasSwap ? swap.xsu_used : 0, swapTotal: hasSwap ? swap.xsu_total : 0,
            pressure: level.map { Double(100 - $0) / 100 } ?? 0,
            pageIns: pageIns, swapOuts: swapOuts
        )
    }

    private static func readGpu() -> GpuSample {
        var cores = 0
        var device = 0.0, renderer = 0.0, tiler = 0.0
        var inUse: UInt64 = 0, allocated: UInt64 = 0
        each("IOAccelerator") { entry in
            if let n = property(entry, "gpu-core-count") as? NSNumber { cores = n.intValue }
            guard let stats = property(entry, "PerformanceStatistics") as? [String: Any] else { return }
            func number(_ key: String) -> NSNumber? { stats[key] as? NSNumber }
            device = min(1, max(0, (number("Device Utilization %")?.doubleValue ?? 0) / 100))
            renderer = min(1, max(0, (number("Renderer Utilization %")?.doubleValue ?? 0) / 100))
            tiler = min(1, max(0, (number("Tiler Utilization %")?.doubleValue ?? 0) / 100))
            inUse = number("In use system memory")?.uint64Value ?? 0
            allocated = number("Alloc system memory")?.uint64Value ?? 0
        }
        return GpuSample(cores: cores, device: device, renderer: renderer, tiler: tiler, inUse: inUse, allocated: allocated)
    }

    private func readDisk(fixed: Fixed, elapsed: Double) -> DiskSample {
        var read: UInt64 = 0, written: UInt64 = 0
        Self.each("IOBlockStorageDriver") { entry in
            guard let stats = Self.property(entry, "Statistics") as? [String: Any] else { return }
            read += (stats["Bytes (Read)"] as? NSNumber)?.uint64Value ?? 0
            written += (stats["Bytes (Write)"] as? NSNumber)?.uint64Value ?? 0
        }
        var readRate = 0.0, writeRate = 0.0
        if let last = lastDisk, elapsed > 0 {
            readRate = read >= last.read ? Double(read - last.read) / elapsed : 0
            writeRate = written >= last.written ? Double(written - last.written) / elapsed : 0
        }
        lastDisk = (read, written)
        return DiskSample(read: readRate, write: writeRate, readTotal: read, writtenTotal: written, volume: readVolume(fixed: fixed))
    }

    private func readVolume(fixed: Fixed) -> VolumeSample {
        let keys: Set<URLResourceKey> = [
            .volumeLocalizedNameKey, .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys)
        let important = values?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? UInt64($0) : nil }
        let available = values?.volumeAvailableCapacity.map { UInt64(max(0, $0)) }
        return VolumeSample(
            name: values?.volumeLocalizedName ?? "Macintosh HD",
            total: UInt64(max(0, values?.volumeTotalCapacity ?? 0)),
            free: important ?? available ?? 0,
            format: fixed.format, device: fixed.device
        )
    }

    private func readNet(elapsed: Double) -> NetSample {
        let bytes = Self.netBytes()
        var down = 0.0, up = 0.0
        if let last = lastNet, elapsed > 0 {
            down = bytes.down >= last.down ? Double(bytes.down - last.down) / elapsed : 0
            up = bytes.up >= last.up ? Double(bytes.up - last.up) / elapsed : 0
        }
        lastNet = bytes
        return NetSample(down: down, up: up, received: bytes.down, sent: bytes.up, interfaces: Self.interfaces())
    }

    private static func netBytes() -> (down: UInt64, up: UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var len = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &len, nil, 0) == 0, len > 0 else { return (0, 0) }
        var buffer = [UInt8](repeating: 0, count: len + 4096)
        var got = buffer.count
        guard sysctl(&mib, UInt32(mib.count), &buffer, &got, nil, 0) == 0 else { return (0, 0) }
        let flagsAt = 8, ibytesAt = 96, obytesAt = 104
        var down: UInt64 = 0, up: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + obytesAt + 8 <= got {
                let length = Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                if length == 0 { break }
                if raw[offset + 3] == UInt8(RTM_IFINFO2), offset + length <= got {
                    let flags = raw.loadUnaligned(fromByteOffset: offset + flagsAt, as: Int32.self)
                    if flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                        down &+= raw.loadUnaligned(fromByteOffset: offset + ibytesAt, as: UInt64.self)
                        up &+= raw.loadUnaligned(fromByteOffset: offset + obytesAt, as: UInt64.self)
                    }
                }
                offset += length
            }
        }
        return (down, up)
    }

    private static func interfaces() -> [InterfaceSample] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [] }
        defer { freeifaddrs(head) }
        var out: [InterfaceSample] = []
        var cursor = head
        while let entry = cursor {
            let item = entry.pointee
            cursor = item.ifa_next
            let flags = Int32(item.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0, let address = item.ifa_addr,
                  Int32(address.pointee.sa_family) == AF_INET else { continue }
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let shown = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { inet in
                withUnsafePointer(to: inet.pointee.sin_addr) { inet_ntop(AF_INET, $0, &text, socklen_t(text.count)) }
            }
            guard shown != nil else { continue }
            out.append(InterfaceSample(name: String(cString: item.ifa_name), address: String(cString: text)))
        }
        return out.sorted { $0.name < $1.name }
    }

    private func processPass(elapsed: Double) -> (count: Int, threads: Int, watts: Double, tops: Tops) {
        let pids = Self.pids()
        var seen: [Int32: ProcessPrevious] = [:]
        seen.reserveCapacity(pids.count)
        var groups: [String: ProcessTotals] = [:]
        var threads = 0
        var watts = 0.0
        for pid in pids {
            var task = proc_taskinfo()
            let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize { threads += Int(task.pti_threadnum) }
            var usage = rusage_info_v6()
            let hasUsage = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            } == 0
            guard hasUsage else { continue }
            let cpuTime = Double(usage.ri_user_time + usage.ri_system_time) * timebase
            let energy = usage.ri_energy_nj
            let disk = usage.ri_diskio_bytesread &+ usage.ri_diskio_byteswritten
            let current = ProcessPrevious(cpuTime: cpuTime, energy: energy, disk: disk)
            seen[pid] = current
            var cpu = 0.0, power = 0.0, diskRate = 0.0
            if elapsed > 0, let before = machinePrevious[pid] {
                cpu = max(0, cpuTime - before.cpuTime) / elapsed * 100
                power = energy >= before.energy ? Double(energy - before.energy) / (elapsed * 1e9) : 0
                diskRate = disk >= before.disk ? Double(disk - before.disk) / elapsed : 0
            }
            watts += power
            let name = Self.processName(pid)
            var totals = groups[name] ?? ProcessTotals()
            totals.count += 1
            totals.cpu += cpu
            totals.memory += Double(usage.ri_phys_footprint)
            totals.energy += power
            totals.disk += diskRate
            groups[name] = totals
        }
        machinePrevious = seen
        func top(_ limit: Int, _ value: (ProcessTotals) -> Double) -> [TopEntry] {
            groups.compactMap { name, totals -> TopEntry? in
                let v = value(totals)
                return v > 0 ? TopEntry(name: name, count: totals.count, value: Self.round4(v)) : nil
            }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.name < $1.name }
            .prefix(limit).map { $0 }
        }
        let tops = Tops(cpu: top(8) { $0.cpu }, memory: top(10) { $0.memory }, energy: top(8) { $0.energy }, disk: top(8) { $0.disk })
        return (pids.count, threads, watts, tops)
    }

    private func readPower(apps: Double, now: Double) -> PowerSample {
        var source = "Power Adapter"
        var battery: Int?
        var charging = false
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() {
            if let kind = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?, kind == kIOPMBatteryPowerKey {
                source = "Battery"
            }
            if let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef], let first = list.first,
               let description = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue() as? [String: Any],
               let capacity = (description[kIOPSCurrentCapacityKey] as? NSNumber)?.intValue {
                let maximum = max(1, (description[kIOPSMaxCapacityKey] as? NSNumber)?.intValue ?? 100)
                battery = min(100, max(0, capacity * 100 / maximum))
                charging = (description[kIOPSIsChargingKey] as? NSNumber)?.boolValue ?? false
            }
        }
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = "Nominal"
        case .fair: thermal = "Fair"
        case .serious: thermal = "Serious"
        case .critical: thermal = "Critical"
        @unknown default: thermal = "Nominal"
        }
        let temps = thermometer.read(now: now)
        return PowerSample(
            apps: Self.round4(apps), source: source, battery: battery, charging: charging, thermal: thermal,
            awake: Self.assertions(), cpuTemp: temps.cpu, cpuTempMax: temps.cpuMax, storageTemp: temps.storage
        )
    }

    private static func assertions() -> [Assertion] {
        var out: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&out) == kIOReturnSuccess, let dict = out?.takeRetainedValue() as NSDictionary? else { return [] }
        let awakeKinds: Set<String> = [
            "PreventUserIdleSystemSleep", "PreventUserIdleDisplaySleep", "PreventSystemSleep",
            "NoIdleSleepAssertion", "NoDisplaySleepAssertion",
        ]
        let displayKinds: Set<String> = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"]
        var found: [Assertion] = []
        for (key, value) in dict {
            guard let pid = (key as? NSNumber)?.int32Value, let list = value as? [[String: Any]] else { continue }
            var reason: String?
            var display = false
            for item in list {
                guard let kind = item["AssertType"] as? String, awakeKinds.contains(kind) else { continue }
                let isDisplay = displayKinds.contains(kind)
                if reason != nil, display, !isDisplay { continue }
                display = isDisplay
                reason = item["AssertName"] as? String ?? kind
            }
            guard let reason else { continue }
            found.append(Assertion(name: processName(pid), reason: reason))
        }
        return found.sorted { $0.name != $1.name ? $0.name < $1.name : $0.reason < $1.reason }
    }

    private static func processName(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 { return String(cString: buffer) }
        var bsd = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bsd, size) == size else { return String(pid) }
        let comm = text(&bsd.pbsi_comm)
        return comm.isEmpty ? String(pid) : comm
    }

    private func charts(now: Double, range: Double) -> Charts {
        let columns = 60
        let span = max(0, range)
        let slack = max(2.5, span / Double(columns - 1))
        var series = [[Double]](repeating: [Double](repeating: 0, count: columns), count: 11)
        for i in 0..<columns {
            let t = now - span * Double(columns - 1 - i) / Double(columns - 1)
            guard let point = newest(atOrBefore: t + slack), point.t >= t - slack else { continue }
            for k in 0..<min(11, point.values.count) { series[k][i] = Self.round4(point.values[k]) }
        }
        return Charts(
            cpuUser: series[0], cpuSystem: series[1], memApp: series[2], memWired: series[3], memCompressed: series[4],
            gpu: series[5], diskRead: series[6], diskWrite: series[7], netDown: series[8], netUp: series[9], power: series[10]
        )
    }

    private func newest(atOrBefore t: Double) -> ChartPoint? {
        var lo = 0, hi = history.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if history[mid].t <= t { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? history[lo - 1] : nil
    }

    private static func round4(_ x: Double) -> Double {
        guard x.isFinite, x != 0 else { return 0 }
        let exponent = 3 - floor(log10(abs(x)))
        guard exponent.isFinite else { return x }
        if exponent <= 0 {
            let step = pow(10, -exponent)
            return (x / step).rounded() * step
        }
        let scale = pow(10, exponent)
        return (x * scale).rounded() / scale
    }

    private func loadAverage() -> [Double] {
        var load = [Double](repeating: 0, count: 3)
        return getloadavg(&load, 3) == 3 ? load.map(Self.round4) : [0, 0, 0]
    }

    private func processes(appPids: Set<Int32>, elapsed: Double) -> [ProcessSample] {
        let pids = Self.pids()
        var seen: [Int32: (cpuTime: Double, disk: UInt64)] = [:]
        var out: [ProcessSample] = []
        out.reserveCapacity(pids.count)
        for pid in pids {
            var bsd = proc_bsdshortinfo()
            let bsdSize = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bsd, bsdSize) == bsdSize else { continue }
            var task = proc_taskinfo()
            let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
            let hasTask = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize) == taskSize
            var usage = rusage_info_v4()
            let hasUsage = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            } == 0
            let cpuTime = hasUsage ? Double(usage.ri_user_time + usage.ri_system_time) * timebase : 0
            let disk = hasUsage ? usage.ri_diskio_bytesread &+ usage.ri_diskio_byteswritten : 0
            seen[pid] = (cpuTime, disk)
            let before = lastProcess[pid] ?? (cpuTime, disk)
            let cpu = elapsed > 0 ? max(0, cpuTime - before.cpuTime) / elapsed * 100 : 0
            let diskRate = elapsed > 0 && disk >= before.disk ? Double(disk - before.disk) / elapsed : 0
            let uid = bsd.pbsi_uid
            out.append(ProcessSample(
                pid: pid, name: name(pid: pid, bsd: &bsd), user: user(uid), mine: uid == ownUid,
                app: appPids.contains(pid), cpu: cpu,
                memory: hasUsage ? usage.ri_phys_footprint : (hasTask ? task.pti_resident_size : 0),
                threads: hasTask ? task.pti_threadnum : 0, cpuTime: cpuTime,
                disk: Self.round4(diskRate), bundle: Self.bundleName(pid)
            ))
        }
        lastProcess = seen
        return out
    }

    private static func bundleName(_ pid: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        let path = String(cString: buffer)
        guard let range = path.range(of: ".app/") else { return "" }
        let app = path[..<range.lowerBound]
        return app.split(separator: "/").last.map(String.init) ?? ""
    }

    private func name(pid: Int32, bsd: inout proc_bsdshortinfo) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &buffer, UInt32(buffer.count)) > 0 { return String(cString: buffer) }
        return withUnsafeBytes(of: &bsd.pbsi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private func user(_ uid: uid_t) -> String {
        if let name = users[uid] { return name }
        let name = getpwuid(uid).map { String(cString: $0.pointee.pw_name) } ?? String(uid)
        users[uid] = name
        return name
    }

    private static func each(_ className: String, _ body: (io_registry_entry_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(className), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            body(entry)
            IOObjectRelease(entry)
        }
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func text<T>(_ tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func sysctlInt(_ key: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(key, &value, &size, nil, 0) == 0 else { return nil }
        switch size {
        case 4: return Int64(Int32(truncatingIfNeeded: value))
        case 8: return value
        default: return nil
        }
    }

    private static func sysctlString(_ key: String) -> String? {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}

private final class Thermometer {
    private typealias Create = @convention(c) (CFAllocator?) -> UnsafeMutableRawPointer?
    private typealias SetMatching = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (UnsafeMutableRawPointer) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (UnsafeRawPointer, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (UnsafeRawPointer, Int64, Int32, Int64) -> UnsafeMutableRawPointer?
    private typealias FloatValue = @convention(c) (UnsafeMutableRawPointer, Int32) -> Double

    private let temperatureEvent: Int64 = 15
    private var tried = false
    private var services: CFArray?
    private var sensors: [(service: UnsafeRawPointer, cpu: Bool)] = []
    private var copyEvent: CopyEvent?
    private var floatValue: FloatValue?
    private var lastRead: Double?
    private var cached: (cpu: Double?, cpuMax: Double?, storage: Double?) = (nil, nil, nil)

    func read(now: Double) -> (cpu: Double?, cpuMax: Double?, storage: Double?) {
        if let last = lastRead, now - last < 10 { return cached }
        lastRead = now
        cached = measure()
        return cached
    }

    private func open() -> Bool {
        if tried { return copyEvent != nil && floatValue != nil }
        tried = true
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW),
              let createSymbol = dlsym(handle, "IOHIDEventSystemClientCreate"),
              let matchingSymbol = dlsym(handle, "IOHIDEventSystemClientSetMatching"),
              let servicesSymbol = dlsym(handle, "IOHIDEventSystemClientCopyServices"),
              let propertySymbol = dlsym(handle, "IOHIDServiceClientCopyProperty"),
              let eventSymbol = dlsym(handle, "IOHIDServiceClientCopyEvent"),
              let valueSymbol = dlsym(handle, "IOHIDEventGetFloatValue") else { return false }
        let create = unsafeBitCast(createSymbol, to: Create.self)
        let setMatching = unsafeBitCast(matchingSymbol, to: SetMatching.self)
        let copyServices = unsafeBitCast(servicesSymbol, to: CopyServices.self)
        let copyProperty = unsafeBitCast(propertySymbol, to: CopyProperty.self)
        guard let client = create(kCFAllocatorDefault) else { return false }
        let matching = ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary
        _ = setMatching(client, matching)
        guard let list = copyServices(client)?.takeRetainedValue() else { return false }
        services = list
        for i in 0..<CFArrayGetCount(list) {
            guard let service = CFArrayGetValueAtIndex(list, i),
                  let name = copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String else { continue }
            let cpu = name.hasPrefix("PMU tdie") || name.hasPrefix("pACC") || name.hasPrefix("eACC")
            guard cpu || name.contains("NAND") else { continue }
            sensors.append((service, cpu))
        }
        copyEvent = unsafeBitCast(eventSymbol, to: CopyEvent.self)
        floatValue = unsafeBitCast(valueSymbol, to: FloatValue.self)
        return true
    }

    private func measure() -> (cpu: Double?, cpuMax: Double?, storage: Double?) {
        guard open(), let copyEvent, let floatValue else { return (nil, nil, nil) }
        var cpuSum = 0.0, cpuCount = 0, cpuMax = 0.0
        var storageSum = 0.0, storageCount = 0
        let field = Int32(truncatingIfNeeded: temperatureEvent << 16)
        for sensor in sensors {
            guard let event = copyEvent(sensor.service, temperatureEvent, 0, 0) else { continue }
            let value = floatValue(event, field)
            Unmanaged<AnyObject>.fromOpaque(event).release()
            guard value > 0, value <= 150 else { continue }
            if sensor.cpu {
                cpuSum += value
                cpuCount += 1
                cpuMax = max(cpuMax, value)
            } else {
                storageSum += value
                storageCount += 1
            }
        }
        let round = { (x: Double) in (x * 10).rounded() / 10 }
        return (
            cpuCount > 0 ? round(cpuSum / Double(cpuCount)) : nil,
            cpuCount > 0 ? round(cpuMax) : nil,
            storageCount > 0 ? round(storageSum / Double(storageCount)) : nil
        )
    }
}

enum Quitting {
    @MainActor static func quit(pid: Int32, force: Bool) -> (ok: Bool, message: String) {
        if let app = NSRunningApplication(processIdentifier: pid) {
            let name = app.localizedName ?? String(pid)
            let sent = force ? app.forceTerminate() : app.terminate()
            return sent ? (true, "Asked \(name) to quit") : (false, "\(name) did not accept the request")
        }
        if Darwin.kill(pid, force ? SIGKILL : SIGTERM) == 0 { return (true, "Sent \(force ? "SIGKILL" : "SIGTERM") to \(pid)") }
        return (false, "Cannot signal \(pid): \(String(cString: strerror(errno)))")
    }
}
