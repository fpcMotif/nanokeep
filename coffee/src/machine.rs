//! Hardware, OS, display, and root-volume metadata for the current Mac.

use std::ffi::{c_char, c_void};
use std::mem::MaybeUninit;
use std::process::Command;

use crate::{iokit, metrics, objc};

#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGGetActiveDisplayList(max: u32, ids: *mut u32, count: *mut u32) -> i32;
    fn CGMainDisplayID() -> u32;
    fn CGDisplayCopyDisplayMode(id: u32) -> *mut c_void;
    fn CGDisplayModeGetPixelWidth(mode: *mut c_void) -> usize;
    fn CGDisplayModeGetPixelHeight(mode: *mut c_void) -> usize;
    fn CGDisplayModeGetWidth(mode: *mut c_void) -> usize;
    fn CGDisplayModeRelease(mode: *mut c_void);
}

struct OwnedMode(*mut c_void);

impl OwnedMode {
    fn copy(display_id: u32) -> Option<Self> {
        // SAFETY: `CGDisplayCopyDisplayMode` returns an owned CGDisplayModeRef or null.
        let raw = unsafe { CGDisplayCopyDisplayMode(display_id) };
        (!raw.is_null()).then_some(Self(raw))
    }

    fn as_ptr(&self) -> *mut c_void {
        self.0
    }
}

impl Drop for OwnedMode {
    fn drop(&mut self) {
        // SAFETY: `self.0` is an owned non-null CGDisplayModeRef.
        unsafe { CGDisplayModeRelease(self.0) };
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Display {
    pub width: usize,
    pub height: usize,
    pub scale: usize,
    pub main: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Machine {
    pub name: String,
    pub model: String,
    pub chip: String,
    pub os: String,
    pub build: String,
    pub kernel: String,
    pub host: String,
    pub serial: String,
    pub volume: String,
    pub format: String,
    pub device: String,
    pub memory: u64,
    pub cores: usize,
    pub performance: usize,
    pub efficiency: usize,
    pub gpu_cores: u32,
    pub arm: bool,
    pub boot: i64,
    pub displays: Vec<Display>,
}

impl Default for Machine {
    fn default() -> Self {
        Self {
            name: String::new(),
            model: String::new(),
            chip: String::new(),
            os: String::new(),
            build: String::new(),
            kernel: String::new(),
            host: String::new(),
            serial: String::new(),
            volume: String::new(),
            format: String::new(),
            device: String::new(),
            memory: 0,
            cores: 0,
            performance: 0,
            efficiency: 0,
            gpu_cores: 0,
            arm: true,
            boot: 0,
            displays: Vec::new(),
        }
    }
}

impl Machine {
    pub fn read(&mut self) {
        self.model = metrics::sysctl_text("hw.model");
        self.chip = metrics::sysctl_text("machdep.cpu.brand_string");
        self.os = metrics::sysctl_text("kern.osproductversion");
        self.build = metrics::sysctl_text("kern.osversion");
        self.kernel = metrics::sysctl_text("kern.osrelease");
        let host = metrics::sysctl_text("kern.hostname");
        self.host = host.strip_suffix(".local").unwrap_or(&host).to_owned();
        self.serial = iokit::serial();
        self.memory = metrics::sysctl_int("hw.memsize").unwrap_or(0).max(0) as u64;
        self.cores = metrics::sysctl_int("hw.ncpu").unwrap_or(0).max(0) as usize;
        self.performance = metrics::sysctl_int("hw.perflevel0.logicalcpu")
            .unwrap_or(0)
            .max(0) as usize;
        self.efficiency = metrics::sysctl_int("hw.perflevel1.logicalcpu")
            .unwrap_or(0)
            .max(0) as usize;
        self.arm = metrics::sysctl_int("hw.optional.arm64").unwrap_or(0) == 1;
        self.gpu_cores = iokit::gpu().cores;

        let mut tv = MaybeUninit::<libc::timeval>::zeroed();
        let mut len = size_of::<libc::timeval>();
        // SAFETY: `tv` is sized for `kern.boottime` and `len` is initialized to its byte size.
        let rc = unsafe {
            libc::sysctlbyname(
                c"kern.boottime".as_ptr(),
                tv.as_mut_ptr().cast(),
                &mut len,
                std::ptr::null_mut(),
                0,
            )
        };
        if rc == 0 && len >= size_of::<libc::timeval>() {
            // SAFETY: `sysctlbyname` succeeded and filled a full `libc::timeval`.
            self.boot = unsafe { tv.assume_init() }.tv_sec;
        }

        self.name = family_of(&self.model).to_owned();
        self.read_displays();
        self.read_volume();
    }

    pub fn read_displays(&mut self) {
        let mut ids = [0u32; 8];
        let mut n = 0u32;
        // SAFETY: `ids` has capacity for 8 display IDs and `n` receives the count written.
        if unsafe { CGGetActiveDisplayList(ids.len() as u32, ids.as_mut_ptr(), &mut n) } != 0 {
            return;
        }
        // SAFETY: `CGMainDisplayID` has no preconditions.
        let main = unsafe { CGMainDisplayID() };
        self.displays.clear();
        let count = (n as usize).min(ids.len());
        for &id in &ids[..count] {
            let Some(mode) = OwnedMode::copy(id) else {
                continue;
            };
            // SAFETY: `mode` is a live CGDisplayModeRef.
            let (pw, ph, w) = unsafe {
                (
                    CGDisplayModeGetPixelWidth(mode.as_ptr()),
                    CGDisplayModeGetPixelHeight(mode.as_ptr()),
                    CGDisplayModeGetWidth(mode.as_ptr()).max(1),
                )
            };
            self.displays.push(Display {
                width: pw,
                height: ph,
                scale: (pw / w).max(1),
                main: id == main,
            });
        }
    }

    pub fn read_volume(&mut self) {
        let mut fs = MaybeUninit::<libc::statfs>::zeroed();
        // SAFETY: `c"/"` is a valid NUL-terminated path and `fs` is writable for `libc::statfs`.
        if unsafe { libc::statfs(c"/".as_ptr(), fs.as_mut_ptr()) } == 0 {
            // SAFETY: `statfs` succeeded and initialized `fs`.
            let fs = unsafe { fs.assume_init() };
            self.format = c_array_str(&fs.f_fstypename).to_ascii_uppercase();
            let from = c_array_str(&fs.f_mntfromname);
            self.device = from.strip_prefix("/dev/").unwrap_or(&from).to_owned();
        }
        let name = objc::display_name_at_path("/");
        self.volume = if name.is_empty() {
            "Macintosh HD".to_owned()
        } else {
            name
        };
    }
}

fn c_array_str(arr: &[c_char]) -> String {
    // SAFETY: `c_char` and `u8` have identical size and alignment and no invalid bit patterns.
    let bytes = unsafe { std::slice::from_raw_parts(arr.as_ptr().cast::<u8>(), arr.len()) };
    let end = bytes.iter().position(|&b| b == 0).unwrap_or(bytes.len());
    String::from_utf8_lossy(&bytes[..end]).into_owned()
}

pub fn look_up_name() -> Option<String> {
    let out = Command::new("/usr/sbin/system_profiler")
        .args(["SPHardwareDataType", "-json"])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let text = std::str::from_utf8(&out.stdout).ok()?;
    json_field(text, "machine_name").map(str::to_owned)
}

pub fn json_field<'a>(json: &'a str, key: &str) -> Option<&'a str> {
    let bytes = json.as_bytes();
    let mut at = 0;
    while let Some(rel) = json[at..].find(key) {
        let i = at + rel;
        let end_key = i + key.len();
        at = end_key;
        if i == 0 || bytes[i - 1] != b'"' || end_key >= bytes.len() || bytes[end_key] != b'"' {
            continue;
        }
        let mut j = end_key + 1;
        while j < bytes.len() && matches!(bytes[j], b' ' | b':' | b'\t') {
            j += 1;
        }
        if j >= bytes.len() || bytes[j] != b'"' {
            return None;
        }
        let start = j + 1;
        let rel_end = json[start..].find('"')?;
        return Some(&json[start..start + rel_end]);
    }
    None
}

pub fn family_of(model: &str) -> &'static str {
    const FAMILIES: [(&str, &str); 6] = [
        ("MacBookPro", "MacBook Pro"),
        ("MacBookAir", "MacBook Air"),
        ("MacBook", "MacBook"),
        ("Macmini", "Mac mini"),
        ("MacPro", "Mac Pro"),
        ("iMac", "iMac"),
    ];
    FAMILIES
        .iter()
        .find_map(|&(prefix, name)| model.starts_with(prefix).then_some(name))
        .unwrap_or("Mac")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_field_extracts_quoted_values() {
        let json = r#"{ "SPHardwareDataType" : [ { "_name" : "hardware_overview", "machine_model" : "Mac16,11", "machine_name" : "Mac mini", "number_processors" : 12 } ] }"#;
        assert_eq!(json_field(json, "machine_name"), Some("Mac mini"));
        assert_eq!(json_field(json, "machine_model"), Some("Mac16,11"));
        assert_eq!(json_field(json, "serial_number"), None);
        assert_eq!(json_field(json, "number_processors"), None);
        assert_eq!(json_field(r#"{"name":"Mac"}"#, "name"), Some("Mac"));
        assert_eq!(
            json_field(r#"{"my_name":"skip","name":"hit"}"#, "name"),
            Some("hit")
        );
        assert_eq!(json_field(r#"{"name":"unterminated}"#, "name"), None);
    }

    #[test]
    fn family_of_maps_known_prefixes() {
        assert_eq!(family_of("MacBookPro18,3"), "MacBook Pro");
        assert_eq!(family_of("MacBookAir10,1"), "MacBook Air");
        assert_eq!(family_of("MacBook10,1"), "MacBook");
        assert_eq!(family_of("Macmini9,1"), "Mac mini");
        assert_eq!(family_of("MacPro7,1"), "Mac Pro");
        assert_eq!(family_of("iMac21,1"), "iMac");
        assert_eq!(family_of("Mac16,11"), "Mac");
        assert_eq!(family_of(""), "Mac");
    }
}
