//! IOKit, CoreFoundation, power source, thermal, and sleep-assertion probes for macOS.

use std::ffi::{CStr, c_char, c_void};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex, PoisonError};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use crate::objc;

type CfRef = *const c_void;
type CfIndex = isize;

const UTF8: u32 = 0x0800_0100;
const NUMBER_I32: CfIndex = 3;
const NUMBER_I64: CfIndex = 4;
const HID_TEMPERATURE: i64 = 15;
const MAX_SENSORS: usize = 64;
const MAX_ASSERTIONS: usize = 32;
const EVERY_SECONDS: u64 = 10;
const CENTI: f32 = 100.0;
const FIELD_BITS: u32 = 16;

#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(ref_: CfRef);
    fn CFRetain(ref_: CfRef) -> CfRef;
    fn CFGetTypeID(ref_: CfRef) -> usize;
    fn CFNumberGetTypeID() -> usize;
    fn CFStringGetTypeID() -> usize;
    fn CFDataGetTypeID() -> usize;
    fn CFDictionaryGetTypeID() -> usize;
    fn CFArrayGetTypeID() -> usize;
    fn CFBooleanGetTypeID() -> usize;
    fn CFBooleanGetValue(b: CfRef) -> u8;
    fn CFNumberGetValue(n: CfRef, kind: CfIndex, out: *mut c_void) -> u8;
    fn CFNumberCreate(alloc: CfRef, kind: CfIndex, value: *const c_void) -> CfRef;
    fn CFStringCreateWithBytes(
        alloc: CfRef,
        bytes: *const u8,
        len: CfIndex,
        encoding: u32,
        external: u8,
    ) -> CfRef;
    fn CFStringGetLength(s: CfRef) -> CfIndex;
    fn CFStringGetMaximumSizeForEncoding(len: CfIndex, encoding: u32) -> CfIndex;
    fn CFStringGetCString(s: CfRef, buf: *mut c_char, len: CfIndex, encoding: u32) -> u8;
    fn CFDataGetBytePtr(d: CfRef) -> *const u8;
    fn CFDataGetLength(d: CfRef) -> CfIndex;
    fn CFDictionaryGetValue(d: CfRef, key: CfRef) -> CfRef;
    fn CFDictionaryGetCount(d: CfRef) -> CfIndex;
    fn CFDictionaryGetKeysAndValues(d: CfRef, keys: *mut CfRef, values: *mut CfRef);
    fn CFDictionaryCreate(
        alloc: CfRef,
        keys: *const CfRef,
        values: *const CfRef,
        n: CfIndex,
        key_cb: *const c_void,
        value_cb: *const c_void,
    ) -> CfRef;
    fn CFArrayGetCount(a: CfRef) -> CfIndex;
    fn CFArrayGetValueAtIndex(a: CfRef, i: CfIndex) -> CfRef;
    static kCFTypeDictionaryKeyCallBacks: c_void;
    static kCFTypeDictionaryValueCallBacks: c_void;
}

#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    fn IOServiceMatching(name: *const c_char) -> CfRef;
    fn IOServiceGetMatchingServices(port: u32, matching: CfRef, it: *mut u32) -> i32;
    fn IOServiceGetMatchingService(port: u32, matching: CfRef) -> u32;
    fn IOIteratorNext(it: u32) -> u32;
    fn IOObjectRelease(obj: u32) -> i32;
    fn IORegistryEntryCreateCFProperty(entry: u32, key: CfRef, alloc: CfRef, options: u32)
    -> CfRef;

    fn IOPSCopyPowerSourcesInfo() -> CfRef;
    fn IOPSGetProvidingPowerSourceType(blob: CfRef) -> CfRef;
    fn IOPSCopyPowerSourcesList(blob: CfRef) -> CfRef;
    fn IOPSGetPowerSourceDescription(blob: CfRef, ps: CfRef) -> CfRef;
    fn IOPMCopyAssertionsByProcess(out: *mut CfRef) -> i32;

    fn IOHIDEventSystemClientCreate(alloc: CfRef) -> CfRef;
    fn IOHIDEventSystemClientSetMatching(client: CfRef, matching: CfRef) -> i32;
    fn IOHIDEventSystemClientCopyServices(client: CfRef) -> CfRef;
    fn IOHIDServiceClientCopyProperty(service: CfRef, key: CfRef) -> CfRef;
    fn IOHIDServiceClientCopyEvent(
        service: CfRef,
        kind: i64,
        options: i32,
        timestamp: i64,
    ) -> CfRef;
    fn IOHIDEventGetFloatValue(event: CfRef, field: i32) -> f64;
}

struct OwnedCf(CfRef);

impl OwnedCf {
    fn new(raw: CfRef) -> Option<Self> {
        (!raw.is_null()).then_some(Self(raw))
    }

    fn retain(raw: CfRef) -> Option<Self> {
        if raw.is_null() {
            return None;
        }
        // SAFETY: `raw` is a non-null CoreFoundation object reference.
        Self::new(unsafe { CFRetain(raw) })
    }

    fn as_ptr(&self) -> CfRef {
        self.0
    }
}

impl Drop for OwnedCf {
    fn drop(&mut self) {
        // SAFETY: `self.0` is an owned non-null CoreFoundation object reference.
        unsafe { CFRelease(self.0) };
    }
}

struct OwnedIo(u32);

impl OwnedIo {
    fn new(raw: u32) -> Option<Self> {
        (raw != 0).then_some(Self(raw))
    }

    fn get(&self) -> u32 {
        self.0
    }
}

impl Drop for OwnedIo {
    fn drop(&mut self) {
        // SAFETY: `self.0` is a non-zero owned IOKit object handle.
        unsafe { IOObjectRelease(self.0) };
    }
}

fn cf_str(s: &str) -> Option<OwnedCf> {
    let bytes = if s.is_empty() {
        std::ptr::null()
    } else {
        s.as_ptr()
    };
    // SAFETY: `bytes` is valid for `s.len()` bytes (or null when empty) and UTF-8 encoded.
    OwnedCf::new(unsafe {
        CFStringCreateWithBytes(std::ptr::null(), bytes, s.len() as CfIndex, UTF8, 0)
    })
}

fn is_a(ref_: CfRef, type_id: usize) -> bool {
    // SAFETY: Callers pass non-null CoreFoundation references.
    !ref_.is_null() && unsafe { CFGetTypeID(ref_) } == type_id
}

fn cf_get(dict: CfRef, key: &str) -> CfRef {
    // SAFETY: `CFDictionaryGetTypeID` is always safe to call.
    if !is_a(dict, unsafe { CFDictionaryGetTypeID() }) {
        return std::ptr::null();
    }
    let Some(k) = cf_str(key) else {
        return std::ptr::null();
    };
    // SAFETY: `dict` is verified to be a CFDictionary and `k` is a valid CFString.
    unsafe { CFDictionaryGetValue(dict, k.as_ptr()) }
}

fn cf_int(ref_: CfRef) -> Option<i64> {
    if ref_.is_null() {
        return None;
    }
    // SAFETY: `ref_` is non-null; type ID checks guard the subsequent CF calls.
    if is_a(ref_, unsafe { CFBooleanGetTypeID() }) {
        return Some(i64::from(unsafe { CFBooleanGetValue(ref_) } != 0));
    }
    // SAFETY: `CFNumberGetTypeID` is always safe to call.
    if !is_a(ref_, unsafe { CFNumberGetTypeID() }) {
        return None;
    }
    let mut v = 0i64;
    // SAFETY: `ref_` is verified to be a CFNumber and `v` is writable for `NUMBER_I64` (i64).
    let _ = unsafe { CFNumberGetValue(ref_, NUMBER_I64, (&raw mut v).cast()) };
    Some(v)
}

fn cf_text(ref_: CfRef) -> String {
    if ref_.is_null() {
        return String::new();
    }
    // SAFETY: `CFStringGetTypeID` is always safe to call.
    if is_a(ref_, unsafe { CFStringGetTypeID() }) {
        // SAFETY: `ref_` is verified to be a CFString.
        let len = unsafe { CFStringGetLength(ref_) };
        if len <= 0 {
            return String::new();
        }
        // SAFETY: `UTF8` is a valid CFStringEncoding.
        let max = unsafe { CFStringGetMaximumSizeForEncoding(len, UTF8) };
        if max < 0 {
            return String::new();
        }
        let cap = (max as usize).saturating_add(1);
        if cap <= 256 {
            let mut buf = [0u8; 256];
            // SAFETY: `buf` is writable for `buf.len()` bytes.
            if unsafe {
                CFStringGetCString(ref_, buf.as_mut_ptr().cast(), buf.len() as CfIndex, UTF8)
            } == 0
            {
                return String::new();
            }
            return c_bytes_to_string(&buf);
        }
        let mut buf = vec![0u8; cap];
        // SAFETY: `buf` is writable for `buf.len()` bytes.
        if unsafe { CFStringGetCString(ref_, buf.as_mut_ptr().cast(), buf.len() as CfIndex, UTF8) }
            == 0
        {
            return String::new();
        }
        return c_bytes_to_string(&buf);
    }
    // SAFETY: `CFDataGetTypeID` is always safe to call.
    if is_a(ref_, unsafe { CFDataGetTypeID() }) {
        // SAFETY: `ref_` is verified to be a CFData object.
        let len = unsafe { CFDataGetLength(ref_) };
        if len <= 0 {
            return String::new();
        }
        // SAFETY: `ref_` is a non-empty CFData object.
        let ptr = unsafe { CFDataGetBytePtr(ref_) };
        if ptr.is_null() {
            return String::new();
        }
        // SAFETY: `ptr` is valid for `len` bytes while `ref_` stays alive.
        let bytes = unsafe { std::slice::from_raw_parts(ptr, len as usize) };
        return c_bytes_to_string(bytes);
    }
    String::new()
}

fn c_bytes_to_string(bytes: &[u8]) -> String {
    let end = bytes.iter().position(|&b| b == 0).unwrap_or(bytes.len());
    String::from_utf8_lossy(&bytes[..end]).into_owned()
}

fn property(entry: u32, key: &str) -> Option<OwnedCf> {
    let k = cf_str(key)?;
    // SAFETY: `entry` is a live IOKit registry entry and `k` is a valid CFString.
    OwnedCf::new(unsafe { IORegistryEntryCreateCFProperty(entry, k.as_ptr(), std::ptr::null(), 0) })
}

fn each_service(class: &CStr, mut f: impl FnMut(u32)) {
    // SAFETY: `class` is a valid NUL-terminated C string.
    let matching = unsafe { IOServiceMatching(class.as_ptr()) };
    if matching.is_null() {
        return;
    }
    let mut it = 0u32;
    // SAFETY: `IOServiceGetMatchingServices` takes ownership of `matching` even on error.
    if unsafe { IOServiceGetMatchingServices(0, matching, &mut it) } != 0 {
        return;
    }
    let Some(iter) = OwnedIo::new(it) else {
        return;
    };
    loop {
        // SAFETY: `iter` is a live IOKit iterator handle.
        let next = unsafe { IOIteratorNext(iter.get()) };
        let Some(entry) = OwnedIo::new(next) else {
            break;
        };
        f(entry.get());
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Gpu {
    pub device: f32,
    pub renderer: f32,
    pub tiler: f32,
    pub in_use: u64,
    pub allocated: u64,
    pub cores: u32,
    pub found: bool,
}

pub fn gpu() -> Gpu {
    let mut g = Gpu::default();
    each_service(c"IOAccelerator", |entry| {
        if let Some(n) = property(entry, "gpu-core-count") {
            g.cores = cf_int(n.as_ptr()).unwrap_or(0).max(0) as u32;
        }
        let Some(stats) = property(entry, "PerformanceStatistics") else {
            return;
        };
        g.found = true;
        let dict = stats.as_ptr();
        g.device = cf_int(cf_get(dict, "Device Utilization %")).unwrap_or(0) as f32;
        g.renderer = cf_int(cf_get(dict, "Renderer Utilization %")).unwrap_or(0) as f32;
        g.tiler = cf_int(cf_get(dict, "Tiler Utilization %")).unwrap_or(0) as f32;
        g.in_use = cf_int(cf_get(dict, "In use system memory"))
            .unwrap_or(0)
            .max(0) as u64;
        g.allocated = cf_int(cf_get(dict, "Alloc system memory"))
            .unwrap_or(0)
            .max(0) as u64;
    });
    g
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct DiskBytes {
    pub read: u64,
    pub written: u64,
}

pub fn disk_bytes() -> DiskBytes {
    let mut d = DiskBytes::default();
    each_service(c"IOBlockStorageDriver", |entry| {
        let Some(stats) = property(entry, "Statistics") else {
            return;
        };
        let dict = stats.as_ptr();
        d.read = d
            .read
            .saturating_add(cf_int(cf_get(dict, "Bytes (Read)")).unwrap_or(0).max(0) as u64);
        d.written = d
            .written
            .saturating_add(cf_int(cf_get(dict, "Bytes (Write)")).unwrap_or(0).max(0) as u64);
    });
    d
}

pub fn serial() -> String {
    // SAFETY: `c"IOPlatformExpertDevice"` is a valid NUL-terminated C string.
    let matching = unsafe { IOServiceMatching(c"IOPlatformExpertDevice".as_ptr()) };
    if matching.is_null() {
        return String::new();
    }
    // SAFETY: `IOServiceGetMatchingService` takes ownership of `matching` even when returning 0.
    let Some(entry) = OwnedIo::new(unsafe { IOServiceGetMatchingService(0, matching) }) else {
        return String::new();
    };
    let Some(v) = property(entry.get(), "IOPlatformSerialNumber") else {
        return String::new();
    };
    cf_text(v.as_ptr())
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Temps {
    pub cpu: f32,
    pub cpu_max: f32,
    pub storage: f32,
    pub found: bool,
}

struct Sensor {
    service: OwnedCf,
    cpu: bool,
}

#[derive(Default)]
struct HidReader {
    client: Option<OwnedCf>,
    tried: bool,
    sensors: Vec<Sensor>,
}

impl HidReader {
    fn find(&mut self, client: CfRef) {
        // SAFETY: `client` is a valid IOHIDEventSystemClient reference.
        let Some(services) = OwnedCf::new(unsafe { IOHIDEventSystemClientCopyServices(client) })
        else {
            return;
        };
        let Some(key) = cf_str("Product") else {
            return;
        };
        // SAFETY: `services` is a CFArray returned by IOHIDEventSystemClientCopyServices.
        let n = unsafe { CFArrayGetCount(services.as_ptr()) };
        for i in 0..n {
            if self.sensors.len() >= MAX_SENSORS {
                break;
            }
            // SAFETY: `i` is in `0..n`.
            let svc = unsafe { CFArrayGetValueAtIndex(services.as_ptr(), i) };
            if svc.is_null() {
                continue;
            }
            // SAFETY: `svc` is a valid IOHIDServiceClient and `key` is a CFString.
            let Some(name_ref) =
                OwnedCf::new(unsafe { IOHIDServiceClientCopyProperty(svc, key.as_ptr()) })
            else {
                continue;
            };
            let name = cf_text(name_ref.as_ptr());
            let cpu = name.starts_with("PMU tdie")
                || name.starts_with("pACC")
                || name.starts_with("eACC");
            if !cpu && !name.contains("NAND") {
                continue;
            }
            if let Some(service) = OwnedCf::retain(svc) {
                self.sensors.push(Sensor { service, cpu });
            }
        }
    }

    fn open(&mut self) -> Option<CfRef> {
        if self.tried {
            return self.client.as_ref().map(OwnedCf::as_ptr);
        }
        self.tried = true;
        // SAFETY: Default allocator is null.
        let client = OwnedCf::new(unsafe { IOHIDEventSystemClientCreate(std::ptr::null()) })?;
        let page: i32 = 0xff00;
        let usage: i32 = 5;
        let kp = cf_str("PrimaryUsagePage")?;
        let ku = cf_str("PrimaryUsage")?;
        // SAFETY: `page` and `usage` are valid `i32` values matching `NUMBER_I32`.
        let vp = OwnedCf::new(unsafe {
            CFNumberCreate(std::ptr::null(), NUMBER_I32, (&raw const page).cast())
        })?;
        // SAFETY: `usage` is a valid `i32` value matching `NUMBER_I32`.
        let vu = OwnedCf::new(unsafe {
            CFNumberCreate(std::ptr::null(), NUMBER_I32, (&raw const usage).cast())
        })?;
        let keys = [kp.as_ptr(), ku.as_ptr()];
        let values = [vp.as_ptr(), vu.as_ptr()];
        // SAFETY: `keys` and `values` hold 2 live CF objects and standard CFType callbacks are used.
        let matching = OwnedCf::new(unsafe {
            CFDictionaryCreate(
                std::ptr::null(),
                keys.as_ptr(),
                values.as_ptr(),
                2,
                &raw const kCFTypeDictionaryKeyCallBacks,
                &raw const kCFTypeDictionaryValueCallBacks,
            )
        })?;
        let ptr = client.as_ptr();
        // SAFETY: `ptr` is a live IOHIDEventSystemClient and `matching` is a live CFDictionary;
        // `IOHIDEventSystemClientSetMatching` does not take ownership of `matching`.
        unsafe { IOHIDEventSystemClientSetMatching(ptr, matching.as_ptr()) };
        self.find(ptr);
        self.client = Some(client);
        self.client.as_ref().map(OwnedCf::as_ptr)
    }

    fn measure(&mut self) -> Temps {
        let mut out = Temps::default();
        if self.open().is_none() {
            return out;
        }
        let mut cpu_sum = 0.0f64;
        let mut cpu_n = 0usize;
        let mut nand_sum = 0.0f64;
        let mut nand_n = 0usize;
        let field = (HID_TEMPERATURE << 16) as i32;
        for s in &self.sensors {
            // SAFETY: `s.service` is a retained IOHIDServiceClient.
            let Some(ev) = OwnedCf::new(unsafe {
                IOHIDServiceClientCopyEvent(s.service.as_ptr(), HID_TEMPERATURE, 0, 0)
            }) else {
                continue;
            };
            // SAFETY: `ev` is a live IOHIDEvent reference.
            let v = unsafe { IOHIDEventGetFloatValue(ev.as_ptr(), field) };
            if !(v > 0.0 && v <= 150.0) {
                continue;
            }
            if s.cpu {
                cpu_sum += v;
                cpu_n += 1;
                out.cpu_max = out.cpu_max.max(v as f32);
            } else {
                nand_sum += v;
                nand_n += 1;
            }
        }
        if cpu_n > 0 {
            out.cpu = (cpu_sum / cpu_n as f64) as f32;
        }
        if nand_n > 0 {
            out.storage = (nand_sum / nand_n as f64) as f32;
        }
        out.found = cpu_n > 0 || nand_n > 0;
        out
    }
}

/// Samples Apple Silicon CPU and NAND temperature sensors on a background thread.
pub struct Thermometer {
    started: bool,
    thread: Option<JoinHandle<()>>,
    latest: Arc<AtomicU64>,
    stop: Arc<(Mutex<bool>, Condvar)>,
}

impl Default for Thermometer {
    fn default() -> Self {
        Self::new()
    }
}

impl Thermometer {
    pub fn new() -> Self {
        Self {
            started: false,
            thread: None,
            latest: Arc::new(AtomicU64::new(0)),
            stop: Arc::new((Mutex::new(false), Condvar::new())),
        }
    }

    pub fn read(&mut self) -> Temps {
        if !self.started {
            self.started = true;
            let latest = Arc::clone(&self.latest);
            let stop = Arc::clone(&self.stop);
            self.thread = thread::Builder::new()
                .name("nanokeep-temps".to_owned())
                .spawn(move || Self::watch(latest, stop))
                .ok();
        }
        Self::unpack(self.latest.load(Ordering::Acquire))
    }

    fn watch(latest: Arc<AtomicU64>, stop: Arc<(Mutex<bool>, Condvar)>) {
        let (lock, cvar) = &*stop;
        let mut reader = HidReader::default();
        let mut guard = lock.lock().unwrap_or_else(PoisonError::into_inner);
        while !*guard {
            drop(guard);
            latest.store(Self::pack(reader.measure()), Ordering::Release);
            let deadline = Instant::now() + Duration::from_secs(EVERY_SECONDS);
            guard = lock.lock().unwrap_or_else(PoisonError::into_inner);
            while !*guard {
                let Some(wait) = deadline.checked_duration_since(Instant::now()) else {
                    break;
                };
                if wait.is_zero() {
                    break;
                }
                let (g, res) = cvar
                    .wait_timeout(guard, wait)
                    .unwrap_or_else(PoisonError::into_inner);
                guard = g;
                if res.timed_out() {
                    break;
                }
            }
        }
    }

    fn pack(temps: Temps) -> u64 {
        let encode = |v: f32| -> u64 {
            if !v.is_finite() {
                0
            } else {
                (v * CENTI).round().clamp(0.0, f32::from(u16::MAX)) as u64
            }
        };
        let c = encode(temps.cpu);
        let m = encode(temps.cpu_max);
        let s = encode(temps.storage);
        c | (m << FIELD_BITS)
            | (s << (2 * FIELD_BITS))
            | (u64::from(temps.found) << (3 * FIELD_BITS))
    }

    fn unpack(v: u64) -> Temps {
        let part = |shift: u32| -> f32 { f32::from((v >> shift) as u16) / CENTI };
        Temps {
            cpu: part(0),
            cpu_max: part(FIELD_BITS),
            storage: part(2 * FIELD_BITS),
            found: ((v >> (3 * FIELD_BITS)) & 1) != 0,
        }
    }
}

impl Drop for Thermometer {
    fn drop(&mut self) {
        if let Some(th) = self.thread.take() {
            let (lock, cvar) = &*self.stop;
            let mut stopped = lock.lock().unwrap_or_else(PoisonError::into_inner);
            *stopped = true;
            cvar.notify_all();
            drop(stopped);
            let _ = th.join();
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Power {
    pub adapter: bool,
    pub battery: Option<u8>,
    pub charging: bool,
    pub minutes_left: Option<u32>,
}

impl Default for Power {
    fn default() -> Self {
        Self {
            adapter: true,
            battery: None,
            charging: false,
            minutes_left: None,
        }
    }
}

pub fn power() -> Power {
    let mut p = Power::default();
    // SAFETY: `IOPSCopyPowerSourcesInfo` returns an owned CFDictionary/CFType or null.
    let Some(blob) = OwnedCf::new(unsafe { IOPSCopyPowerSourcesInfo() }) else {
        return p;
    };
    // SAFETY: `blob` is live; returned reference is unowned and valid for `blob`'s lifetime.
    let kind = unsafe { IOPSGetProvidingPowerSourceType(blob.as_ptr()) };
    if !kind.is_null() {
        p.adapter = cf_text(kind) != "Battery Power";
    }
    // SAFETY: `blob` is live; returns an owned CFArray or null.
    let Some(list) = OwnedCf::new(unsafe { IOPSCopyPowerSourcesList(blob.as_ptr()) }) else {
        return p;
    };
    // SAFETY: `list` is a CFArray.
    if unsafe { CFArrayGetCount(list.as_ptr()) } == 0 {
        return p;
    }
    // SAFETY: `list` has at least one element.
    let ps = unsafe { CFArrayGetValueAtIndex(list.as_ptr(), 0) };
    if ps.is_null() {
        return p;
    }
    // SAFETY: `blob` and `ps` are live; returned CFDictionary is unowned.
    let desc = unsafe { IOPSGetPowerSourceDescription(blob.as_ptr(), ps) };
    if desc.is_null() {
        return p;
    }
    let Some(cap) = cf_int(cf_get(desc, "Current Capacity")) else {
        return p;
    };
    let max = cf_int(cf_get(desc, "Max Capacity")).unwrap_or(100);
    p.battery = Some((cap.saturating_mul(100) / max.max(1)).clamp(0, 100) as u8);
    p.charging = cf_int(cf_get(desc, "Is Charging")).unwrap_or(0) != 0;
    if let Some(m) = cf_int(cf_get(desc, "Time to Empty"))
        && m > 0
    {
        p.minutes_left = Some(m.min(i64::from(u32::MAX)) as u32);
    }
    p
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum Thermal {
    Nominal = 0,
    Fair = 1,
    Serious = 2,
    Critical = 3,
}

impl Thermal {
    pub fn title(self) -> &'static str {
        match self {
            Self::Nominal => "Nominal",
            Self::Fair => "Fair",
            Self::Serious => "Serious",
            Self::Critical => "Critical",
        }
    }
}

pub fn thermal() -> Thermal {
    objc::autorelease_pool(|| {
        // SAFETY: `+[NSProcessInfo processInfo]` matches `(Id, Sel) -> Id` and
        // `-[NSProcessInfo thermalState]` matches `(Id, Sel) -> isize`.
        let v = unsafe {
            let info = objc::msg_id(objc::class("NSProcessInfo"), objc::sel("processInfo"));
            objc::msg_isize(info, objc::sel("thermalState"))
        };
        match v {
            ..=0 => Thermal::Nominal,
            1 => Thermal::Fair,
            2 => Thermal::Serious,
            3.. => Thermal::Critical,
        }
    })
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Assertion {
    pub pid: i32,
    pub name: String,
    pub display: bool,
}

impl Assertion {
    pub fn label(&self) -> &str {
        &self.name
    }
}

pub fn assertions() -> Vec<Assertion> {
    let mut raw: CfRef = std::ptr::null();
    // SAFETY: `raw` receives an owned CFDictionary when `IOPMCopyAssertionsByProcess` returns 0.
    if unsafe { IOPMCopyAssertionsByProcess(&mut raw) } != 0 {
        return Vec::new();
    }
    let Some(dict) = OwnedCf::new(raw) else {
        return Vec::new();
    };
    // SAFETY: `dict` is a CFDictionary.
    let n = unsafe { CFDictionaryGetCount(dict.as_ptr()) };
    if n <= 0 {
        return Vec::new();
    }
    let n = n as usize;
    let mut keys: Vec<CfRef> = vec![std::ptr::null(); n];
    let mut values: Vec<CfRef> = vec![std::ptr::null(); n];
    // SAFETY: `keys` and `values` are sized to exact dictionary entry count `n`.
    unsafe { CFDictionaryGetKeysAndValues(dict.as_ptr(), keys.as_mut_ptr(), values.as_mut_ptr()) };
    let mut out = Vec::new();
    for (k, v) in keys.into_iter().zip(values) {
        if out.len() >= MAX_ASSERTIONS {
            break;
        }
        let Some(pid) = cf_int(k) else {
            continue;
        };
        // SAFETY: `CFArrayGetTypeID` is always safe to call.
        if !is_a(v, unsafe { CFArrayGetTypeID() }) {
            continue;
        }
        let mut a = Assertion {
            pid: pid as i32,
            name: String::new(),
            display: false,
        };
        let mut any = false;
        // SAFETY: `v` is verified to be a CFArray.
        let count = unsafe { CFArrayGetCount(v) };
        for i in 0..count {
            // SAFETY: `i` is in `0..count`.
            let item = unsafe { CFArrayGetValueAtIndex(v, i) };
            if item.is_null() {
                continue;
            }
            let kind = cf_text(cf_get(item, "AssertType"));
            if !keeps_awake(&kind) {
                continue;
            }
            let display = display_kind(&kind);
            if any && a.display && !display {
                continue;
            }
            any = true;
            a.display = display;
            a.name = cf_text(cf_get(item, "AssertName"));
        }
        if any {
            out.push(a);
        }
    }
    out
}

pub fn keeps_awake(kind: &str) -> bool {
    matches!(
        kind,
        "PreventUserIdleSystemSleep"
            | "PreventSystemSleep"
            | "NoIdleSleepAssertion"
            | "PreventUserIdleDisplaySleep"
            | "NoDisplaySleepAssertion"
    )
}

pub fn display_kind(kind: &str) -> bool {
    matches!(
        kind,
        "PreventUserIdleDisplaySleep" | "NoDisplaySleepAssertion"
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn assertion_kinds_match_wake_rules() {
        assert!(keeps_awake("PreventUserIdleSystemSleep"));
        assert!(keeps_awake("PreventSystemSleep"));
        assert!(keeps_awake("NoIdleSleepAssertion"));
        assert!(keeps_awake("PreventUserIdleDisplaySleep"));
        assert!(keeps_awake("NoDisplaySleepAssertion"));
        assert!(!keeps_awake("UserIsActive"));
        assert!(!keeps_awake(""));

        assert!(display_kind("PreventUserIdleDisplaySleep"));
        assert!(display_kind("NoDisplaySleepAssertion"));
        assert!(!display_kind("PreventUserIdleSystemSleep"));
        assert!(!display_kind("UserIsActive"));
    }

    #[test]
    fn thermal_titles_match() {
        assert_eq!(Thermal::Nominal.title(), "Nominal");
        assert_eq!(Thermal::Fair.title(), "Fair");
        assert_eq!(Thermal::Serious.title(), "Serious");
        assert_eq!(Thermal::Critical.title(), "Critical");
    }

    #[test]
    fn thermometer_pack_round_trips() {
        let temps = Temps {
            cpu: 45.67,
            cpu_max: 61.23,
            storage: 33.4,
            found: true,
        };
        let unpacked = Thermometer::unpack(Thermometer::pack(temps));
        assert_eq!(unpacked, temps);

        let empty = Temps::default();
        assert_eq!(Thermometer::pack(empty), 0);
        assert_eq!(Thermometer::unpack(0), empty);

        let clamped = Thermometer::unpack(Thermometer::pack(Temps {
            cpu: -5.0,
            cpu_max: f32::NAN,
            storage: 999.99,
            found: true,
        }));
        assert_eq!(clamped.cpu, 0.0);
        assert_eq!(clamped.cpu_max, 0.0);
        assert_eq!(clamped.storage, 655.35);
        assert!(clamped.found);
    }

    #[test]
    fn iokit_probes_do_not_crash() {
        let _ = gpu();
        let _ = disk_bytes();
        let _ = power();
        let _ = thermal();
        let _ = serial();
        let _ = assertions();
    }
}
