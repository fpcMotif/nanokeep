use std::ffi::{CStr, CString, c_int, c_void};
use std::io;
use std::mem::{MaybeUninit, size_of};
use std::sync::OnceLock;

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Raw {
    pub pid: i32,
    pub ppid: i32,
    pub uid: u32,
    pub comm: String,
    pub path: String,
    pub usage: Option<Usage>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Usage {
    pub start: u64,
    pub uuid: [u8; 16],
    pub cpu_time_ns: u64,
    pub footprint: u64,
    pub disk_bytes: u64,
    pub energy_nj: u64,
    pub threads: i32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct RusageInfo {
    pub start: u64,
    pub uuid: [u8; 16],
    pub cpu_time_ns: u64,
    pub footprint: u64,
    pub disk_bytes: u64,
    pub energy_nj: u64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct ShortInfo {
    pub pid: u32,
    pub ppid: u32,
    pub uid: u32,
    pub comm: [u8; 16],
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct SystemReading {
    pub cpu: Option<f32>,
    pub mem_used: Option<u64>,
    pub mem_total: Option<u64>,
    pub disk_free: Option<u64>,
    pub disk_total: Option<u64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(i32)]
pub enum Signal {
    Quit = libc::SIGTERM,
    Force = libc::SIGKILL,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum QuitError {
    NotYours,
    Itself,
    Failed,
    Protected,
    Gone,
}

const KINFO_PROC_SIZE: usize = 648;
const KINFO_PID_AT: usize = 40;
const KINFO_COMM_AT: usize = 243;
const KINFO_COMM_LEN: usize = 17;
const KINFO_UID_AT: usize = 420;
const KINFO_PPID_AT: usize = 560;
const RUSAGE_INFO_V6: c_int = 6;
const MAX_PIDS: usize = 16_384;
const SYSTEM_ROOT: &str = "/System/";
const SESSION_APP: &str = "loginwindow.app";

#[repr(C)]
struct RusageV6 {
    uuid: [u8; 16],
    user_time: u64,
    system_time: u64,
    _before_footprint: [u64; 5],
    phys_footprint: u64,
    proc_start_abstime: u64,
    _before_disk: [u64; 7],
    diskio_bytesread: u64,
    diskio_byteswritten: u64,
    _before_energy: [u64; 22],
    energy_nj: u64,
    _rest: [u64; 15],
}

pub fn read() -> io::Result<Vec<Raw>> {
    read_with(true)
}

pub fn read_with(count_threads: bool) -> io::Result<Vec<Raw>> {
    let table = kinfo_table()?;
    let (records, _) = table.as_chunks::<KINFO_PROC_SIZE>();
    let rows = records
        .iter()
        .filter_map(|rec| {
            let pid = i32_at(rec, KINFO_PID_AT);
            (pid > 0).then(|| Raw {
                pid,
                ppid: i32_at(rec, KINFO_PPID_AT),
                uid: i32_at(rec, KINFO_UID_AT) as u32,
                comm: c_string(&rec[KINFO_COMM_AT..KINFO_COMM_AT + KINFO_COMM_LEN]),
                path: path(pid),
                usage: usage(pid, count_threads),
            })
        })
        .collect();
    Ok(rows)
}

pub fn list_pids(buf: &mut Vec<c_int>) -> usize {
    if buf.len() < MAX_PIDS {
        buf.resize(MAX_PIDS, 0);
    }
    let byte_len = (buf.len() * size_of::<c_int>()).min(c_int::MAX as usize) as c_int;
    // SAFETY: `buf` is writable for `byte_len` bytes.
    let got = unsafe { libc::proc_listallpids(buf.as_mut_ptr().cast(), byte_len) };
    if got <= 0 {
        0
    } else {
        (got as usize).min(buf.len())
    }
}

pub fn rusage(pid: i32) -> Option<RusageInfo> {
    let ru = rusage_raw(pid)?;
    Some(RusageInfo {
        start: ru.proc_start_abstime,
        uuid: ru.uuid,
        cpu_time_ns: ticks_to_ns(ru.user_time + ru.system_time),
        footprint: ru.phys_footprint,
        disk_bytes: ru.diskio_bytesread + ru.diskio_byteswritten,
        energy_nj: ru.energy_nj,
    })
}

pub fn short_info(pid: i32) -> Option<ShortInfo> {
    let mut info = MaybeUninit::<libc::proc_bsdshortinfo>::zeroed();
    let size = size_of::<libc::proc_bsdshortinfo>() as c_int;
    // SAFETY: `info` has `size` writable bytes for `PROC_PIDT_SHORTBSDINFO`.
    let got = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDT_SHORTBSDINFO,
            0,
            info.as_mut_ptr().cast::<c_void>(),
            size,
        )
    };
    if got != size {
        return None;
    }
    // SAFETY: `proc_pidinfo` filled all `size` bytes of `info`.
    let info = unsafe { info.assume_init() };
    Some(ShortInfo {
        pid: info.pbsi_pid,
        ppid: info.pbsi_ppid,
        uid: info.pbsi_uid,
        comm: info.pbsi_comm.map(|b| b as u8),
    })
}

pub fn path(pid: i32) -> String {
    let mut buf = [0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
    // SAFETY: `buf` is writable for `buf.len()` bytes.
    let n = unsafe { libc::proc_pidpath(pid, buf.as_mut_ptr().cast(), buf.len() as u32) };
    if n <= 0 {
        return String::new();
    }
    String::from_utf8_lossy(&buf[..n as usize]).into_owned()
}

pub fn threads(pid: i32) -> i32 {
    let mut ti = MaybeUninit::<libc::proc_taskinfo>::zeroed();
    let size = size_of::<libc::proc_taskinfo>() as c_int;
    // SAFETY: `ti` has `size` writable bytes for `PROC_PIDTASKINFO`.
    let got = unsafe {
        libc::proc_pidinfo(
            pid,
            libc::PROC_PIDTASKINFO,
            0,
            ti.as_mut_ptr().cast::<c_void>(),
            size,
        )
    };
    if got != size {
        return 0;
    }
    // SAFETY: `proc_pidinfo` filled all `size` bytes of `ti`.
    unsafe { ti.assume_init() }.pti_threadnum
}

pub fn user_name(uid: u32) -> Option<String> {
    let mut pw = MaybeUninit::<libc::passwd>::zeroed();
    let mut buf = [0 as libc::c_char; 1024];
    let mut found: *mut libc::passwd = std::ptr::null_mut();
    // SAFETY: `pw`, `buf`, and `found` are valid writable out-parameters.
    let rc = unsafe {
        libc::getpwuid_r(
            uid,
            pw.as_mut_ptr(),
            buf.as_mut_ptr(),
            buf.len(),
            &mut found,
        )
    };
    if rc != 0 || found.is_null() {
        return None;
    }
    // SAFETY: `found` points to `pw`, initialized by `getpwuid_r`.
    let name = unsafe { (*found).pw_name };
    (!name.is_null()).then(|| {
        // SAFETY: `pw_name` points to a NUL-terminated string inside `buf`.
        unsafe { CStr::from_ptr(name) }
            .to_string_lossy()
            .into_owned()
    })
}

pub fn own_uid() -> u32 {
    // SAFETY: `getuid` has no preconditions.
    unsafe { libc::getuid() }
}

pub fn own_pid() -> i32 {
    // SAFETY: `getpid` has no preconditions.
    unsafe { libc::getpid() }
}

pub fn ends_session(pid: i32, bundle: &str) -> bool {
    if pid <= 1 {
        return true;
    }
    if !bundle.starts_with(SYSTEM_ROOT) {
        return false;
    }
    bundle.rsplit('/').next().unwrap_or(bundle) == SESSION_APP
}

pub fn same_process(pid: i32, start: u64, uuid: [u8; 16]) -> bool {
    let Some(ru) = rusage_raw(pid) else {
        return false;
    };
    ru.proc_start_abstime == start && ru.uuid == uuid
}

pub fn alive(pid: i32, start: u64) -> bool {
    let Some(ru) = rusage_raw(pid) else {
        return false;
    };
    start == 0 || ru.proc_start_abstime == start
}

pub fn send_kill(pid: i32, sig: i32) -> i32 {
    // SAFETY: caller validates target identity via `Sampler::may_quit` when signalling processes.
    unsafe { libc::kill(pid, sig) }
}

pub fn roots_first(pids: &mut [i32], parents: &mut [i32]) {
    let len = pids.len().min(parents.len());
    let mut roots = 0;
    for i in 0..len {
        if pids[..len].contains(&parents[i]) {
            continue;
        }
        pids.swap(roots, i);
        parents.swap(roots, i);
        roots += 1;
    }
}

pub fn read_system(
    home: &str,
    prev_busy: &mut u64,
    prev_all: &mut u64,
    has_prev: bool,
) -> SystemReading {
    let mut reading = SystemReading::default();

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
    if rc == 0 && !info.is_null() {
        // SAFETY: `info` points to `count` `c_int` values allocated by the kernel.
        let data = unsafe { std::slice::from_raw_parts(info, count as usize) };
        let stride = libc::CPU_STATE_MAX as usize;
        let n = (cpus as usize).min(data.len() / stride);
        let mut busy = 0u64;
        let mut all = 0u64;
        for c in data.chunks_exact(stride).take(n) {
            let user = u64::from(c[libc::CPU_STATE_USER as usize] as u32)
                + u64::from(c[libc::CPU_STATE_NICE as usize] as u32);
            let sys = u64::from(c[libc::CPU_STATE_SYSTEM as usize] as u32);
            let idle = u64::from(c[libc::CPU_STATE_IDLE as usize] as u32);
            busy += user + sys;
            all += user + sys + idle;
        }
        // SAFETY: `info` and `count * size_of::<c_int>()` match the kernel allocation.
        unsafe {
            libc::vm_deallocate(
                mach2::traps::mach_task_self(),
                info as libc::vm_address_t,
                count as usize * size_of::<c_int>(),
            );
        }
        if has_prev && all > *prev_all {
            reading.cpu = Some(
                (busy.saturating_sub(*prev_busy) as f64 / (all - *prev_all) as f64 * 100.0) as f32,
            );
        }
        *prev_busy = busy;
        *prev_all = all;
    }

    if let Some(vm) = crate::metrics::read_vm_stats() {
        let page = crate::metrics::kernel_page_size();
        let app = u64::from(vm.internal_page_count.saturating_sub(vm.purgeable_count)) * page;
        reading.mem_used = Some(
            app + u64::from(vm.wire_count) * page + u64::from(vm.compressor_page_count) * page,
        );
    }
    reading.mem_total = crate::metrics::sysctl_int("hw.memsize").map(|v| v.max(0) as u64);

    if let Ok(chome) = CString::new(home) {
        let mut fs = MaybeUninit::<libc::statfs>::zeroed();
        // SAFETY: `chome` is NUL-terminated and `fs` is writable for a `statfs`.
        if unsafe { libc::statfs(chome.as_ptr(), fs.as_mut_ptr()) } == 0 {
            // SAFETY: `statfs` initialized `fs`.
            let fs = unsafe { fs.assume_init() };
            let bsize = u64::from(fs.f_bsize);
            reading.disk_free = Some(fs.f_bavail * bsize);
            reading.disk_total = Some(fs.f_blocks * bsize);
        }
    }

    reading
}

fn kinfo_table() -> io::Result<Vec<u8>> {
    let mut mib = [libc::CTL_KERN, libc::KERN_PROC, libc::KERN_PROC_ALL];
    loop {
        let mut size = 0usize;
        // SAFETY: querying the required buffer size with a null output pointer.
        let rc = unsafe {
            libc::sysctl(
                mib.as_mut_ptr(),
                3,
                std::ptr::null_mut(),
                &mut size,
                std::ptr::null_mut(),
                0,
            )
        };
        if rc != 0 {
            return Err(io::Error::last_os_error());
        }
        size += size / 8;
        let mut buf = vec![0u8; size];
        // SAFETY: `buf` is writable for `size` bytes.
        let rc = unsafe {
            libc::sysctl(
                mib.as_mut_ptr(),
                3,
                buf.as_mut_ptr().cast(),
                &mut size,
                std::ptr::null_mut(),
                0,
            )
        };
        if rc == 0 {
            buf.truncate(size);
            return Ok(buf);
        }
        let err = io::Error::last_os_error();
        if err.raw_os_error() != Some(libc::ENOMEM) {
            return Err(err);
        }
    }
}

fn rusage_raw(pid: i32) -> Option<RusageV6> {
    let mut ru = MaybeUninit::<RusageV6>::zeroed();
    // SAFETY: `RusageV6` matches `rusage_info_v6` (464 bytes).
    if unsafe { libc::proc_pid_rusage(pid, RUSAGE_INFO_V6, ru.as_mut_ptr().cast()) } != 0 {
        return None;
    }
    // SAFETY: `proc_pid_rusage` populated `ru`.
    Some(unsafe { ru.assume_init() })
}

fn usage(pid: i32, count_threads: bool) -> Option<Usage> {
    let ru = rusage(pid)?;
    Some(Usage {
        start: ru.start,
        uuid: ru.uuid,
        cpu_time_ns: ru.cpu_time_ns,
        footprint: ru.footprint,
        disk_bytes: ru.disk_bytes,
        energy_nj: ru.energy_nj,
        threads: if count_threads { threads(pid) } else { 0 },
    })
}

fn ticks_to_ns(ticks: u64) -> u64 {
    static TIMEBASE: OnceLock<(u64, u64)> = OnceLock::new();
    let &(numer, denom) = TIMEBASE.get_or_init(|| {
        let mut tb = mach2::mach_time::mach_timebase_info { numer: 1, denom: 1 };
        // SAFETY: `tb` is a valid writable `mach_timebase_info`.
        unsafe { mach2::mach_time::mach_timebase_info(&mut tb) };
        (u64::from(tb.numer), u64::from(tb.denom.max(1)))
    });
    (u128::from(ticks) * u128::from(numer) / u128::from(denom)) as u64
}

fn i32_at(rec: &[u8], at: usize) -> i32 {
    i32::from_ne_bytes([rec[at], rec[at + 1], rec[at + 2], rec[at + 3]])
}

pub(crate) fn c_string(bytes: &[u8]) -> String {
    let end = bytes.iter().position(|&b| b == 0).unwrap_or(bytes.len());
    String::from_utf8_lossy(&bytes[..end]).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn struct_sizes_match_sdk() {
        assert_eq!(size_of::<RusageV6>(), 464, "rusage_info_v6");
        assert_eq!(
            std::mem::offset_of!(RusageV6, energy_nj),
            336,
            "ri_energy_nj"
        );
        assert_eq!(size_of::<libc::proc_taskinfo>(), 96, "proc_taskinfo");
        assert_eq!(
            size_of::<libc::proc_bsdshortinfo>(),
            64,
            "proc_bsdshortinfo"
        );
    }

    #[test]
    fn user_name_reads_root() {
        assert_eq!(user_name(0).as_deref(), Some("root"));
    }

    #[test]
    fn ends_session_protects_system_loginwindow_only() {
        assert!(ends_session(0, ""));
        assert!(ends_session(1, ""));
        assert!(ends_session(
            200,
            "/System/Library/CoreServices/loginwindow.app"
        ));
        assert!(!ends_session(
            4243,
            "/Users/someone/Applications/loginwindow.app"
        ));
        assert!(!ends_session(500, "/Applications/Safari.app"));
    }

    #[test]
    fn roots_first_moves_unparented_process_ahead() {
        let mut pids = [5, 3, 9];
        let mut parents = [3, 1, 5];
        roots_first(&mut pids, &mut parents);
        assert_eq!(pids[0], 3);
        assert_eq!(parents[0], 1);
    }

    #[test]
    fn signal_values_match_posix() {
        assert_eq!(Signal::Quit as i32, 15);
        assert_eq!(Signal::Force as i32, 9);
    }
}
