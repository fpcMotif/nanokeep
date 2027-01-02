use std::ffi::{CStr, CString, c_int};
use std::mem::{MaybeUninit, size_of};
use std::net::Ipv4Addr;

pub const MAX_CORES: usize = 64;
pub const HISTORY_LEN: usize = 1800;

unsafe extern "C" {
    static vm_kernel_page_size: usize;
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Range {
    M1,
    M5,
    M15,
    #[default]
    H1,
}

impl Range {
    pub const ALL: [Range; 4] = [Range::M1, Range::M5, Range::M15, Range::H1];

    pub fn seconds(self) -> f64 {
        match self {
            Range::M1 => 60.0,
            Range::M5 => 5.0 * 60.0,
            Range::M15 => 15.0 * 60.0,
            Range::H1 => 3600.0,
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Range::M1 => "1m",
            Range::M5 => "5m",
            Range::M15 => "15m",
            Range::H1 => "1h",
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Pressure {
    #[default]
    Normal,
    Elevated,
    Critical,
}

impl Pressure {
    pub fn title(self) -> &'static str {
        match self {
            Pressure::Normal => "Normal",
            Pressure::Elevated => "Elevated",
            Pressure::Critical => "Critical",
        }
    }
}

/// Matches Darwin `vm_statistics64` rev1 (152 bytes = 38 `c_int`s), matching
/// `src/metrics.zig` and `mach2::vm_statistics::vm_statistics64`.
#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct VmStats {
    pub free_count: u32,
    pub active_count: u32,
    pub inactive_count: u32,
    pub wire_count: u32,
    pub zero_fill_count: u64,
    pub reactivations: u64,
    pub pageins: u64,
    pub pageouts: u64,
    pub faults: u64,
    pub cow_faults: u64,
    pub lookups: u64,
    pub hits: u64,
    pub purges: u64,
    pub purgeable_count: u32,
    pub speculative_count: u32,
    pub decompressions: u64,
    pub compressions: u64,
    pub swapins: u64,
    pub swapouts: u64,
    pub compressor_page_count: u32,
    pub throttled_count: u32,
    pub external_page_count: u32,
    pub internal_page_count: u32,
    pub total_uncompressed_pages_in_compressor: u64,
}

pub(crate) fn kernel_page_size() -> u64 {
    // SAFETY: `vm_kernel_page_size` is a read-only kernel page-size global
    // initialized by libsystem before main.
    unsafe { vm_kernel_page_size as u64 }
}

pub(crate) fn read_vm_stats() -> Option<VmStats> {
    let mut vm = MaybeUninit::<VmStats>::zeroed();
    let mut vcount = (size_of::<VmStats>() / size_of::<c_int>()) as libc::mach_msg_type_number_t;
    // SAFETY: `vm` has `vcount` `c_int` slots initialized to zero, and
    // `mach_host_self()` returns the host port for this task.
    let rc = unsafe {
        libc::host_statistics64(
            libc::mach_host_self(),
            libc::HOST_VM_INFO64,
            vm.as_mut_ptr().cast(),
            &mut vcount,
        )
    };
    if rc != 0 {
        return None;
    }
    // SAFETY: `vm` was zero-initialized and populated by `host_statistics64`.
    Some(unsafe { vm.assume_init() })
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Cpu {
    pub user: f32,
    pub system: f32,
    pub cores: [f32; MAX_CORES],
    pub count: usize,
    pub efficiency: usize,
    pub load: [f64; 3],
}

impl Default for Cpu {
    fn default() -> Self {
        Self {
            user: 0.0,
            system: 0.0,
            cores: [0.0; MAX_CORES],
            count: 0,
            efficiency: 0,
            load: [0.0; 3],
        }
    }
}

impl Cpu {
    pub fn busy(&self) -> f32 {
        self.user + self.system
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Memory {
    pub total: u64,
    pub app: u64,
    pub wired: u64,
    pub compressed: u64,
    pub cached: u64,
    pub swap_used: u64,
    pub swap_total: u64,
    pub pressure: f32,
    pub level: Pressure,
    pub pageins: f32,
    pub swapouts: f32,
}

impl Memory {
    pub fn used(&self) -> u64 {
        self.app + self.wired + self.compressed
    }

    pub fn free(&self) -> u64 {
        self.total
            .saturating_sub(self.used())
            .saturating_sub(self.cached)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Disk {
    pub read: f32,
    pub write: f32,
    pub read_total: u64,
    pub written_total: u64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Net {
    pub in_rate: f32,
    pub out_rate: f32,
    pub received: u64,
    pub sent: u64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct NetBytes {
    pub in_bytes: u64,
    pub out_bytes: u64,
}

pub fn net_bytes() -> NetBytes {
    const GROWTH_ROOM: usize = 4096;
    let mut mib = [libc::CTL_NET, libc::PF_ROUTE, 0, 0, libc::NET_RT_IFLIST2, 0];
    let mut len = 0usize;
    // SAFETY: querying the required buffer size with a null output pointer.
    let rc = unsafe {
        libc::sysctl(
            mib.as_mut_ptr(),
            mib.len() as u32,
            std::ptr::null_mut(),
            &mut len,
            std::ptr::null_mut(),
            0,
        )
    };
    if rc != 0 || len == 0 {
        return NetBytes::default();
    }
    let mut buf = vec![0u8; len + GROWTH_ROOM];
    let mut got = buf.len();
    // SAFETY: `buf` is writable for `got` bytes.
    let rc = unsafe {
        libc::sysctl(
            mib.as_mut_ptr(),
            mib.len() as u32,
            buf.as_mut_ptr().cast(),
            &mut got,
            std::ptr::null_mut(),
            0,
        )
    };
    if rc != 0 {
        return NetBytes::default();
    }
    sum_interfaces(&buf[..got.min(buf.len())])
}

pub fn sum_interfaces(buf: &[u8]) -> NetBytes {
    const RTM_IFINFO2: u8 = 0x12;
    const IFF_UP: i32 = 0x1;
    const IFF_LOOPBACK: i32 = 0x8;
    const TYPE_AT: usize = 3;
    const FLAGS_AT: usize = 8;
    const IBYTES_AT: usize = 96;
    const OBYTES_AT: usize = 104;
    const MIN_LEN: usize = OBYTES_AT + size_of::<u64>();

    let mut out = NetBytes::default();
    let mut off = 0usize;
    while off + MIN_LEN <= buf.len() {
        let msglen = u16::from_le_bytes([buf[off], buf[off + 1]]) as usize;
        if msglen == 0 {
            break;
        }
        if buf[off + TYPE_AT] == RTM_IFINFO2 && msglen >= MIN_LEN && off + msglen <= buf.len() {
            let flags = i32_le(buf, off + FLAGS_AT);
            if flags & IFF_UP != 0 && flags & IFF_LOOPBACK == 0 {
                out.in_bytes += u64_le(buf, off + IBYTES_AT);
                out.out_bytes += u64_le(buf, off + OBYTES_AT);
            }
        }
        off += msglen;
    }
    out
}

pub fn list_ipv4_interfaces() -> Vec<(String, String)> {
    let mut list: *mut libc::ifaddrs = std::ptr::null_mut();
    // SAFETY: `getifaddrs` writes a valid linked-list head or leaves `list` null.
    if unsafe { libc::getifaddrs(&mut list) } != 0 || list.is_null() {
        return Vec::new();
    }
    let mut out = Vec::new();
    let mut it = list;
    while !it.is_null() {
        // SAFETY: `it` is a non-null node owned by `list` until `freeifaddrs`.
        let ifa = unsafe { &*it };
        let up = (ifa.ifa_flags as c_int) & libc::IFF_UP != 0;
        let loopback = (ifa.ifa_flags as c_int) & libc::IFF_LOOPBACK != 0;
        if up && !loopback && !ifa.ifa_addr.is_null() && !ifa.ifa_name.is_null() {
            // SAFETY: `ifa_addr` is non-null and points to a `sockaddr` header.
            let family = unsafe { (*ifa.ifa_addr).sa_family } as c_int;
            if family == libc::AF_INET {
                // SAFETY: `sa_family == AF_INET`, so `ifa_addr` holds a `sockaddr_in`.
                let sin = unsafe { ifa.ifa_addr.cast::<libc::sockaddr_in>().read_unaligned() };
                // `s_addr` stores IPv4 octets in network byte order; `to_ne_bytes`
                // preserves wire order identically to `inet_ntop(AF_INET, ...)`.
                let ip = Ipv4Addr::from(sin.sin_addr.s_addr.to_ne_bytes()).to_string();
                // SAFETY: `ifa_name` is a non-null NUL-terminated interface name.
                let name = unsafe { CStr::from_ptr(ifa.ifa_name) }
                    .to_string_lossy()
                    .into_owned();
                out.push((name, ip));
            }
        }
        it = ifa.ifa_next;
    }
    // SAFETY: `list` was allocated by a successful `getifaddrs` call above.
    unsafe { libc::freeifaddrs(list) };
    out
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Sample {
    pub t: f64,
    pub cpu_user: f32,
    pub cpu_system: f32,
    pub mem_app: f32,
    pub mem_wired: f32,
    pub mem_compressed: f32,
    pub mem_cached: f32,
    pub gpu: f32,
    pub disk_read: f32,
    pub disk_write: f32,
    pub net_in: f32,
    pub net_out: f32,
    pub power: f32,
}

#[derive(Clone, Debug, Default)]
pub struct History {
    items: Vec<Sample>,
    head: usize,
}

impl History {
    pub fn push(&mut self, s: Sample) {
        if self.items.len() < HISTORY_LEN {
            self.items.push(s);
        } else {
            self.items[self.head] = s;
            self.head = (self.head + 1) % HISTORY_LEN;
        }
    }

    pub fn len(&self) -> usize {
        self.items.len()
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    pub fn get(&self, i: usize) -> Sample {
        self.items[(self.head + i) % HISTORY_LEN]
    }

    pub fn last(&self) -> Option<Sample> {
        if self.is_empty() {
            None
        } else {
            Some(self.get(self.len() - 1))
        }
    }

    pub fn at(&self, t: f64, slack: f64) -> Option<Sample> {
        if self.is_empty() {
            return None;
        }
        if t < self.get(0).t - slack {
            return None;
        }
        let mut lo = 0usize;
        let mut hi = self.len();
        while hi - lo > 1 {
            let mid = (lo + hi) / 2;
            if self.get(mid).t <= t {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        Some(self.get(lo))
    }

    pub fn column(&self, now: f64, span: f64, cols: usize, i: usize, slack: f64) -> Option<Sample> {
        let step = span / cols.max(1) as f64;
        let offset = cols.saturating_sub(1).saturating_sub(i) as f64;
        let t = now - step * offset;
        self.at(t, slack)
    }

    pub fn peak(&self, since: f64, field: impl Fn(&Sample) -> f32) -> f32 {
        let mut m = 0.0f32;
        for i in (0..self.len()).rev() {
            let s = self.get(i);
            if s.t < since {
                break;
            }
            m = m.max(field(&s));
        }
        m
    }

    pub fn average(&self, since: f64, field: impl Fn(&Sample) -> f32) -> f32 {
        let mut sum = 0.0f64;
        let mut n = 0usize;
        for i in (0..self.len()).rev() {
            let s = self.get(i);
            if s.t < since {
                break;
            }
            sum += f64::from(field(&s));
            n += 1;
        }
        if n == 0 { 0.0 } else { (sum / n as f64) as f32 }
    }
}

pub struct Metrics {
    pub cpu: Cpu,
    pub memory: Memory,
    pub gpu: crate::iokit::Gpu,
    pub disk: Disk,
    pub net: Net,
    pub temps: crate::iokit::Temps,
    pub power: crate::iokit::Power,
    pub thermal: crate::iokit::Thermal,
    pub history: History,
    pub samples: usize,
    thermometer: crate::iokit::Thermometer,
    prev_ticks: [[u64; 3]; MAX_CORES],
    prev_pageins: u64,
    prev_swapouts: u64,
    prev_disk: crate::iokit::DiskBytes,
    prev_net: NetBytes,
    prev_t: f64,
}

impl Default for Metrics {
    fn default() -> Self {
        Self::init()
    }
}

impl Metrics {
    pub fn init() -> Self {
        let cpu = Cpu {
            efficiency: sysctl_int("hw.perflevel1.logicalcpu").unwrap_or(0).max(0) as usize,
            ..Cpu::default()
        };
        let memory = Memory {
            total: sysctl_int("hw.memsize").unwrap_or(0).max(0) as u64,
            ..Memory::default()
        };
        Self {
            cpu,
            memory,
            gpu: crate::iokit::Gpu::default(),
            disk: Disk::default(),
            net: Net::default(),
            temps: crate::iokit::Temps::default(),
            power: crate::iokit::Power::default(),
            thermal: crate::iokit::Thermal::Nominal,
            history: History::default(),
            samples: 0,
            thermometer: crate::iokit::Thermometer::new(),
            prev_ticks: [[0; 3]; MAX_CORES],
            prev_pageins: 0,
            prev_swapouts: 0,
            prev_disk: crate::iokit::DiskBytes::default(),
            prev_net: NetBytes::default(),
            prev_t: 0.0,
        }
    }

    pub fn sample(&mut self, now: f64, power_watts: f32) {
        let wall = now - self.prev_t;
        let first = self.samples == 0;
        self.read_cpu(first);
        self.read_memory(first, wall);
        self.gpu = crate::iokit::gpu();
        let d = crate::iokit::disk_bytes();
        if !first && wall > 0.0 {
            self.disk.read = (d.read.saturating_sub(self.prev_disk.read) as f64 / wall) as f32;
            self.disk.write =
                (d.written.saturating_sub(self.prev_disk.written) as f64 / wall) as f32;
        }
        self.disk.read_total = d.read;
        self.disk.written_total = d.written;
        self.prev_disk = d;

        let n = net_bytes();
        if !first && wall > 0.0 {
            self.net.in_rate =
                (n.in_bytes.saturating_sub(self.prev_net.in_bytes) as f64 / wall) as f32;
            self.net.out_rate =
                (n.out_bytes.saturating_sub(self.prev_net.out_bytes) as f64 / wall) as f32;
        }
        self.net.received = n.in_bytes;
        self.net.sent = n.out_bytes;
        self.prev_net = n;

        self.temps = self.thermometer.read();
        self.power = crate::iokit::power();
        self.thermal = crate::iokit::thermal();
        self.prev_t = now;
        self.samples += 1;
        if first {
            return;
        }
        let total = self.memory.total.max(1) as f32;
        self.history.push(Sample {
            t: now,
            cpu_user: self.cpu.user,
            cpu_system: self.cpu.system,
            mem_app: self.memory.app as f32 / total,
            mem_wired: self.memory.wired as f32 / total,
            mem_compressed: self.memory.compressed as f32 / total,
            mem_cached: self.memory.cached as f32 / total,
            gpu: self.gpu.device,
            disk_read: self.disk.read,
            disk_write: self.disk.write,
            net_in: self.net.in_rate,
            net_out: self.net.out_rate,
            power: power_watts,
        });
    }

    fn read_cpu(&mut self, first: bool) {
        let mut cpus: libc::natural_t = 0;
        let mut info: libc::processor_info_array_t = std::ptr::null_mut();
        let mut count: libc::mach_msg_type_number_t = 0;
        // SAFETY: `host_processor_info` allocates `info` with `count` elements on success.
        let rc = unsafe {
            libc::host_processor_info(
                libc::mach_host_self(),
                libc::PROCESSOR_CPU_LOAD_INFO,
                &mut cpus,
                &mut info,
                &mut count,
            )
        };
        if rc != 0 || info.is_null() {
            return;
        }
        // SAFETY: `info` points to `count` `c_int` values allocated by the kernel.
        let data = unsafe { std::slice::from_raw_parts(info, count as usize) };
        let stride = libc::CPU_STATE_MAX as usize;
        let n = (cpus as usize).min(MAX_CORES).min(data.len() / stride);
        let mut user = 0u64;
        let mut sys = 0u64;
        let mut all = 0u64;
        for (i, t) in data.chunks_exact(stride).take(n).enumerate() {
            let now = [
                u64::from(t[libc::CPU_STATE_USER as usize] as u32)
                    + u64::from(t[libc::CPU_STATE_NICE as usize] as u32),
                u64::from(t[libc::CPU_STATE_SYSTEM as usize] as u32),
                u64::from(t[libc::CPU_STATE_IDLE as usize] as u32),
            ];
            let before = self.prev_ticks[i];
            let du = now[0].saturating_sub(before[0]);
            let ds = now[1].saturating_sub(before[1]);
            let di = now[2].saturating_sub(before[2]);
            let sum = du + ds + di;
            if !first && sum > 0 {
                self.cpu.cores[i] = ((du + ds) as f64 / sum as f64 * 100.0) as f32;
            }
            user += du;
            sys += ds;
            all += sum;
            self.prev_ticks[i] = now;
        }
        // SAFETY: `info` and `count * size_of::<c_int>()` match the allocation
        // returned by `host_processor_info`.
        unsafe {
            libc::vm_deallocate(
                mach2::traps::mach_task_self(),
                info as libc::vm_address_t,
                count as usize * size_of::<c_int>(),
            );
        }
        self.cpu.count = n;
        if !first && all > 0 {
            self.cpu.user = (user as f64 / all as f64 * 100.0) as f32;
            self.cpu.system = (sys as f64 / all as f64 * 100.0) as f32;
        }
        // SAFETY: `self.cpu.load` has room for 3 `f64` values.
        unsafe {
            libc::getloadavg(self.cpu.load.as_mut_ptr(), 3);
        }
    }

    fn read_memory(&mut self, first: bool, wall: f64) {
        if let Some(vm) = read_vm_stats() {
            let page = kernel_page_size();
            self.memory.app =
                u64::from(vm.internal_page_count.saturating_sub(vm.purgeable_count)) * page;
            self.memory.wired = u64::from(vm.wire_count) * page;
            self.memory.compressed = u64::from(vm.compressor_page_count) * page;
            self.memory.cached =
                (u64::from(vm.external_page_count) + u64::from(vm.purgeable_count)) * page;
            if !first && wall > 0.0 {
                self.memory.pageins =
                    (vm.pageins.saturating_sub(self.prev_pageins) as f64 / wall) as f32;
                self.memory.swapouts =
                    (vm.swapouts.saturating_sub(self.prev_swapouts) as f64 / wall) as f32;
            }
            self.prev_pageins = vm.pageins;
            self.prev_swapouts = vm.swapouts;
        }

        let mut swap = MaybeUninit::<libc::xsw_usage>::zeroed();
        let mut len = size_of::<libc::xsw_usage>();
        // SAFETY: `swap` is writable for `len` bytes and `"vm.swapusage"` is NUL-terminated.
        let rc = unsafe {
            libc::sysctlbyname(
                c"vm.swapusage".as_ptr(),
                swap.as_mut_ptr().cast(),
                &mut len,
                std::ptr::null_mut(),
                0,
            )
        };
        if rc == 0 {
            // SAFETY: `swap` was zero-initialized and populated by `sysctlbyname`.
            let swap = unsafe { swap.assume_init() };
            self.memory.swap_used = swap.xsu_used;
            self.memory.swap_total = swap.xsu_total;
        }

        if let Some(free) = sysctl_int("kern.memorystatus_level") {
            self.memory.pressure = (100 - free.clamp(0, 100)) as f32;
        }
        self.memory.level = match sysctl_int("kern.memorystatus_vm_pressure_level").unwrap_or(1) {
            4 => Pressure::Critical,
            2 => Pressure::Elevated,
            _ => Pressure::Normal,
        };
    }
}

pub fn sysctl_int(name: &str) -> Option<i64> {
    let cname = CString::new(name).ok()?;
    let mut buf = [0u8; 8];
    let mut len = buf.len();
    // SAFETY: `cname` is NUL-terminated and `buf` is writable for `len` bytes.
    let rc = unsafe {
        libc::sysctlbyname(
            cname.as_ptr(),
            buf.as_mut_ptr().cast(),
            &mut len,
            std::ptr::null_mut(),
            0,
        )
    };
    if rc != 0 {
        return None;
    }
    match len {
        4 => Some(i64::from(i32_le(&buf, 0))),
        8 => Some(i64::from_le_bytes(buf)),
        _ => None,
    }
}

pub fn sysctl_text(name: &str) -> String {
    let Ok(cname) = CString::new(name) else {
        return String::new();
    };
    let mut buf = [0u8; 256];
    let mut len = buf.len();
    // SAFETY: `cname` is NUL-terminated and `buf` is writable for `len` bytes.
    let rc = unsafe {
        libc::sysctlbyname(
            cname.as_ptr(),
            buf.as_mut_ptr().cast(),
            &mut len,
            std::ptr::null_mut(),
            0,
        )
    };
    if rc != 0 {
        return String::new();
    }
    let slice = &buf[..len.min(buf.len())];
    let end = slice.iter().position(|&b| b == 0).unwrap_or(slice.len());
    String::from_utf8_lossy(&slice[..end]).into_owned()
}

fn i32_le(buf: &[u8], at: usize) -> i32 {
    i32::from_le_bytes([buf[at], buf[at + 1], buf[at + 2], buf[at + 3]])
}

fn u64_le(buf: &[u8], at: usize) -> u64 {
    u64::from_le_bytes([
        buf[at],
        buf[at + 1],
        buf[at + 2],
        buf[at + 3],
        buf[at + 4],
        buf[at + 5],
        buf[at + 6],
        buf[at + 7],
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    fn write_ifinfo(buf: &mut [u8], flags: i32, in_bytes: u64, out_bytes: u64) {
        buf.fill(0);
        let len = (buf.len() as u16).to_le_bytes();
        buf[0..2].copy_from_slice(&len);
        buf[3] = 0x12; // RTM_IFINFO2
        buf[8..12].copy_from_slice(&flags.to_le_bytes());
        buf[96..104].copy_from_slice(&in_bytes.to_le_bytes());
        buf[104..112].copy_from_slice(&out_bytes.to_le_bytes());
    }

    #[test]
    fn sum_interfaces_skips_loopback_and_down() {
        const N: usize = 160;
        const IFF_UP: i32 = 0x1;
        const IFF_LOOPBACK: i32 = 0x8;
        let mut buf = [0u8; 3 * N];
        write_ifinfo(&mut buf[0..N], IFF_UP, 1000, 10);
        write_ifinfo(&mut buf[N..2 * N], IFF_UP | IFF_LOOPBACK, 5000, 50);
        write_ifinfo(&mut buf[2 * N..3 * N], 0, 7000, 70);
        let got = sum_interfaces(&buf);
        assert_eq!(got.in_bytes, 1000);
        assert_eq!(got.out_bytes, 10);
    }

    #[test]
    fn history_lookup_columns_stats_and_wraparound() {
        let mut h = History::default();
        assert!(h.is_empty());
        assert_eq!(h.at(5.0, 1.0), None);
        for i in 0..5 {
            h.push(Sample {
                t: (i * 2) as f64,
                gpu: (i * 10) as f32,
                ..Sample::default()
            });
        }
        assert_eq!(h.len(), 5);
        assert_eq!(h.at(5.0, 1.0).map(|s| s.gpu), Some(20.0));
        assert_eq!(h.at(100.0, 1.0).map(|s| s.gpu), Some(40.0));
        assert_eq!(h.at(-0.5, 1.0).map(|s| s.gpu), Some(0.0));
        assert_eq!(h.at(-3.0, 1.0), None);
        assert_eq!(h.column(8.0, 8.0, 4, 3, 1.0).map(|s| s.gpu), Some(40.0));
        assert_eq!(h.column(8.0, 8.0, 4, 0, 1.0).map(|s| s.gpu), Some(10.0));
        assert_eq!(h.column(8.0, 8.0, 4, 2, 1.0).map(|s| s.gpu), Some(30.0));
        assert_eq!(h.column(8.0, 60.0, 4, 0, 1.0), None);
        assert_eq!(h.peak(3.0, |s| s.gpu), 40.0);
        assert_eq!(h.average(3.0, |s| s.gpu), 30.0);
        for i in 0..HISTORY_LEN {
            h.push(Sample {
                t: (100 + i) as f64,
                ..Sample::default()
            });
        }
        assert_eq!(h.len(), HISTORY_LEN);
        assert_eq!(h.get(0).t, 100.0);
    }

    #[test]
    fn memory_used_and_free() {
        let m = Memory {
            total: 1000,
            app: 300,
            wired: 200,
            compressed: 100,
            cached: 250,
            ..Memory::default()
        };
        assert_eq!(m.used(), 600);
        assert_eq!(m.free(), 150);

        let over = Memory {
            total: 100,
            app: 80,
            cached: 50,
            ..Memory::default()
        };
        assert_eq!(over.free(), 0);
    }

    #[test]
    fn range_and_pressure_metadata() {
        assert_eq!(Range::ALL, [Range::M1, Range::M5, Range::M15, Range::H1]);
        assert_eq!(Range::M1.seconds(), 60.0);
        assert_eq!(Range::M5.seconds(), 300.0);
        assert_eq!(Range::M15.seconds(), 900.0);
        assert_eq!(Range::H1.seconds(), 3600.0);
        assert_eq!(Range::M1.title(), "1m");
        assert_eq!(Range::M5.title(), "5m");
        assert_eq!(Range::M15.title(), "15m");
        assert_eq!(Range::H1.title(), "1h");
        assert_eq!(Pressure::Normal.title(), "Normal");
        assert_eq!(Pressure::Elevated.title(), "Elevated");
        assert_eq!(Pressure::Critical.title(), "Critical");
    }

    #[test]
    fn vm_stats_layout_matches_mach2_rev1() {
        assert_eq!(size_of::<VmStats>(), 152, "vm_statistics64 rev1");
        assert_eq!(
            size_of::<VmStats>() / size_of::<c_int>(),
            38,
            "HOST_VM_INFO64_COUNT rev1"
        );
        assert_eq!(
            size_of::<VmStats>(),
            size_of::<mach2::vm_statistics::vm_statistics64>()
        );
    }
}
