//! Minimal Objective-C runtime and Foundation/AppKit helpers for macOS arm64.

use std::ffi::{CStr, CString, c_char, c_int, c_void};
use std::path::Path;

pub type Id = *mut c_void;
pub const NIL: Id = std::ptr::null_mut();

#[repr(transparent)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Sel(pub *const c_void);

#[repr(transparent)]
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Class(pub Id);

const NS_UTF8_STRING_ENCODING: usize = 4;
const NS_WINDOW_OCCLUSION_STATE_VISIBLE: usize = 1 << 1;

#[link(name = "Foundation", kind = "framework")]
unsafe extern "C" {}

#[link(name = "AppKit", kind = "framework")]
unsafe extern "C" {}

#[link(name = "objc")]
unsafe extern "C" {
    fn objc_getClass(name: *const c_char) -> Id;
    fn sel_registerName(name: *const c_char) -> *const c_void;
    fn objc_msgSend();
    fn objc_autoreleasePoolPush() -> *mut c_void;
    fn objc_autoreleasePoolPop(pool: *mut c_void);
    fn objc_retain(obj: Id) -> Id;
    fn objc_release(obj: Id);
}

unsafe extern "C" {
    static _dispatch_main_q: c_void;
    fn dispatch_after_f(
        when: u64,
        queue: *const c_void,
        context: *mut c_void,
        work: extern "C" fn(*mut c_void),
    );
    fn dispatch_time(when: u64, delta: i64) -> u64;
}

struct Pool(*mut c_void);

impl Drop for Pool {
    fn drop(&mut self) {
        // SAFETY: `self.0` was returned by `objc_autoreleasePoolPush` on this thread and is popped once.
        unsafe { objc_autoreleasePoolPop(self.0) };
    }
}

fn with_cstr<R>(s: &str, f: impl FnOnce(*const c_char) -> R) -> Option<R> {
    let bytes = s.as_bytes();
    if bytes.contains(&0) {
        return None;
    }
    if bytes.len() < 128 {
        let mut buf = [0u8; 128];
        buf[..bytes.len()].copy_from_slice(bytes);
        return Some(f(buf.as_ptr().cast()));
    }
    let c = CString::new(bytes).ok()?;
    Some(f(c.as_ptr()))
}

pub fn class(name: &str) -> Id {
    with_cstr(name, |c| {
        // SAFETY: `c` is a valid NUL-terminated UTF-8 string.
        unsafe { objc_getClass(c) }
    })
    .unwrap_or(NIL)
}

pub fn sel(name: &str) -> Sel {
    with_cstr(name, |c| {
        // SAFETY: `c` is a valid NUL-terminated UTF-8 string.
        Sel(unsafe { sel_registerName(c) })
    })
    .unwrap_or(Sel(std::ptr::null()))
}

/// Retains an Objective-C object.
///
/// # Safety
/// `obj` must be a valid Objective-C object pointer or `NIL`.
pub unsafe fn retain(obj: Id) -> Id {
    // SAFETY: Guaranteed by caller contract; `objc_retain(NIL)` is a no-op.
    unsafe { objc_retain(obj) }
}

/// Releases an Objective-C object.
///
/// # Safety
/// `obj` must be a valid retained Objective-C object pointer or `NIL`.
pub unsafe fn release(obj: Id) {
    // SAFETY: Guaranteed by caller contract; `objc_release(NIL)` is a no-op.
    unsafe { objc_release(obj) };
}

pub fn autorelease_pool<R>(f: impl FnOnce() -> R) -> R {
    // SAFETY: Matches `objc_autoreleasePoolPop` when `_pool` drops on the same thread.
    let _pool = Pool(unsafe { objc_autoreleasePoolPush() });
    f()
}

/// Sends a message taking no arguments and returning `Id`.
///
/// # Safety
/// `obj` must be `NIL` or a valid Objective-C object/class whose implementation for `selector`
/// has the exact ABI signature `(Id, Sel) -> Id`.
pub unsafe fn msg_id(obj: Id, selector: Sel) -> Id {
    // SAFETY: Caller guarantees `obj` and `selector` match `(Id, Sel) -> Id`.
    unsafe {
        let f: unsafe extern "C" fn(Id, Sel) -> Id = std::mem::transmute(objc_msgSend as *const ());
        f(obj, selector)
    }
}

/// Sends a message taking no arguments and returning `isize` (`NSInteger`).
///
/// # Safety
/// `obj` must be `NIL` or a valid Objective-C object/class whose implementation for `selector`
/// has the exact ABI signature `(Id, Sel) -> isize`.
pub unsafe fn msg_isize(obj: Id, selector: Sel) -> isize {
    // SAFETY: Caller guarantees `obj` and `selector` match `(Id, Sel) -> isize`.
    unsafe {
        let f: unsafe extern "C" fn(Id, Sel) -> isize =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, selector)
    }
}

unsafe fn msg_usize(obj: Id, selector: Sel) -> usize {
    // SAFETY: Caller guarantees `obj` and `selector` match `(Id, Sel) -> usize`.
    unsafe {
        let f: unsafe extern "C" fn(Id, Sel) -> usize =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, selector)
    }
}

unsafe fn msg_bool(obj: Id, selector: Sel) -> bool {
    // SAFETY: Caller guarantees `obj` and `selector` match `(Id, Sel) -> bool`.
    unsafe {
        let f: unsafe extern "C" fn(Id, Sel) -> bool =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, selector)
    }
}

unsafe fn msg_id_id(obj: Id, selector: Sel, arg: Id) -> Id {
    // SAFETY: Caller guarantees `obj` and `selector` match `(Id, Sel, Id) -> Id`.
    unsafe {
        let f: unsafe extern "C" fn(Id, Sel, Id) -> Id =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, selector, arg)
    }
}

unsafe fn msg_bool_id(obj: Id, selector: Sel, arg: Id) -> bool {
    // SAFETY: Caller guarantees `obj` and `selector` match `(Id, Sel, Id) -> bool`.
    unsafe {
        let f: unsafe extern "C" fn(Id, Sel, Id) -> bool =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, selector, arg)
    }
}

/// Creates an autoreleased `NSString` containing `s` (safe for embedded NUL bytes).
/// Must be called within an autorelease pool.
pub fn ns_string(s: &str) -> Id {
    let cls = class("NSString");
    if cls.is_null() {
        return NIL;
    }
    // SAFETY: `+[NSString alloc]` takes no arguments and returns `Id`.
    let raw = unsafe { msg_id(cls, sel("alloc")) };
    if raw.is_null() {
        return NIL;
    }
    let bytes = if s.is_empty() {
        std::ptr::null()
    } else {
        s.as_ptr().cast::<c_void>()
    };
    // SAFETY: `-[NSString initWithBytes:length:encoding:]` matches `(Id, Sel, *const c_void, usize, usize) -> Id`
    // and consumes `raw`, returning a +1 retained string or `NIL`.
    let obj = unsafe {
        let f: unsafe extern "C" fn(Id, Sel, *const c_void, usize, usize) -> Id =
            std::mem::transmute(objc_msgSend as *const ());
        f(
            raw,
            sel("initWithBytes:length:encoding:"),
            bytes,
            s.len(),
            NS_UTF8_STRING_ENCODING,
        )
    };
    if obj.is_null() {
        return NIL;
    }
    // SAFETY: `obj` is +1 retained; autorelease it to match Foundation factory ownership.
    unsafe { msg_id(obj, sel("autorelease")) }
}

/// Copies the UTF-8 contents of an `NSString` into a Rust `String`, returning empty on `NIL`.
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub fn from_ns_string(obj: Id) -> String {
    if obj.is_null() {
        return String::new();
    }
    // SAFETY: `-[NSString UTF8String]` matches `(Id, Sel) -> *const c_char`.
    let ptr = unsafe {
        let f: unsafe extern "C" fn(Id, Sel) -> *const c_char =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel("UTF8String"))
    };
    if ptr.is_null() {
        return String::new();
    }
    // SAFETY: `UTF8String` returns a NUL-terminated buffer valid for the lifetime of the pool/object.
    unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned()
}

/// Moves `path` to the macOS Trash via `NSFileManager`.
pub fn trash_path(path: &Path) -> bool {
    let Some(text) = path.to_str() else {
        return false;
    };
    if text.is_empty() {
        return false;
    }
    autorelease_pool(|| {
        let ns_path = ns_string(text);
        if ns_path.is_null() {
            return false;
        }
        // SAFETY: `+[NSURL fileURLWithPath:]` matches `(Id, Sel, Id) -> Id`.
        let url = unsafe { msg_id_id(class("NSURL"), sel("fileURLWithPath:"), ns_path) };
        if url.is_null() {
            return false;
        }
        // SAFETY: `+[NSFileManager defaultManager]` matches `(Id, Sel) -> Id`.
        let fm = unsafe { msg_id(class("NSFileManager"), sel("defaultManager")) };
        if fm.is_null() {
            return false;
        }
        // SAFETY: `-[NSFileManager trashItemAtURL:resultingItemURL:error:]` matches
        // `(Id, Sel, Id, *mut Id, *mut Id) -> bool`.
        unsafe {
            let f: unsafe extern "C" fn(Id, Sel, Id, *mut Id, *mut Id) -> bool =
                std::mem::transmute(objc_msgSend as *const ());
            f(
                fm,
                sel("trashItemAtURL:resultingItemURL:error:"),
                url,
                std::ptr::null_mut(),
                std::ptr::null_mut(),
            )
        }
    })
}

/// Requests graceful termination of `pid` if its running bundle path matches `bundle`.
pub fn terminate_app(pid: i32, bundle: &str) -> bool {
    autorelease_pool(|| {
        // SAFETY: `+[NSRunningApplication runningApplicationWithProcessIdentifier:]` matches
        // `(Id, Sel, c_int) -> Id`.
        let running = unsafe {
            let f: unsafe extern "C" fn(Id, Sel, c_int) -> Id =
                std::mem::transmute(objc_msgSend as *const ());
            f(
                class("NSRunningApplication"),
                sel("runningApplicationWithProcessIdentifier:"),
                pid,
            )
        };
        if running.is_null() {
            return false;
        }
        // SAFETY: `-[NSRunningApplication bundleURL]` matches `(Id, Sel) -> Id`.
        let url = unsafe { msg_id(running, sel("bundleURL")) };
        if url.is_null() {
            return false;
        }
        // SAFETY: `-[NSURL path]` matches `(Id, Sel) -> Id`.
        let path = unsafe { msg_id(url, sel("path")) };
        if from_ns_string(path) != bundle {
            return false;
        }
        // SAFETY: `-[NSRunningApplication terminate]` matches `(Id, Sel) -> bool`.
        unsafe { msg_bool(running, sel("terminate")) }
    })
}

/// Returns the Finder display name for `path`, or an empty string on failure.
pub fn display_name_at_path(path: &str) -> String {
    autorelease_pool(|| {
        // SAFETY: `+[NSFileManager defaultManager]` matches `(Id, Sel) -> Id`.
        let fm = unsafe { msg_id(class("NSFileManager"), sel("defaultManager")) };
        if fm.is_null() {
            return String::new();
        }
        let ns_path = ns_string(path);
        if ns_path.is_null() {
            return String::new();
        }
        // SAFETY: `-[NSFileManager displayNameAtPath:]` matches `(Id, Sel, Id) -> Id`.
        let name = unsafe { msg_id_id(fm, sel("displayNameAtPath:"), ns_path) };
        from_ns_string(name)
    })
}

/// Reports whether an `NSWindow` pointer is both visible and unoccluded.
#[allow(clippy::not_unsafe_ptr_arg_deref)]
pub fn window_is_visible(ns_window: *mut c_void) -> bool {
    if ns_window.is_null() {
        return false;
    }
    autorelease_pool(|| {
        // SAFETY: Caller supplies a valid `NSWindow` pointer (checked non-null above);
        // `isVisible` matches `(Id, Sel) -> bool` and `occlusionState` matches `(Id, Sel) -> usize`.
        unsafe {
            if !msg_bool(ns_window, sel("isVisible")) {
                return false;
            }
            (msg_usize(ns_window, sel("occlusionState")) & NS_WINDOW_OCCLUSION_STATE_VISIBLE) != 0
        }
    })
}

/// Opens `url` with the default handler via `NSWorkspace`.
pub fn open_url(url: &str) -> bool {
    autorelease_pool(|| {
        let ns_str = ns_string(url);
        if ns_str.is_null() {
            return false;
        }
        // SAFETY: `+[NSURL URLWithString:]` matches `(Id, Sel, Id) -> Id`.
        let ns_url = unsafe { msg_id_id(class("NSURL"), sel("URLWithString:"), ns_str) };
        if ns_url.is_null() {
            return false;
        }
        // SAFETY: `+[NSWorkspace sharedWorkspace]` matches `(Id, Sel) -> Id`.
        let ws = unsafe { msg_id(class("NSWorkspace"), sel("sharedWorkspace")) };
        if ws.is_null() {
            return false;
        }
        // SAFETY: `-[NSWorkspace openURL:]` matches `(Id, Sel, Id) -> bool`.
        unsafe { msg_bool_id(ws, sel("openURL:"), ns_url) }
    })
}

/// Returns an autoreleased `NSImage` for the file icon at `path` (or `NIL`).
/// Must be called within an autorelease pool.
pub fn icon_for_file(path: &str) -> Id {
    let ns_path = ns_string(path);
    if ns_path.is_null() {
        return NIL;
    }
    // SAFETY: `+[NSWorkspace sharedWorkspace]` matches `(Id, Sel) -> Id`.
    let ws = unsafe { msg_id(class("NSWorkspace"), sel("sharedWorkspace")) };
    if ws.is_null() {
        return NIL;
    }
    // SAFETY: `-[NSWorkspace iconForFile:]` matches `(Id, Sel, Id) -> Id`.
    unsafe { msg_id_id(ws, sel("iconForFile:"), ns_path) }
}

/// Returns an autoreleased SF Symbol `NSImage` named `name` (or `NIL`).
/// Must be called within an autorelease pool.
pub fn system_symbol(name: &str) -> Id {
    let ns_name = ns_string(name);
    if ns_name.is_null() {
        return NIL;
    }
    // SAFETY: `+[NSImage imageWithSystemSymbolName:accessibilityDescription:]` matches
    // `(Id, Sel, Id, Id) -> Id`.
    unsafe {
        let f: unsafe extern "C" fn(Id, Sel, Id, Id) -> Id =
            std::mem::transmute(objc_msgSend as *const ());
        f(
            class("NSImage"),
            sel("imageWithSystemSymbolName:accessibilityDescription:"),
            ns_name,
            NIL,
        )
    }
}

/// Runs `f` on the main dispatch queue after `delay_ms` milliseconds.
pub fn dispatch_main_after<F: FnOnce() + 'static>(delay_ms: u64, f: F) {
    extern "C" fn run<F: FnOnce()>(ctx: *mut c_void) {
        // SAFETY: `ctx` was created by `Box::into_raw` below and libdispatch invokes it once.
        let f = unsafe { Box::from_raw(ctx.cast::<F>()) };
        f();
    }
    let ns = delay_ms.saturating_mul(1_000_000).min(i64::MAX as u64) as i64;
    let ctx = Box::into_raw(Box::new(f)).cast::<c_void>();
    // SAFETY: `DISPATCH_TIME_NOW` is 0, `_dispatch_main_q` is the static main queue, and
    // `run::<F>` takes ownership of `ctx` and frees it once executed.
    unsafe {
        let when = dispatch_time(0, ns);
        dispatch_after_f(when, &raw const _dispatch_main_q, ctx, run::<F>);
    }
}
