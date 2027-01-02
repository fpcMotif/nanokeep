use std::fs::File;
use std::path::{Path, PathBuf};

#[cfg(target_os = "macos")]
use std::ffi::{c_char, c_void};
#[cfg(target_os = "macos")]
use std::ptr;

use crate::objc::Id;
#[cfg(not(target_os = "macos"))]
use crate::objc::NIL;

pub const PANEL_W: f64 = 380.0;
pub const PANEL_H: f64 = 110.0;
pub const DRAG_COPY_LINK_GENERIC: usize = 1 | 2 | 4;

const OVERLAP_SETTINGS: f64 = 20.0;
const LIFT_ALONE: f64 = 80.0;
const SCREEN_MARGIN_X: f64 = 12.0;
const SCREEN_MARGIN_Y: f64 = 8.0;

#[cfg(target_os = "macos")]
const SETTINGS_URLS: &[&str] = &[
    "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
    "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
];
#[cfg(target_os = "macos")]
const SETTINGS_OWNERS: &[&str] = &["System Settings", "System Preferences"];
#[cfg(target_os = "macos")]
const BORDERLESS_NONACTIVATING: usize = 1 << 7;
#[cfg(target_os = "macos")]
const FLOATING_LEVEL: isize = 3;
#[cfg(target_os = "macos")]
const NS_BACKING_STORE_BUFFERED: usize = 2;
#[cfg(target_os = "macos")]
const CG_WINDOW_LIST_OPTION_ON_SCREEN_ONLY: u32 = 1;
#[cfg(target_os = "macos")]
const CG_WINDOW_LIST_EXCLUDE_DESKTOP_ELEMENTS: u32 = 16;
#[cfg(target_os = "macos")]
const OBJC_ASSOCIATION_ASSIGN: usize = 0;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
#[repr(C)]
pub struct CGPoint {
    pub x: f64,
    pub y: f64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
#[repr(C)]
pub struct CGSize {
    pub width: f64,
    pub height: f64,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
#[repr(C)]
pub struct CGRect {
    pub origin: CGPoint,
    pub size: CGSize,
}

fn rect(x: f64, y: f64, w: f64, h: f64) -> CGRect {
    CGRect {
        origin: CGPoint { x, y },
        size: CGSize {
            width: w,
            height: h,
        },
    }
}

/// macOS guards the TCC database with Full Disk Access: reading it is the grant check.
pub fn granted(home: &Path) -> bool {
    let tcc = home.join("Library/Application Support/com.apple.TCC/TCC.db");
    File::open(tcc).is_ok()
}

/// Under the System Settings window when it is on screen, else low in the middle of the screen.
pub fn anchor(target: Option<CGRect>, screen: CGRect) -> CGRect {
    let mut r = match target {
        Some(t) => rect(
            t.origin.x + t.size.width / 2.0 - PANEL_W / 2.0,
            t.origin.y - PANEL_H + OVERLAP_SETTINGS,
            PANEL_W,
            PANEL_H,
        ),
        None => rect(
            screen.origin.x + screen.size.width / 2.0 - PANEL_W / 2.0,
            screen.origin.y + LIFT_ALONE,
            PANEL_W,
            PANEL_H,
        ),
    };
    let min_x = screen.origin.x + SCREEN_MARGIN_X;
    let max_x = (screen.origin.x + screen.size.width - PANEL_W - SCREEN_MARGIN_X).max(min_x);
    let min_y = screen.origin.y + SCREEN_MARGIN_Y;
    let max_y = (screen.origin.y + screen.size.height - PANEL_H - SCREEN_MARGIN_Y).max(min_y);
    r.origin.x = r.origin.x.clamp(min_x, max_x);
    r.origin.y = r.origin.y.clamp(min_y, max_y);
    r
}

pub fn drag_mask() -> usize {
    DRAG_COPY_LINK_GENERIC
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Idle,
    Guiding,
    Granted,
}

#[cfg(target_os = "macos")]
#[link(name = "CoreGraphics", kind = "framework")]
unsafe extern "C" {
    fn CGWindowListCopyWindowInfo(option: u32, relative: u32) -> Id;
    fn CGRectMakeWithDictionaryRepresentation(dict: Id, rect: *mut CGRect) -> bool;
}

#[cfg(target_os = "macos")]
#[link(name = "CoreFoundation", kind = "framework")]
unsafe extern "C" {
    fn CFRelease(obj: Id);
}

#[cfg(target_os = "macos")]
#[link(name = "objc")]
unsafe extern "C" {
    fn objc_msgSend();
    fn objc_getClass(name: *const c_char) -> Id;
    fn objc_allocateClassPair(superclass: Id, name: *const c_char, extra_bytes: usize) -> Id;
    fn objc_registerClassPair(cls: Id);
    fn objc_getProtocol(name: *const c_char) -> Id;
    fn class_addMethod(
        cls: Id,
        sel: crate::objc::Sel,
        imp: *const c_void,
        types: *const c_char,
    ) -> bool;
    fn class_addProtocol(cls: Id, protocol: Id) -> bool;
    fn objc_setAssociatedObject(obj: Id, key: *const c_void, value: Id, policy: usize);
    fn objc_getAssociatedObject(obj: Id, key: *const c_void) -> Id;
}

#[cfg(target_os = "macos")]
static GUIDE_KEY: u8 = 0;

struct Inner {
    home: PathBuf,
    on_granted: Box<dyn Fn() + Send + 'static>,
    phase: Phase,
    item: String,
    #[cfg(target_os = "macos")]
    panel: Id,
    #[cfg(target_os = "macos")]
    controller: Id,
    #[cfg(target_os = "macos")]
    card: Id,
    #[cfg(target_os = "macos")]
    timer: Id,
    #[cfg(target_os = "macos")]
    close_timer: Id,
    #[cfg(target_os = "macos")]
    title: Id,
    #[cfg(target_os = "macos")]
    arrow: Id,
    #[cfg(target_os = "macos")]
    footer: Id,
}

// Inner holds raw AppKit pointers used strictly on the main thread; Box pins its address across moves of Guide.
unsafe impl Send for Inner {}

pub struct Guide {
    inner: Box<Inner>,
}

impl Guide {
    pub fn new(home: PathBuf, on_granted: Box<dyn Fn() + Send + 'static>) -> Self {
        Self {
            inner: Box::new(Inner {
                home,
                on_granted,
                phase: Phase::Idle,
                item: String::new(),
                #[cfg(target_os = "macos")]
                panel: std::ptr::null_mut(),
                #[cfg(target_os = "macos")]
                controller: std::ptr::null_mut(),
                #[cfg(target_os = "macos")]
                card: std::ptr::null_mut(),
                #[cfg(target_os = "macos")]
                timer: std::ptr::null_mut(),
                #[cfg(target_os = "macos")]
                close_timer: std::ptr::null_mut(),
                #[cfg(target_os = "macos")]
                title: std::ptr::null_mut(),
                #[cfg(target_os = "macos")]
                arrow: std::ptr::null_mut(),
                #[cfg(target_os = "macos")]
                footer: std::ptr::null_mut(),
            }),
        }
    }

    pub fn phase(&self) -> Phase {
        self.inner.phase
    }

    pub fn begin(&mut self) {
        self.inner.begin();
    }

    pub fn poll(&mut self) {
        self.inner.poll();
    }

    pub fn dismiss(&mut self) {
        self.inner.dismiss();
    }

    /// The path a user drags into the list: the app bundle, or the bare executable when unbundled.
    pub fn drag_path(&mut self) -> String {
        self.inner.drag_path()
    }
}

impl Drop for Guide {
    fn drop(&mut self) {
        self.inner.dismiss();
    }
}

#[cfg(not(target_os = "macos"))]
impl Inner {
    fn begin(&mut self) {
        if granted(&self.home) {
            self.phase = Phase::Granted;
            (self.on_granted)();
        } else {
            self.phase = Phase::Guiding;
        }
    }

    fn poll(&mut self) {
        if self.phase != Phase::Guiding {
            return;
        }
        if granted(&self.home) {
            self.phase = Phase::Granted;
            (self.on_granted)();
        }
    }

    fn dismiss(&mut self) {
        if self.phase == Phase::Guiding {
            self.phase = Phase::Idle;
        }
    }

    fn drag_path(&mut self) -> String {
        let chosen = std::env::current_exe()
            .ok()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_default();
        self.item = chosen.clone();
        chosen
    }
}

#[cfg(not(target_os = "macos"))]
pub fn dragging_item(_path: &str) -> Id {
    NIL
}

#[cfg(not(target_os = "macos"))]
pub fn dragging_item_url(_path: &str) -> String {
    String::new()
}

#[cfg(target_os = "macos")]
impl Inner {
    fn begin(&mut self) {
        use crate::objc::{self, NIL, class, sel};

        if granted(&self.home) {
            self.grant();
            return;
        }
        if self.phase == Phase::Guiding {
            if self.panel != NIL {
                // SAFETY: `self.panel` is a live retained `NSPanel` until `dismiss`.
                unsafe { msg_void(self.panel, sel("orderFrontRegardless")) };
            }
            return;
        }
        self.phase = Phase::Guiding;
        for url in SETTINGS_URLS {
            if objc::open_url(url) {
                break;
            }
        }
        self.build();
        self.place();
        // SAFETY: `build()` initializes `self.panel` and `self.controller` to retained AppKit objects.
        unsafe {
            msg_void(self.panel, sel("orderFrontRegardless"));
            type ScheduleFn =
                unsafe extern "C" fn(Id, objc::Sel, f64, Id, objc::Sel, Id, bool) -> Id;
            let f: ScheduleFn = std::mem::transmute(objc_msgSend as *const ());
            let timer = f(
                class("NSTimer"),
                sel("scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:"),
                0.5,
                self.controller,
                sel("poll:"),
                NIL,
                true,
            );
            self.timer = objc::retain(timer);
        }
    }

    fn poll(&mut self) {
        if self.phase != Phase::Guiding {
            return;
        }
        if granted(&self.home) {
            self.grant();
            return;
        }
        self.place();
    }

    fn grant(&mut self) {
        use crate::objc::{self, NIL, class, ns_string, sel};

        self.stop_timer();
        let was_guiding = self.phase == Phase::Guiding;
        self.phase = Phase::Granted;
        (self.on_granted)();
        if !was_guiding || self.panel == NIL {
            return;
        }
        objc::autorelease_pool(|| {
            // SAFETY: views and controller were retained by `build()` and are valid while `self.panel != NIL`.
            unsafe {
                msg_void_id(
                    self.title,
                    sel("setStringValue:"),
                    ns_string("Full Disk Access granted"),
                );
                msg_void_id(
                    self.arrow,
                    sel("setImage:"),
                    symbol("checkmark.circle.fill"),
                );
                let green = msg_id(class("NSColor"), sel("systemGreenColor"));
                msg_void_id(self.arrow, sel("setContentTintColor:"), green);
                msg_void_bool(self.card, sel("setHidden:"), true);
                msg_void_id(
                    self.footer,
                    sel("setStringValue:"),
                    ns_string("nanokeep can now clean Installers and the Trash."),
                );
                self.stop_close_timer();
                type ScheduleFn =
                    unsafe extern "C" fn(Id, objc::Sel, f64, Id, objc::Sel, Id, bool) -> Id;
                let f: ScheduleFn = std::mem::transmute(objc_msgSend as *const ());
                let close_timer = f(
                    class("NSTimer"),
                    sel("scheduledTimerWithTimeInterval:target:selector:userInfo:repeats:"),
                    1.5,
                    self.controller,
                    sel("dismiss:"),
                    NIL,
                    false,
                );
                self.close_timer = objc::retain(close_timer);
            }
        });
    }

    fn dismiss(&mut self) {
        use crate::objc::{self, NIL, sel};

        self.stop_timer();
        self.stop_close_timer();
        if self.phase == Phase::Guiding {
            self.phase = Phase::Idle;
        }
        if self.panel == NIL {
            return;
        }
        let panel = self.panel;
        let controller = self.controller;
        let card = self.card;
        self.panel = NIL;
        self.controller = NIL;
        self.card = NIL;
        self.title = NIL;
        self.arrow = NIL;
        self.footer = NIL;
        // SAFETY: clearing associated object pointers prevents callbacks from dereferencing a dropped `Inner`.
        unsafe {
            if card != NIL {
                objc_setAssociatedObject(
                    card,
                    (&raw const GUIDE_KEY).cast::<c_void>(),
                    NIL,
                    OBJC_ASSOCIATION_ASSIGN,
                );
            }
            if controller != NIL {
                objc_setAssociatedObject(
                    controller,
                    (&raw const GUIDE_KEY).cast::<c_void>(),
                    NIL,
                    OBJC_ASSOCIATION_ASSIGN,
                );
                objc::release(controller);
            }
            msg_void_id(panel, sel("orderOut:"), NIL);
            objc::release(panel);
        }
    }

    fn stop_timer(&mut self) {
        use crate::objc::{self, NIL, sel};

        if self.timer == NIL {
            return;
        }
        let t = self.timer;
        self.timer = NIL;
        // SAFETY: `t` is a retained `NSTimer`.
        unsafe {
            msg_void(t, sel("invalidate"));
            objc::release(t);
        }
    }

    fn stop_close_timer(&mut self) {
        use crate::objc::{self, NIL, sel};

        if self.close_timer == NIL {
            return;
        }
        let t = self.close_timer;
        self.close_timer = NIL;
        // SAFETY: `t` is a retained `NSTimer`.
        unsafe {
            msg_void(t, sel("invalidate"));
            objc::release(t);
        }
    }

    fn drag_path(&mut self) -> String {
        use crate::objc::{self, class, from_ns_string, sel};

        let chosen = objc::autorelease_pool(|| unsafe {
            let bundle = msg_id(class("NSBundle"), sel("mainBundle"));
            let path = from_ns_string(msg_id(bundle, sel("bundlePath")));
            if path.ends_with(".app") {
                path
            } else {
                from_ns_string(msg_id(bundle, sel("executablePath")))
            }
        });
        self.item = chosen.clone();
        chosen
    }

    fn build(&mut self) {
        use crate::objc::{self, NIL, class, sel};

        let inner_ptr: *mut Inner = ptr::from_mut(self);
        objc::autorelease_pool(|| {
            let path = self.drag_path();
            // SAFETY: all AppKit calls use matching arm64 `objc_msgSend` signatures inside an autorelease pool.
            unsafe {
                let panel_cls = define_panel_class();
                let panel_alloc = msg_id(panel_cls, sel("alloc"));
                type InitPanelFn =
                    unsafe extern "C" fn(Id, objc::Sel, CGRect, usize, usize, bool) -> Id;
                let init_panel: InitPanelFn = std::mem::transmute(objc_msgSend as *const ());
                let panel = init_panel(
                    panel_alloc,
                    sel("initWithContentRect:styleMask:backing:defer:"),
                    rect(0.0, 0.0, PANEL_W, PANEL_H),
                    BORDERLESS_NONACTIVATING,
                    NS_BACKING_STORE_BUFFERED,
                    false,
                );
                msg_void_bool(panel, sel("setReleasedWhenClosed:"), false);
                msg_void_bool(panel, sel("setFloatingPanel:"), true);
                msg_void_bool(panel, sel("setHidesOnDeactivate:"), false);
                msg_void_isize(panel, sel("setLevel:"), FLOATING_LEVEL);
                msg_void_bool(panel, sel("setOpaque:"), false);
                msg_void_id(
                    panel,
                    sel("setBackgroundColor:"),
                    msg_id(class("NSColor"), sel("clearColor")),
                );
                msg_void_bool(panel, sel("setHasShadow:"), true);
                msg_void_bool(panel, sel("setMovableByWindowBackground:"), true);
                msg_void_usize(panel, sel("setCollectionBehavior:"), 1 | (1 << 8));

                let controller_cls = define_controller_class();
                let controller = msg_id(controller_cls, sel("new"));
                objc_setAssociatedObject(
                    controller,
                    (&raw const GUIDE_KEY).cast::<c_void>(),
                    inner_ptr.cast::<c_void>(),
                    OBJC_ASSOCIATION_ASSIGN,
                );

                let glass = msg_init_frame(
                    class("NSVisualEffectView"),
                    rect(0.0, 0.0, PANEL_W, PANEL_H),
                );
                msg_void_isize(glass, sel("setMaterial:"), 6);
                msg_void_isize(glass, sel("setBlendingMode:"), 0);
                msg_void_isize(glass, sel("setState:"), 1);
                msg_void_bool(glass, sel("setWantsLayer:"), true);
                let layer = msg_id(glass, sel("layer"));
                msg_void_f64(layer, sel("setCornerRadius:"), 16.0);
                msg_void_bool(layer, sel("setMasksToBounds:"), true);
                msg_void_id(panel, sel("setContentView:"), glass);
                objc::release(glass);

                let arrow = image_view(symbol("arrow.up"), rect(14.0, 80.0, 14.0, 16.0));
                msg_void_id(
                    arrow,
                    sel("setContentTintColor:"),
                    msg_id(class("NSColor"), sel("controlAccentColor")),
                );
                add_subview(glass, arrow);

                let title = label(
                    "Drag nanokeep into the Full Disk Access list",
                    12.5,
                    0.23,
                    "labelColor",
                    rect(32.0, 79.0, 310.0, 18.0),
                );
                add_subview(glass, title);

                type ButtonFn = unsafe extern "C" fn(Id, objc::Sel, Id, Id, objc::Sel) -> Id;
                let button_fn: ButtonFn = std::mem::transmute(objc_msgSend as *const ());
                let x_btn = button_fn(
                    class("NSButton"),
                    sel("buttonWithImage:target:action:"),
                    symbol("xmark"),
                    controller,
                    sel("dismiss:"),
                );
                msg_void_bool(x_btn, sel("setBordered:"), false);
                msg_void_rect(
                    x_btn,
                    sel("setFrame:"),
                    rect(PANEL_W - 30.0, 80.0, 16.0, 16.0),
                );
                add_subview(glass, x_btn);

                let card_cls = define_card_class();
                let card = msg_init_frame(card_cls, rect(14.0, 32.0, PANEL_W - 28.0, 38.0));
                objc_setAssociatedObject(
                    card,
                    (&raw const GUIDE_KEY).cast::<c_void>(),
                    inner_ptr.cast::<c_void>(),
                    OBJC_ASSOCIATION_ASSIGN,
                );
                msg_void_bool(card, sel("setWantsLayer:"), true);
                let card_layer = msg_id(card, sel("layer"));
                msg_void_f64(card_layer, sel("setCornerRadius:"), 8.0);
                type ColorWhiteFn = unsafe extern "C" fn(Id, objc::Sel, f64, f64) -> Id;
                let color_white: ColorWhiteFn = std::mem::transmute(objc_msgSend as *const ());
                let tint = color_white(class("NSColor"), sel("colorWithWhite:alpha:"), 0.5, 0.14);
                let cg_color = msg_id(tint, sel("CGColor"));
                msg_void_id(card_layer, sel("setBackgroundColor:"), cg_color);
                add_subview(card, image_view(icon(&path), rect(10.0, 8.0, 22.0, 22.0)));
                add_subview(
                    card,
                    label(
                        "nanokeep",
                        12.0,
                        0.23,
                        "labelColor",
                        rect(40.0, 10.0, 200.0, 17.0),
                    ),
                );
                add_subview(
                    card,
                    image_view(
                        symbol("line.3.horizontal"),
                        rect(PANEL_W - 28.0 - 26.0, 11.0, 14.0, 14.0),
                    ),
                );
                add_subview(glass, card);
                objc::release(card);

                let footer = label(
                    "Or click + in System Settings and choose nanokeep",
                    10.5,
                    0.0,
                    "secondaryLabelColor",
                    rect(14.0, 10.0, PANEL_W - 28.0, 15.0),
                );
                add_subview(glass, footer);

                self.panel = panel;
                self.controller = controller;
                self.title = title;
                self.arrow = arrow;
                self.card = card;
                self.footer = footer;
                let _ = NIL;
            }
        });
    }

    fn place(&self) {
        use crate::objc::{NIL, class, sel};

        if self.panel == NIL {
            return;
        }
        // SAFETY: queries NSScreen and moves `self.panel` with matching arm64 `objc_msgSend` signatures.
        unsafe {
            let screens = msg_id(class("NSScreen"), sel("screens"));
            if msg_usize(screens, sel("count")) == 0 {
                return;
            }
            let first = msg_id_usize(screens, sel("objectAtIndex:"), 0);
            let primary = msg_rect(first, sel("frame"));
            let main = msg_id(class("NSScreen"), sel("mainScreen"));
            if main == NIL {
                return;
            }
            let visible = msg_rect(main, sel("visibleFrame"));
            let frame = anchor(settings_window(primary.size.height), visible);
            let now = msg_rect(self.panel, sel("frame"));
            if (now.origin.x - frame.origin.x).abs() > 4.0
                || (now.origin.y - frame.origin.y).abs() > 4.0
            {
                type SetFrameFn = unsafe extern "C" fn(Id, crate::objc::Sel, CGRect, bool);
                let set_frame: SetFrameFn = std::mem::transmute(objc_msgSend as *const ());
                set_frame(self.panel, sel("setFrame:display:"), frame, true);
            }
        }
    }
}

#[cfg(target_os = "macos")]
fn settings_window(primary_height: f64) -> Option<CGRect> {
    use crate::objc::{NIL, from_ns_string, ns_string, sel};

    // SAFETY: CFArray returned by `CGWindowListCopyWindowInfo` is owned and released via `CFRelease`.
    unsafe {
        let list = CGWindowListCopyWindowInfo(
            CG_WINDOW_LIST_OPTION_ON_SCREEN_ONLY | CG_WINDOW_LIST_EXCLUDE_DESKTOP_ELEMENTS,
            0,
        );
        if list == NIL {
            return None;
        }
        let n = msg_usize(list, sel("count"));
        let key_owner = ns_string("kCGWindowOwnerName");
        let key_layer = ns_string("kCGWindowLayer");
        let key_bounds = ns_string("kCGWindowBounds");
        let mut found = None;
        for i in 0..n {
            let info = msg_id_usize(list, sel("objectAtIndex:"), i);
            let owner = from_ns_string(msg_id_id(info, sel("objectForKey:"), key_owner));
            if !SETTINGS_OWNERS.iter().any(|&o| o == owner) {
                continue;
            }
            let layer = msg_id_id(info, sel("objectForKey:"), key_layer);
            if layer == NIL || msg_isize(layer, sel("integerValue")) != 0 {
                continue;
            }
            let dict = msg_id_id(info, sel("objectForKey:"), key_bounds);
            if dict == NIL {
                continue;
            }
            let mut q = CGRect::default();
            if !CGRectMakeWithDictionaryRepresentation(dict, &mut q) {
                continue;
            }
            found = Some(rect(
                q.origin.x,
                primary_height - (q.origin.y + q.size.height),
                q.size.width,
                q.size.height,
            ));
            break;
        }
        CFRelease(list);
        found
    }
}

/// What the card hands to a drag: the file URL of `path`, shown as its Finder icon. Caller releases.
#[cfg(target_os = "macos")]
pub fn dragging_item(path: &str) -> Id {
    use crate::objc::{class, ns_string, sel};

    // SAFETY: `alloc` + `initWithPasteboardWriter:` returns a retained (+1) `NSDraggingItem`.
    unsafe {
        let url = msg_id_id(class("NSURL"), sel("fileURLWithPath:"), ns_string(path));
        let alloc = msg_id(class("NSDraggingItem"), sel("alloc"));
        let item = msg_id_id(alloc, sel("initWithPasteboardWriter:"), url);
        type SetDraggingFn = unsafe extern "C" fn(Id, crate::objc::Sel, CGRect, Id);
        let set_dragging: SetDraggingFn = std::mem::transmute(objc_msgSend as *const ());
        set_dragging(
            item,
            sel("setDraggingFrame:contents:"),
            rect(10.0, 8.0, 22.0, 22.0),
            icon(path),
        );
        item
    }
}

/// Creates a temporary `NSDraggingItem` for `path`, extracts its pasteboard URL string, and releases it.
#[cfg(target_os = "macos")]
pub fn dragging_item_url(path: &str) -> String {
    use crate::objc::{self, NIL, from_ns_string, sel};

    objc::autorelease_pool(|| {
        let item = dragging_item(path);
        if item == NIL {
            return String::new();
        }
        // SAFETY: `item` is a retained `NSDraggingItem` initialized with an `NSURL` writer.
        unsafe {
            let writer = msg_id(item, sel("item"));
            let url_str = if writer != NIL {
                from_ns_string(msg_id(writer, sel("absoluteString")))
            } else {
                String::new()
            };
            objc::release(item);
            url_str
        }
    })
}

#[cfg(target_os = "macos")]
unsafe fn define_panel_class() -> Id {
    let name = c"NanokeepCoffeeGuidePanel";
    // SAFETY: caller ensures main thread and valid superclass lookup.
    unsafe {
        let existing = objc_getClass(name.as_ptr());
        if existing != crate::objc::NIL {
            return existing;
        }
        let cls = objc_allocateClassPair(crate::objc::class("NSPanel"), name.as_ptr(), 0);
        objc_registerClassPair(cls);
        cls
    }
}

#[cfg(target_os = "macos")]
unsafe fn define_controller_class() -> Id {
    let name = c"NanokeepCoffeeGuideController";
    // SAFETY: caller ensures main thread; methods match the ObjC type encodings below.
    unsafe {
        let existing = objc_getClass(name.as_ptr());
        if existing != crate::objc::NIL {
            return existing;
        }
        let cls = objc_allocateClassPair(crate::objc::class("NSObject"), name.as_ptr(), 0);
        class_addMethod(
            cls,
            crate::objc::sel("poll:"),
            poll_action as *const () as *const c_void,
            c"v@:@".as_ptr(),
        );
        class_addMethod(
            cls,
            crate::objc::sel("dismiss:"),
            dismiss_action as *const () as *const c_void,
            c"v@:@".as_ptr(),
        );
        objc_registerClassPair(cls);
        cls
    }
}

#[cfg(target_os = "macos")]
unsafe fn define_card_class() -> Id {
    let name = c"NanokeepCoffeeDragCard";
    // SAFETY: caller ensures main thread; methods match the ObjC type encodings below.
    unsafe {
        let existing = objc_getClass(name.as_ptr());
        if existing != crate::objc::NIL {
            return existing;
        }
        let cls = objc_allocateClassPair(crate::objc::class("NSView"), name.as_ptr(), 0);
        let proto = objc_getProtocol(c"NSDraggingSource".as_ptr());
        if proto != crate::objc::NIL {
            class_addProtocol(cls, proto);
        }
        class_addMethod(
            cls,
            crate::objc::sel("mouseDown:"),
            card_mouse_down as *const () as *const c_void,
            c"v@:@".as_ptr(),
        );
        class_addMethod(
            cls,
            crate::objc::sel("hitTest:"),
            card_hit_test as *const () as *const c_void,
            c"@@:{CGPoint=dd}".as_ptr(),
        );
        class_addMethod(
            cls,
            crate::objc::sel("draggingSession:sourceOperationMaskForDraggingContext:"),
            card_mask as *const () as *const c_void,
            c"Q@:@q".as_ptr(),
        );
        objc_registerClassPair(cls);
        cls
    }
}

#[cfg(target_os = "macos")]
unsafe fn guide_from_obj(obj: Id) -> *mut Inner {
    // SAFETY: associated object was set with `ptr::from_mut` and cleared before `Inner` is dropped.
    unsafe {
        objc_getAssociatedObject(obj, (&raw const GUIDE_KEY).cast::<c_void>()).cast::<Inner>()
    }
}

#[cfg(target_os = "macos")]
unsafe extern "C" fn poll_action(self_obj: Id, _cmd: crate::objc::Sel, _sender: Id) {
    // SAFETY: invoked on the main thread while `Inner` is alive (cleared in `dismiss`).
    unsafe {
        let g = guide_from_obj(self_obj);
        if !g.is_null() {
            (*g).poll();
        }
    }
}

#[cfg(target_os = "macos")]
unsafe extern "C" fn dismiss_action(self_obj: Id, _cmd: crate::objc::Sel, _sender: Id) {
    // SAFETY: invoked on the main thread while `Inner` is alive (cleared in `dismiss`).
    unsafe {
        let g = guide_from_obj(self_obj);
        if !g.is_null() {
            (*g).dismiss();
        }
    }
}

#[cfg(target_os = "macos")]
unsafe extern "C" fn card_hit_test(self_obj: Id, _cmd: crate::objc::Sel, point: CGPoint) -> Id {
    // SAFETY: `self_obj` is a `NanokeepCoffeeDragCard` subclass of `NSView`.
    unsafe {
        let f = msg_rect(self_obj, crate::objc::sel("frame"));
        let inside = point.x >= f.origin.x
            && point.y >= f.origin.y
            && point.x < f.origin.x + f.size.width
            && point.y < f.origin.y + f.size.height;
        if inside { self_obj } else { crate::objc::NIL }
    }
}

#[cfg(target_os = "macos")]
unsafe extern "C" fn card_mask(
    _self_obj: Id,
    _cmd: crate::objc::Sel,
    _session: Id,
    _context: isize,
) -> usize {
    DRAG_COPY_LINK_GENERIC
}

#[cfg(target_os = "macos")]
unsafe extern "C" fn card_mouse_down(self_obj: Id, _cmd: crate::objc::Sel, event: Id) {
    use crate::objc::{self, class, sel};

    // SAFETY: invoked on main thread; `dragging_item` returns +1 retained item released after starting session.
    unsafe {
        let g = guide_from_obj(self_obj);
        if g.is_null() {
            return;
        }
        let item = dragging_item(&(*g).item);
        let items = msg_id_id(class("NSArray"), sel("arrayWithObject:"), item);
        type BeginDragFn = unsafe extern "C" fn(Id, crate::objc::Sel, Id, Id, Id) -> Id;
        let begin_drag: BeginDragFn = std::mem::transmute(objc_msgSend as *const ());
        let _ = begin_drag(
            self_obj,
            sel("beginDraggingSessionWithItems:event:source:"),
            items,
            event,
            self_obj,
        );
        objc::release(item);
    }
}

#[cfg(target_os = "macos")]
unsafe fn symbol(name: &str) -> Id {
    crate::objc::system_symbol(name)
}

#[cfg(target_os = "macos")]
unsafe fn icon(path: &str) -> Id {
    crate::objc::icon_for_file(path)
}

#[cfg(target_os = "macos")]
unsafe fn image_view(image: Id, frame: CGRect) -> Id {
    use crate::objc::{class, sel};

    // SAFETY: creates an autoreleased `NSImageView` and assigns its frame.
    unsafe {
        let v = msg_id_id(class("NSImageView"), sel("imageViewWithImage:"), image);
        msg_void_rect(v, sel("setFrame:"), frame);
        v
    }
}

#[cfg(target_os = "macos")]
unsafe fn label(text: &str, size: f64, weight: f64, color: &str, frame: CGRect) -> Id {
    use crate::objc::{class, ns_string, sel};

    // SAFETY: creates an autoreleased `NSTextField` label with standard AppKit selectors.
    unsafe {
        let l = msg_id_id(
            class("NSTextField"),
            sel("labelWithString:"),
            ns_string(text),
        );
        type FontFn = unsafe extern "C" fn(Id, crate::objc::Sel, f64, f64) -> Id;
        let font_fn: FontFn = std::mem::transmute(objc_msgSend as *const ());
        let font = font_fn(
            class("NSFont"),
            sel("systemFontOfSize:weight:"),
            size,
            weight,
        );
        msg_void_id(l, sel("setFont:"), font);
        let c = msg_id(class("NSColor"), sel(color));
        msg_void_id(l, sel("setTextColor:"), c);
        msg_void_rect(l, sel("setFrame:"), frame);
        l
    }
}

#[cfg(target_os = "macos")]
unsafe fn add_subview(parent: Id, child: Id) {
    // SAFETY: caller passes valid `NSView` objects.
    unsafe { msg_void_id(parent, crate::objc::sel("addSubview:"), child) };
}

#[cfg(target_os = "macos")]
unsafe fn msg_void(obj: Id, sel: crate::objc::Sel) {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel) =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel);
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_void_id(obj: Id, sel: crate::objc::Sel, arg: Id) {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, Id) =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel, arg);
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_void_bool(obj: Id, sel: crate::objc::Sel, arg: bool) {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, bool) =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel, arg);
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_void_isize(obj: Id, sel: crate::objc::Sel, arg: isize) {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, isize) =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel, arg);
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_void_usize(obj: Id, sel: crate::objc::Sel, arg: usize) {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, usize) =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel, arg);
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_void_f64(obj: Id, sel: crate::objc::Sel, arg: f64) {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, f64) =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel, arg);
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_void_rect(obj: Id, sel: crate::objc::Sel, arg: CGRect) {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, CGRect) =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel, arg);
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_id(obj: Id, sel: crate::objc::Sel) -> Id {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel) -> Id =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel)
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_id_id(obj: Id, sel: crate::objc::Sel, arg: Id) -> Id {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, Id) -> Id =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel, arg)
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_id_usize(obj: Id, sel: crate::objc::Sel, arg: usize) -> Id {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, usize) -> Id =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel, arg)
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_usize(obj: Id, sel: crate::objc::Sel) -> usize {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel) -> usize =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel)
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_isize(obj: Id, sel: crate::objc::Sel) -> isize {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel) -> isize =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel)
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_rect(obj: Id, sel: crate::objc::Sel) -> CGRect {
    unsafe {
        let f: unsafe extern "C" fn(Id, crate::objc::Sel) -> CGRect =
            std::mem::transmute(objc_msgSend as *const ());
        f(obj, sel)
    }
}

#[cfg(target_os = "macos")]
unsafe fn msg_init_frame(cls: Id, frame: CGRect) -> Id {
    unsafe {
        let alloc = msg_id(cls, crate::objc::sel("alloc"));
        let f: unsafe extern "C" fn(Id, crate::objc::Sel, CGRect) -> Id =
            std::mem::transmute(objc_msgSend as *const ());
        f(alloc, crate::objc::sel("initWithFrame:"), frame)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn anchor_below_settings_window() {
        let screen = rect(0.0, 0.0, 1440.0, 900.0);
        let settings = rect(300.0, 200.0, 720.0, 600.0);
        let r = anchor(Some(settings), screen);
        assert_eq!(r, rect(470.0, 110.0, PANEL_W, PANEL_H));
    }

    #[test]
    fn anchor_centered_when_no_settings_window() {
        let screen = rect(0.0, 0.0, 1440.0, 900.0);
        let r = anchor(None, screen);
        assert_eq!(r, rect(530.0, 80.0, PANEL_W, PANEL_H));
    }

    #[test]
    fn anchor_clamps_to_screen_margins() {
        let screen = rect(100.0, 50.0, 1000.0, 700.0);
        let left_low = rect(-500.0, -200.0, 400.0, 400.0);
        assert_eq!(
            anchor(Some(left_low), screen),
            rect(112.0, 58.0, PANEL_W, PANEL_H)
        );
        let right_high = rect(2000.0, 1200.0, 400.0, 400.0);
        assert_eq!(
            anchor(Some(right_high), screen),
            rect(
                100.0 + 1000.0 - PANEL_W - 12.0,
                50.0 + 700.0 - PANEL_H - 8.0,
                PANEL_W,
                PANEL_H
            )
        );
    }

    #[test]
    fn anchor_handles_tiny_screen_without_panic() {
        let tiny = rect(0.0, 0.0, 200.0, 80.0);
        let r = anchor(None, tiny);
        assert_eq!(r, rect(12.0, 8.0, PANEL_W, PANEL_H));
    }
}
