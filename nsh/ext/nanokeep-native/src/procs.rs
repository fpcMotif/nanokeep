use std::ffi::{CStr, c_int, c_void};
use std::io;
use std::mem::MaybeUninit;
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

const KINFO_PROC_SIZE: usize = 648;
const KINFO_PID_AT: usize = 40;
const KINFO_COMM_AT: usize = 243;
const KINFO_COMM_LEN: usize = 17;
const KINFO_UID_AT: usize = 420;
const KINFO_PPID_AT: usize = 560;
const RUSAGE_INFO_V6: c_int = 6;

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
                usage: usage(pid),
            })
        })
        .collect();
    Ok(rows)
}

pub fn user_name(uid: u32) -> Option<String> {
    let mut pw = MaybeUninit::<libc::passwd>::zeroed();
    let mut buf = [0 as libc::c_char; 1024];
    let mut found: *mut libc::passwd = std::ptr::null_mut();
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
    let name = unsafe { (*found).pw_name };
    (!name.is_null()).then(|| {
        unsafe { CStr::from_ptr(name) }
            .to_string_lossy()
            .into_owned()
    })
}

pub fn own_uid() -> u32 {
    unsafe { libc::getuid() }
}

fn kinfo_table() -> io::Result<Vec<u8>> {
    let mut mib = [libc::CTL_KERN, libc::KERN_PROC, libc::KERN_PROC_ALL];
    loop {
        let mut size = 0usize;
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

fn path(pid: i32) -> String {
    let mut buf = [0u8; libc::PROC_PIDPATHINFO_MAXSIZE as usize];
    let n = unsafe { libc::proc_pidpath(pid, buf.as_mut_ptr().cast(), buf.len() as u32) };
    if n <= 0 {
        return String::new();
    }
    String::from_utf8_lossy(&buf[..n as usize]).into_owned()
}

fn usage(pid: i32) -> Option<Usage> {
    let mut ru = MaybeUninit::<RusageV6>::zeroed();
    if unsafe { libc::proc_pid_rusage(pid, RUSAGE_INFO_V6, ru.as_mut_ptr().cast()) } != 0 {
        return None;
    }
    let ru = unsafe { ru.assume_init() };
    Some(Usage {
        start: ru.proc_start_abstime,
        uuid: ru.uuid,
        cpu_time_ns: ticks_to_ns(ru.user_time + ru.system_time),
        footprint: ru.phys_footprint,
        disk_bytes: ru.diskio_bytesread + ru.diskio_byteswritten,
        energy_nj: ru.energy_nj,
        threads: threads(pid),
    })
}

fn threads(pid: i32) -> i32 {
    let mut ti = MaybeUninit::<libc::proc_taskinfo>::zeroed();
    let size = size_of::<libc::proc_taskinfo>() as c_int;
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
    unsafe { ti.assume_init() }.pti_threadnum
}

fn ticks_to_ns(ticks: u64) -> u64 {
    static TIMEBASE: OnceLock<(u64, u64)> = OnceLock::new();
    let &(numer, denom) = TIMEBASE.get_or_init(|| {
        let mut tb = mach2::mach_time::mach_timebase_info { numer: 1, denom: 1 };
        unsafe { mach2::mach_time::mach_timebase_info(&mut tb) };
        (u64::from(tb.numer), u64::from(tb.denom.max(1)))
    });
    (u128::from(ticks) * u128::from(numer) / u128::from(denom)) as u64
}

fn i32_at(rec: &[u8], at: usize) -> i32 {
    i32::from_ne_bytes([rec[at], rec[at + 1], rec[at + 2], rec[at + 3]])
}

fn c_string(bytes: &[u8]) -> String {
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
    }

    #[test]
    fn user_name_reads_root() {
        assert_eq!(user_name(0).as_deref(), Some("root"));
    }
}
