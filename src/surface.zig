const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const objc = nanoui.objc;
const assert = std.debug.assert;

const CFRef = *anyopaque;
extern "c" const kIOSurfaceWidth: CFRef;
extern "c" const kIOSurfaceHeight: CFRef;
extern "c" const kIOSurfaceBytesPerRow: CFRef;
extern "c" const kIOSurfaceBytesPerElement: CFRef;
extern "c" const kIOSurfacePixelFormat: CFRef;
extern "c" fn IOSurfaceCreate(props: objc.Object) ?*anyopaque;
extern "c" fn IOSurfaceLock(surface: *anyopaque, options: u32, seed: ?*u32) i32;
extern "c" fn IOSurfaceUnlock(surface: *anyopaque, options: u32, seed: ?*u32) i32;
extern "c" fn IOSurfaceGetBaseAddress(surface: *anyopaque) [*]u8;
extern "c" fn IOSurfaceGetBytesPerRow(surface: *anyopaque) usize;
extern "c" fn IOSurfaceSetPurgeable(surface: *anyopaque, new_state: u32, old_state: ?*u32) i32;
extern "c" fn CFRelease(ref: *anyopaque) void;
extern "c" fn sel_getName(s: objc.SEL) [*:0]const u8;
extern "c" fn CACurrentMediaTime() f64;
extern "c" fn malloc_zone_pressure_relief(zone: ?*anyopaque, goal: usize) usize;

const Instance = @typeInfo(@FieldType(@FieldType(ui.Tester, "instances"), "items")).pointer.child;
const rest_after: f64 = 0.25;
const occlusion_visible: objc.NSUInteger = 2;
const purge_non_volatile: u32 = 0;
const purge_volatile: u32 = 1;
const purge_empty: u32 = 2;
const fmt_rgb565: usize = 0x4c353635;
const fmt_bgra: usize = 0x42475241;
const glass_max_w: usize = 64;
const glass_max_h: usize = 36;
const bayer2 = [4]u16{ 0, 2, 3, 1 };

const lights = [3]struct { x: f32, y: f32, r: f32, g: f32, b: f32 }{
    .{ .x = 28, .y = 22, .r = 0.996, .g = 0.373, .b = 0.341 },
    .{ .x = 48, .y = 22, .r = 0.996, .g = 0.737, .b = 0.180 },
    .{ .x = 68, .y = 22, .r = 0.157, .g = 0.784, .b = 0.251 },
};

pub const Options = struct {
    title: []const u8 = "",
    width: f64 = 800,
    height: f64 = 600,
    min_width: f64 = 200,
    min_height: f64 = 150,
    resizable: bool = true,
    theme: ?ui.Theme = null,
    visible: bool = true,
    content: struct { view: ui.View },
};

pub const Window = struct {
    app: *nanoui.App,
    nswindow: objc.Object,
    delegate: objc.Object,
    surface: ?*Surface = null,
    closed: bool = false,

    pub fn create(app: *nanoui.App, opts: Options) !*Window {
        const pool = objc.Pool.push();
        defer pool.pop();
        const self = try app.gpa.create(Window);
        errdefer app.gpa.destroy(self);
        const wcls = objc.defineClass(.{
            .name = "NanoKeepWindow",
            .superclass = "NSWindow",
            .methods = &.{
                .{ .name = "canBecomeKeyWindow", .imp = &yes, .types = "c@:" },
                .{ .name = "canBecomeMainWindow", .imp = &yes, .types = "c@:" },
            },
        });
        const style: objc.NSUInteger = if (opts.resizable) 8 else 0;
        const rect: objc.CGRect = .{ .size = .{ .width = opts.width, .height = opts.height } };
        const nsw = objc.msg(objc.Object, objc.msg(objc.Object, wcls, "alloc", .{}), "initWithContentRect:styleMask:backing:defer:", .{ rect, style, @as(objc.NSUInteger, 2), objc.NO });
        objc.msg(void, nsw, "setReleasedWhenClosed:", .{objc.NO});
        objc.msg(void, nsw, "setColorSpace:", .{objc.msg(objc.Object, objc.class("NSColorSpace"), "sRGBColorSpace", .{})});
        objc.msg(void, nsw, "setHasShadow:", .{objc.YES});
        objc.msg(void, nsw, "setOpaque:", .{objc.NO});
        objc.msg(void, nsw, "setBackgroundColor:", .{objc.msg(objc.Object, objc.class("NSColor"), "clearColor", .{})});
        objc.msg(void, nsw, "setMovableByWindowBackground:", .{objc.YES});
        objc.msg(void, nsw, "setTitle:", .{objc.nsString(opts.title)});
        objc.msg(void, nsw, "setContentMinSize:", .{objc.CGSize{ .width = opts.min_width, .height = opts.min_height }});
        objc.msg(void, nsw, "center", .{});
        _ = objc.defineClass(.{
            .name = "NanoKeepWindowDelegate",
            .protocols = &.{"NSWindowDelegate"},
            .methods = &.{
                .{ .name = "windowWillClose:", .imp = &windowWillClose, .types = "v@:@" },
                .{ .name = "windowDidChangeOcclusionState:", .imp = &occlusionChanged, .types = "v@:@" },
            },
        });
        const del = objc.new("NanoKeepWindowDelegate");
        objc.setZig(del, self);
        objc.msg(void, nsw, "setDelegate:", .{del});
        self.* = .{ .app = app, .nswindow = nsw, .delegate = del };
        self.surface = try Surface.create(self, opts.content.view, opts.theme);
        if (opts.visible) {
            self.surface.?.frame();
            self.show();
        }
        return self;
    }

    pub fn destroy(self: *Window) void {
        if (!self.closed) {
            self.closed = true;
            objc.msg(void, self.nswindow, "orderOut:", .{@as(?objc.Object, null)});
            self.teardownUi();
            objc.msg(void, self.nswindow, "close", .{});
        }
        objc.release(self.nswindow);
        self.app.gpa.destroy(self);
    }

    fn teardownUi(self: *Window) void {
        if (self.surface) |s| {
            s.destroy();
            self.surface = null;
        }
        objc.setZig(self.delegate, null);
        objc.msg(void, self.nswindow, "setDelegate:", .{@as(?objc.Object, null)});
        objc.autorelease(self.delegate);
    }

    pub fn setAlwaysOnTop(self: *Window, on: bool) void {
        objc.msg(void, self.nswindow, "setLevel:", .{@as(objc.NSInteger, if (on) 3 else 0)});
    }
    pub fn show(self: *Window) void {
        objc.msg(void, self.nswindow, "makeKeyAndOrderFront:", .{@as(?objc.Object, null)});
    }
    pub fn hide(self: *Window) void {
        objc.msg(void, self.nswindow, "orderOut:", .{@as(?objc.Object, null)});
        if (self.surface) |s| s.releaseSurface();
    }
    pub fn isVisible(self: *Window) bool {
        return objc.msg(objc.BOOL, self.nswindow, "isVisible", .{});
    }
    pub fn focus(self: *Window) void {
        objc.msg(void, self.app.nsapp, "activateIgnoringOtherApps:", .{objc.YES});
        self.show();
        objc.msg(void, self.nswindow, "orderFrontRegardless", .{});
        if (self.surface) |s| if (s.pending and s.visible()) s.frame();
    }
    pub fn redraw(self: *Window) void {
        if (self.surface) |s| s.requestFrame();
    }
};

fn windowWillClose(obj: objc.Object, _: objc.SEL, _: objc.Object) callconv(.c) void {
    const w = objc.getZig(Window, obj) orelse return;
    if (w.closed) return;
    w.closed = true;
    w.teardownUi();
    if (w.app.running) w.app.quit();
}
fn occlusionChanged(obj: objc.Object, _: objc.SEL, _: objc.Object) callconv(.c) void {
    const w = objc.getZig(Window, obj) orelse return;
    if (w.surface) |s| s.occlusionChanged();
}
fn noopView(_: *anyopaque, _: *ui.Context) void {}

const ScrollMark = struct { id: u64, offset: f32 };

const GlassTiles = struct {
    key: u64 = 0,
    valid: bool = false,
    tiles: [glass_max_w * glass_max_h][3]u8 = undefined,
};

fn glassKey(under: []const Instance, pw: usize, bg: ui.Color) u64 {
    var h = std.hash.Wyhash.init(pw);
    h.update(std.mem.sliceAsBytes(under));
    h.update(std.mem.asBytes(&bg));
    return h.final();
}

const Shift = struct {
    clip: [4]f32,
    box: [4]usize,
    dy: f32,
    dy_px: isize,
    round: f32,

    fn holds(s: Shift, clip: [4]f32) bool {
        return clip[0] >= s.clip[0] - 0.01 and clip[1] >= s.clip[1] - 0.01 and clip[2] <= s.clip[2] + 0.01 and clip[3] <= s.clip[3] + 0.01;
    }

    fn moved(s: Shift, inst: *const Instance) Instance {
        var out = inst.*;
        out.rect[1] += s.dy;
        if (!std.mem.eql(f32, &inst.clip, &s.clip)) {
            out.clip[1] = @max(s.clip[1], inst.clip[1] + s.dy);
            out.clip[3] = @min(s.clip[3], inst.clip[3] + s.dy);
        }
        return out;
    }

    fn touches(s: Shift, inst: *const Instance) bool {
        const grow: f32 = if (inst.kind == 2) inst.border_width * 3 else 0;
        const x0 = @max(@max(inst.rect[0] - grow, inst.clip[0]), s.clip[0]);
        const y0 = @max(@max(inst.rect[1] - grow, inst.clip[1]), s.clip[1]);
        const x1 = @min(@min(inst.rect[0] + inst.rect[2] + grow, inst.clip[2]), s.clip[2]);
        const y1 = @min(@min(inst.rect[1] + inst.rect[3] + grow, inst.clip[3]), s.clip[3]);
        return x1 > x0 and y1 > y0;
    }

    fn unmovedSafe(s: Shift, inst: *const Instance) bool {
        if (inst.kind != 0 or inst.border_width > 0 or inst.clip_round > 0) return false;
        const inset = inst.radius;
        return inst.rect[0] + inset <= s.clip[0] and inst.rect[1] + inset <= s.clip[1] and inst.rect[0] + inst.rect[2] - inset >= s.clip[2] and inst.rect[1] + inst.rect[3] - inset >= s.clip[3] and
            inst.clip[0] <= s.clip[0] and inst.clip[1] <= s.clip[1] and inst.clip[2] >= s.clip[2] and inst.clip[3] >= s.clip[3];
    }

    fn exposed(s: Shift) [4]usize {
        const n: usize = @abs(s.dy_px);
        return if (s.dy_px < 0) .{ s.box[0], s.box[3] - n, s.box[2], s.box[3] } else .{ s.box[0], s.box[1], s.box[2], s.box[1] + n };
    }

    fn blit(s: Shift, bytes: []u8, stride: usize, bpp: usize) void {
        const n: usize = @abs(s.dy_px);
        const x0 = s.box[0] * bpp;
        const x1 = s.box[2] * bpp;
        if (s.dy_px < 0) {
            for (s.box[1]..s.box[3] - n) |y| @memcpy(bytes[y * stride + x0 .. y * stride + x1], bytes[(y + n) * stride + x0 .. (y + n) * stride + x1]);
        } else {
            var y = s.box[3] - n;
            while (y > s.box[1]) {
                y -= 1;
                @memcpy(bytes[(y + n) * stride + x0 .. (y + n) * stride + x1], bytes[y * stride + x0 .. y * stride + x1]);
            }
        }
    }
};

const DirtySet = struct {
    rects: [8][4]usize = undefined,
    n: usize = 0,

    const waste_px = 4096;

    fn add(s: *DirtySet, r: [4]usize) void {
        if (r[0] >= r[2] or r[1] >= r[3]) return;
        var cur = r;
        var i: usize = 0;
        while (i < s.n) {
            const o = s.rects[i];
            if (area(unite(o, cur)) <= area(o) + area(cur) + waste_px) {
                cur = unite(cur, o);
                s.n -= 1;
                s.rects[i] = s.rects[s.n];
                i = 0;
                continue;
            }
            i += 1;
        }
        if (s.n == s.rects.len) {
            var best: usize = 0;
            var best_growth: usize = std.math.maxInt(usize);
            for (s.rects[0..s.n], 0..) |o, k| {
                const growth = area(unite(o, cur)) - area(o);
                if (growth < best_growth) {
                    best = k;
                    best_growth = growth;
                }
            }
            const merged = unite(s.rects[best], cur);
            s.n -= 1;
            s.rects[best] = s.rects[s.n];
            s.add(merged);
            return;
        }
        s.rects[s.n] = cur;
        s.n += 1;
    }

    fn unite(x: [4]usize, y: [4]usize) [4]usize {
        return .{ @min(x[0], y[0]), @min(x[1], y[1]), @max(x[2], y[2]), @max(x[3], y[3]) };
    }

    fn area(x: [4]usize) usize {
        return (x[2] - x[0]) * (x[3] - x[1]);
    }
};

const MissingIcon = struct { rect: [4]f32, clip: [4]f32, clip_round: f32, color: [4]f32, name_hash: u64, name: []const u8 };

pub const Surface = struct {
    gpa: std.mem.Allocator,
    window: *Window,
    nsview: objc.Object,
    layer: objc.Object,
    tracking: ?objc.Object = null,
    tester: ui.Tester,
    view: ui.View,
    theme_override: ?ui.Theme,
    size: ui.Size = .{},
    scale: f32 = 2,
    is_rgb565: bool = false,
    iosurface: ?*anyopaque = null,
    surf_w: usize = 0,
    surf_h: usize = 0,
    text_dormant: bool = false,
    prev_instances: std.ArrayList(Instance) = .empty,
    prev_icons: std.ArrayList(MissingIcon) = .empty,
    cur_icons: std.ArrayList(MissingIcon) = .empty,
    prev_tex_hashes: [16]u64 = @splat(0),
    prev_scroll: [16]ScrollMark = undefined,
    prev_scroll_n: usize = 0,
    prev_tex_len: usize = 0,
    pasted: std.ArrayList(u8) = .empty,
    ops: std.ArrayList(ui.TextOp) = .empty,
    op_arena: std.heap.ArenaAllocator,
    collecting: bool = false,
    cursor: ui.Cursor = .arrow,
    pending: bool = false,
    resting: bool = true,
    wakes: u64 = 0,
    tick_scheduled: bool = false,
    rest_scheduled: bool = false,
    dead: bool = false,
    has_pixels: bool = false,
    last_drawn: f64 = 0,
    last_frame: f64 = 0,
    start_time: f64 = 0,
    last_dark: bool = false,
    reduced_motion: bool = false,
    last_atlas_gen: u64 = 0,
    last_atlas_size: u32 = 0,
    last_atlas_fill: u64 = 0,
    last_atlas_glyphs: usize = 0,
    glass_cache: [4]GlassTiles = @splat(.{}),
    glass_next: usize = 0,

    pub fn create(window: *Window, view: ui.View, theme_override: ?ui.Theme) !*Surface {
        const gpa = window.app.gpa;
        const self = try gpa.create(Surface);
        errdefer gpa.destroy(self);
        const cls = objc.defineClass(.{
            .name = "NanoKeepSurfaceView",
            .superclass = "NSView",
            .protocols = &.{"NSTextInputClient"},
            .methods = &view_methods,
        });
        const nsview = objc.msg(objc.Object, objc.msg(objc.Object, cls, "alloc", .{}), "initWithFrame:", .{objc.CGRect{}});
        const layer = objc.new("CALayer");
        objc.msg(void, layer, "setOpaque:", .{objc.YES});
        objc.msg(void, layer, "setCornerRadius:", .{@as(f64, 12.0)});
        objc.msg(void, layer, "setMasksToBounds:", .{objc.YES});
        objc.msg(void, nsview, "setLayer:", .{layer});
        objc.msg(void, nsview, "setWantsLayer:", .{objc.YES});
        objc.msg(void, window.nswindow, "setContentView:", .{nsview});
        objc.msg(void, window.nswindow, "setAcceptsMouseMovedEvents:", .{objc.YES});
        _ = objc.msg(objc.BOOL, window.nswindow, "makeFirstResponder:", .{nsview});
        objc.release(layer);

        self.* = .{
            .gpa = gpa,
            .window = window,
            .nsview = nsview,
            .layer = objc.msg(objc.Object, nsview, "layer", .{}),
            .tester = undefined,
            .view = view,
            .theme_override = theme_override,
            .op_arena = .init(gpa),
            .start_time = CACurrentMediaTime(),
        };
        self.refreshDisplayPrefs();
        try self.tester.init(gpa, .{ .ptr = self, .build = noopView }, .{ .width = 800, .height = 600, .scale = 2, .theme = self.resolveTheme() });
        self.seedFonts();
        self.tester.view = view;
        self.tester.ctx.clipboard = .{};
        objc.setZig(nsview, self);
        self.updateGeometry();
        return self;
    }

    fn seedFonts(self: *Surface) void {
        self.tester.text.db.scanned = true;
        self.tester.text.db.addFile("/System/Library/Fonts/Supplemental/Arial.ttf");
        self.tester.text.db.addFile("/System/Library/Fonts/SFNSMono.ttf");
        if (self.tester.text.db.match(null, 400, false, true) == null) {
            self.tester.text.db.addFile("/System/Library/Fonts/Supplemental/Courier New.ttf");
        }
    }

    fn refreshDisplayPrefs(self: *Surface) void {
        const dark = nanoui.isDark();
        if (dark != self.last_dark) {
            self.last_dark = dark;
            self.has_pixels = false;
        }
        const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
        self.reduced_motion = objc.msg(objc.BOOL, ws, "accessibilityDisplayShouldReduceMotion", .{});
    }

    pub fn ctx(self: *Surface) *ui.Context {
        return &self.tester.ctx;
    }

    pub fn destroy(self: *Surface) void {
        objc.setZig(self.nsview, null);
        if (self.tracking) |tr| {
            objc.msg(void, self.nsview, "removeTrackingArea:", .{tr});
            objc.release(tr);
            self.tracking = null;
        }
        self.releaseSurface();
        objc.release(self.nsview);
        self.prev_instances.deinit(self.gpa);
        self.prev_icons.deinit(self.gpa);
        self.cur_icons.deinit(self.gpa);
        self.pasted.deinit(self.gpa);
        self.ops.deinit(self.gpa);
        self.op_arena.deinit();
        self.tester.deinit();
        self.dead = true;
        if (!self.tick_scheduled and !self.rest_scheduled) self.gpa.destroy(self);
    }

    fn resolveTheme(self: *Surface) ui.Theme {
        return self.theme_override orelse if (self.last_dark) ui.Theme.dark_theme else ui.Theme.light;
    }

    fn updateGeometry(self: *Surface) void {
        const b = objc.msg(objc.CGRect, self.nsview, "bounds", .{});
        self.size = .{ .w = @max(1, @as(f32, @floatCast(b.size.width))), .h = @max(1, @as(f32, @floatCast(b.size.height))) };
        self.scale = @max(1, @as(f32, @floatCast(objc.msg(f64, self.window.nswindow, "backingScaleFactor", .{}))));
        objc.msg(void, self.layer, "setContentsScale:", .{@as(f64, self.scale)});
        self.refreshDisplayPrefs();
        self.has_pixels = false;
    }

    fn visible(self: *Surface) bool {
        return self.window.isVisible() and (objc.msg(objc.NSUInteger, self.window.nswindow, "occlusionState", .{}) & occlusion_visible != 0);
    }

    fn compactUi(self: *Surface, drop_all: bool) void {
        _ = self.tester.ctx.arena.reset(.free_all);
        self.tester.instances.clearAndFree(self.gpa);
        self.tester.ctx.next_hits.clearAndFree(self.gpa);
        self.tester.ctx.textures.clearAndFree(self.gpa);
        self.cur_icons.clearAndFree(self.gpa);
        self.pasted.clearAndFree(self.gpa);
        self.ops.clearAndFree(self.gpa);
        _ = self.op_arena.reset(.free_all);
        self.tester.text.atlas.scratch.clearAndFree(self.gpa);
        if (drop_all) {
            self.tester.ctx.nodes.clearAndFree(self.gpa);
            self.tester.ctx.rects.clearAndFree(self.gpa);
            self.tester.ctx.hits.clearAndFree(self.gpa);
            self.prev_instances.clearAndFree(self.gpa);
            self.prev_icons.clearAndFree(self.gpa);
            if (!self.text_dormant) {
                self.tester.text.deinit();
                self.tester.text.* = .{
                    .gpa = self.gpa,
                    .db = .init(self.gpa, std.Io.Threaded.global_single_threaded.io()),
                    .atlas = .{ .gpa = self.gpa, .pixels = &.{}, .native_pixels = &.{}, .size = 0 },
                    .images = .{ .gpa = self.gpa },
                };
                self.text_dormant = true;
            }
            self.last_atlas_gen = 0;
            self.has_pixels = false;
        } else if (self.prev_instances.capacity > 512) {
            self.prev_instances.shrinkAndFree(self.gpa, @min(self.prev_instances.items.len, 512));
        }
        _ = malloc_zone_pressure_relief(null, 0);
    }

    fn destroyIosurface(self: *Surface) void {
        if (self.iosurface) |surf| {
            const tx = objc.class("CATransaction");
            objc.msg(void, tx, "begin", .{});
            objc.msg(void, tx, "setDisableActions:", .{objc.YES});
            objc.msg(void, self.layer, "setContents:", .{@as(?objc.Object, null)});
            objc.msg(void, tx, "commit", .{});
            _ = IOSurfaceSetPurgeable(surf, purge_empty, null);
            CFRelease(surf);
            self.iosurface = null;
        }
        self.surf_w = 0;
        self.surf_h = 0;
        self.has_pixels = false;
    }

    fn releaseSurface(self: *Surface) void {
        self.destroyIosurface();
        self.prev_tex_len = 0;
        self.compactUi(true);
        self.resting = true;
    }

    fn makeIOSurface(pw: usize, ph: usize, bpp: usize, fmt: usize) ?*anyopaque {
        assert(pw > 0 and ph > 0);
        assert(bpp == 2 or bpp == 4);
        const dict = objc.new("NSMutableDictionary");
        defer objc.release(dict);
        const put = struct {
            fn f(d: objc.Object, k: CFRef, v: usize) void {
                const n = objc.msg(objc.Object, objc.class("NSNumber"), "numberWithUnsignedLongLong:", .{@as(u64, @intCast(v))});
                objc.msg(void, d, "setObject:forKey:", .{ n, @as(objc.Object, @ptrCast(k)) });
            }
        }.f;
        put(dict, kIOSurfaceWidth, pw);
        put(dict, kIOSurfaceHeight, ph);
        put(dict, kIOSurfaceBytesPerRow, std.mem.alignForward(usize, pw * bpp, 64));
        put(dict, kIOSurfaceBytesPerElement, bpp);
        put(dict, kIOSurfacePixelFormat, fmt);
        return IOSurfaceCreate(dict);
    }

    fn ensureSurface(self: *Surface, pw: usize, ph: usize) ?*anyopaque {
        if (self.iosurface != null and self.surf_w == pw and self.surf_h == ph) {
            var old: u32 = 0;
            _ = IOSurfaceSetPurgeable(self.iosurface.?, purge_non_volatile, &old);
            if (old == purge_empty) self.has_pixels = false;
            return self.iosurface;
        }
        self.destroyIosurface();
        var is565 = true;
        var surf = makeIOSurface(pw, ph, 2, fmt_rgb565);
        if (surf == null) {
            is565 = false;
            surf = makeIOSurface(pw, ph, 4, fmt_bgra);
        }
        self.iosurface = surf orelse return null;
        self.surf_w = pw;
        self.surf_h = ph;
        self.is_rgb565 = is565;
        self.has_pixels = false;
        return self.iosurface;
    }

    pub fn occlusionChanged(self: *Surface) void {
        if (!self.visible()) {
            self.pending = true;
            self.releaseSurface();
            return;
        }
        if (self.pending) self.frame();
    }

    pub fn requestFrame(self: *Surface) void {
        if (!self.tick_scheduled and !self.dead) {
            self.tick_scheduled = true;
            objc.dispatchMain(self, tickCb);
        }
    }
    fn scheduleFrameAfter(self: *Surface, secs: f64) void {
        if (!self.tick_scheduled and !self.dead) {
            self.tick_scheduled = true;
            objc.dispatchAfter(@intFromFloat(@max(0.008, secs) * std.time.ns_per_s), self, tickCb);
        }
    }
    fn tickCb(ptr: ?*anyopaque) callconv(.c) void {
        const self: *Surface = @ptrCast(@alignCast(ptr));
        self.tick_scheduled = false;
        if (self.dead) {
            if (!self.rest_scheduled) self.gpa.destroy(self);
            return;
        }
        self.frame();
    }
    fn scheduleRest(self: *Surface, secs: f64) void {
        if (!self.rest_scheduled and !self.dead) {
            self.rest_scheduled = true;
            objc.dispatchAfter(@intFromFloat(@max(0.01, secs) * std.time.ns_per_s), self, restCb);
        }
    }
    fn restCb(ptr: ?*anyopaque) callconv(.c) void {
        const self: *Surface = @ptrCast(@alignCast(ptr));
        self.rest_scheduled = false;
        if (self.dead) {
            if (!self.tick_scheduled) self.gpa.destroy(self);
            return;
        }
        const idle = CACurrentMediaTime() - self.last_drawn;
        if (idle >= rest_after) self.rest() else self.scheduleRest(rest_after - idle);
    }

    fn rest(self: *Surface) void {
        if (self.iosurface) |surf| _ = IOSurfaceSetPurgeable(surf, purge_volatile, null);
        self.compactUi(false);
        self.resting = true;
    }

    pub fn frame(self: *Surface) void {
        if (self.dead) return;
        if (self.tester.ctx.frame > 0 and !self.visible()) {
            self.pending = true;
            self.releaseSurface();
            return;
        }
        if (self.resting) self.refreshDisplayPrefs();
        if (self.text_dormant) {
            self.tester.text.deinit();
            self.tester.text.* = .init(self.gpa);
            self.seedFonts();
            self.tester.text.setScale(self.scale);
            self.text_dormant = false;
            self.last_atlas_gen = 0;
            self.has_pixels = false;
        }
        self.pending = false;
        self.resting = false;
        self.wakes += 1;
        const pool = objc.Pool.push();
        defer pool.pop();

        const now = CACurrentMediaTime();
        const dt: f32 = if (self.last_frame > 0) @floatCast(@min(now - self.last_frame, 0.1)) else 1.0 / 60.0;
        self.last_frame = now;
        const c = &self.tester.ctx;
        const old_hot = c.hot;
        c.reduced_motion = self.reduced_motion;
        self.tester.dt = dt;
        self.tester.time = now - self.start_time;
        self.tester.size = self.size;
        self.tester.scale = self.scale;
        self.tester.theme = self.resolveTheme();
        self.tester.frame();

        self.collectMissingIcons();
        const pw: usize = @intFromFloat(@max(1, @ceil(self.size.w * self.scale)));
        const ph: usize = @intFromFloat(@max(1, @ceil(self.size.h * self.scale)));
        if (self.ensureSurface(pw, ph)) |surf| {
            const plan = self.computeDirty(pw, ph);
            const dirty_set = plan.set;
            if (dirty_set.n > 0) {
                const stride = IOSurfaceGetBytesPerRow(surf);
                const bytes = IOSurfaceGetBaseAddress(surf)[0 .. ph * stride];
                _ = IOSurfaceLock(surf, 0, null);
                if (plan.shift) |s| s.blit(bytes, stride, if (self.is_rgb565) 2 else 4);
                for (dirty_set.rects[0..dirty_set.n]) |dirty| {
                    if (self.is_rgb565) self.rasterDirty(true, bytes, pw, ph, stride, dirty) else self.rasterDirty(false, bytes, pw, ph, stride, dirty);
                }
                _ = IOSurfaceUnlock(surf, 0, null);
                const tx = objc.class("CATransaction");
                objc.msg(void, tx, "begin", .{});
                objc.msg(void, tx, "setDisableActions:", .{objc.YES});
                objc.msg(void, self.layer, "setContents:", .{@as(?objc.Object, null)});
                objc.msg(void, self.layer, "setContents:", .{@as(?objc.Object, @ptrCast(surf))});
                objc.msg(void, tx, "commit", .{});
                self.has_pixels = true;
                self.syncPrevState();
            }
        }
        self.last_drawn = CACurrentMediaTime();
        self.last_atlas_gen = self.tester.text.atlas.generation;
        self.last_atlas_size = self.tester.text.atlas.size;
        self.last_atlas_fill = atlasFill(&self.tester.text.atlas);
        self.last_atlas_glyphs = self.tester.text.atlas.sprites.count() + self.tester.text.atlas.symbols.count();
        self.updateCursor();
        self.scheduleRest(rest_after);
        if (c.animating or c.hot != old_hot) self.scheduleFrameAfter(0.016) else if (c.frame_in) |d| self.scheduleFrameAfter(@floatCast(d)) else self.last_frame = 0;
    }

    fn collectMissingIcons(self: *Surface) void {
        self.cur_icons.clearRetainingCapacity();
        const c = &self.tester.ctx;
        for (c.nodes.items) |*n| switch (n.content) {
            .icon => |ic| {
                if (self.tester.text.atlas.symbol(ic.name, ic.size, @backingInt(ic.weight)) != null) continue;
                var clip: [4]f32 = .{ -1e6, -1e6, 1e6, 1e6 };
                var clip_round: f32 = 0;
                var p = n.parent;
                while (p != 0 and p < c.nodes.items.len) {
                    const pn = &c.nodes.items[p];
                    if (pn.style.clip or pn.style.scroll) {
                        clip = .{ @max(clip[0], pn.rect.x), @max(clip[1], pn.rect.y), @min(clip[2], pn.rect.x + pn.rect.w), @min(clip[3], pn.rect.y + pn.rect.h) };
                        if (pn.style.radius > 0 and clip_round <= 0) clip_round = pn.style.radius + 4096.0 * 15.0;
                    }
                    p = pn.parent;
                }
                self.cur_icons.append(self.gpa, .{ .rect = .{ n.rect.x, n.rect.y, n.rect.w, n.rect.h }, .clip = clip, .clip_round = clip_round, .color = .{ ic.color.r, ic.color.g, ic.color.b, ic.color.a * n.style.opacity }, .name_hash = std.hash.Wyhash.hash(0, ic.name), .name = ic.name }) catch break;
            },
            else => {},
        };
    }

    fn syncPrevState(self: *Surface) void {
        self.prev_instances.clearRetainingCapacity();
        self.prev_instances.appendSlice(self.gpa, self.tester.instances.items) catch {};
        self.prev_icons.clearRetainingCapacity();
        self.prev_icons.appendSlice(self.gpa, self.cur_icons.items) catch {};
        const texs = self.tester.ctx.textures.items;
        self.prev_tex_len = @min(texs.len, 16);
        for (0..self.prev_tex_len) |i| self.prev_tex_hashes[i] = std.hash.Wyhash.hash(0, texs[i].bgra);
        self.prev_scroll_n = 0;
        var it = self.tester.ctx.scroll.iterator();
        while (it.next()) |e| {
            if (self.prev_scroll_n == self.prev_scroll.len) break;
            self.prev_scroll[self.prev_scroll_n] = .{ .id = e.key_ptr.*, .offset = e.value_ptr.* };
            self.prev_scroll_n += 1;
        }
    }

    fn findShift(self: *Surface, pw: usize, ph: usize) ?Shift {
        const c = &self.tester.ctx;
        var moved: ?ScrollMark = null;
        var it = c.scroll.iterator();
        while (it.next()) |e| {
            const old = for (self.prev_scroll[0..self.prev_scroll_n]) |m| {
                if (m.id == e.key_ptr.*) break m.offset;
            } else 0;
            if (old == e.value_ptr.*) continue;
            if (moved != null) return null;
            moved = .{ .id = e.key_ptr.*, .offset = old - e.value_ptr.* };
        }
        const m = moved orelse return null;
        const dy_px_f = m.offset * self.scale;
        if (@abs(dy_px_f - @round(dy_px_f)) > 0.001) return null;
        for (c.nodes.items) |*n| {
            if (n.id != m.id or !n.style.scroll) continue;
            var clip: [4]f32 = .{ n.rect.x, n.rect.y, n.rect.x + n.rect.w, n.rect.y + n.rect.h };
            var round = n.style.radius;
            var p = n.parent;
            while (p != 0 and p < c.nodes.items.len) {
                const pn = &c.nodes.items[p];
                if (pn.style.clip or pn.style.scroll) {
                    clip = .{ @max(clip[0], pn.rect.x), @max(clip[1], pn.rect.y), @min(clip[2], pn.rect.x + pn.rect.w), @min(clip[3], pn.rect.y + pn.rect.h) };
                    round = @max(round, pn.style.radius);
                }
                p = pn.parent;
            }
            const box = [4]usize{ clampPix(@ceil(clip[0] * self.scale), pw), clampPix(@ceil(clip[1] * self.scale), ph), clampPix(@floor(clip[2] * self.scale), pw), clampPix(@floor(clip[3] * self.scale), ph) };
            const dy_px: isize = @intFromFloat(@round(dy_px_f));
            if (box[0] >= box[2] or box[1] >= box[3] or @abs(dy_px) >= box[3] - box[1]) return null;
            return .{ .clip = clip, .box = box, .dy = m.offset, .dy_px = dy_px, .round = round };
        }
        return null;
    }

    const DirtyPlan = struct { set: DirtySet = .{}, shift: ?Shift = null };

    fn computeDirty(self: *Surface, pw: usize, ph: usize) DirtyPlan {
        var plan: DirtyPlan = .{};
        const d = &plan.set;
        if (!self.has_pixels or self.surf_w != pw or self.surf_h != ph or !self.atlasOnlyGrew() or self.tester.ctx.textures.items.len > 16) {
            d.add(.{ 0, 0, pw, ph });
            return plan;
        }
        const a = self.prev_instances.items;
        const b = self.tester.instances.items;
        const texs = self.tester.ctx.textures.items;
        var tex_dirty: [16]bool = @splat(true);
        for (0..@min(self.prev_tex_len, texs.len)) |i| tex_dirty[i] = std.hash.Wyhash.hash(0, texs[i].bgra) != self.prev_tex_hashes[i];
        const sh = self.findShift(pw, ph);
        plan.shift = sh;
        const scale = self.scale;
        var long_searches: usize = if (sh != null) 16 else 0;

        var ai: usize = 0;
        var bj: usize = 0;
        while (ai < a.len and bj < b.len) {
            if (matches(sh, &a[ai], &b[bj])) {
                if (b[bj].kind == 5) {
                    const slot: usize = @intFromFloat(@max(0, b[bj].border_width));
                    if (slot < 16 and tex_dirty[slot]) expandDirty(d, &b[bj], scale, pw, ph);
                }
                if (sh) |s| if (!s.holds(b[bj].clip) and s.touches(&b[bj]) and !s.unmovedSafe(&b[bj])) dirtyInBox(d, &b[bj], s.box, scale, pw, ph);
                ai += 1;
                bj += 1;
                continue;
            }
            var reach: usize = 4;
            if (long_searches > 0) {
                long_searches -= 1;
                reach = 640;
            }
            const skip = realign(sh, a, b, ai, bj, reach);
            if (skip.a == 0 and skip.b == 0) {
                dirtyOld(d, sh, &a[ai], scale, pw, ph);
                expandDirty(d, &b[bj], scale, pw, ph);
                ai += 1;
                bj += 1;
                continue;
            }
            for (a[ai .. ai + skip.a]) |*inst| dirtyOld(d, sh, inst, scale, pw, ph);
            for (b[bj .. bj + skip.b]) |*inst| expandDirty(d, inst, scale, pw, ph);
            ai += skip.a;
            bj += skip.b;
        }
        for (a[ai..]) |*inst| dirtyOld(d, sh, inst, scale, pw, ph);
        for (b[bj..]) |*inst| expandDirty(d, inst, scale, pw, ph);
        if (sh) |s| {
            d.add(s.exposed());
            if (s.round > 0) {
                const band: usize = @intFromFloat(@ceil(s.round * scale) + 2);
                d.add(.{ s.box[0], s.box[1], s.box[2], @min(s.box[3], s.box[1] + band) });
                d.add(.{ s.box[0], s.box[3] -| band, s.box[2], s.box[3] });
            }
        }

        const ia = self.prev_icons.items;
        const ib = self.cur_icons.items;
        const icom = @min(ia.len, ib.len);
        for (0..icom) |i| {
            if ((sh != null and sh.?.holds(ia[i].clip)) or ia[i].name_hash != ib[i].name_hash or !std.mem.eql(f32, &ia[i].rect, &ib[i].rect) or !std.mem.eql(f32, &ia[i].clip, &ib[i].clip) or !std.mem.eql(f32, &ia[i].color, &ib[i].color)) {
                expandRect(d, ia[i].rect, ia[i].clip, scale, pw, ph);
                expandRect(d, ib[i].rect, ib[i].clip, scale, pw, ph);
            }
        }
        for (ia[icom..]) |ic| expandRect(d, ic.rect, ic.clip, scale, pw, ph);
        for (ib[icom..]) |ic| expandRect(d, ic.rect, ic.clip, scale, pw, ph);
        if (sh) |s| for (ia) |ic| if (s.holds(ic.clip)) expandRect(d, .{ ic.rect[0], ic.rect[1] + s.dy, ic.rect[2], ic.rect[3] }, s.clip, scale, pw, ph);
        for (b, 0..) |*inst, gi| if (inst.kind == 4) {
            const ibox = instBounds(inst, scale, pw, ph) orelse continue;
            const key = glassKey(b[0 .. gi + 1], pw, self.tester.theme.background);
            const cached = for (self.glass_cache) |g| {
                if (g.valid and g.key == key) break true;
            } else false;
            if (!cached) d.add(ibox);
        };
        return plan;
    }

    pub fn stalePixels(self: *Surface) !usize {
        const surf = self.iosurface orelse return 0;
        if (!self.has_pixels) return 0;
        const pw = self.surf_w;
        const ph = self.surf_h;
        const stride = IOSurfaceGetBytesPerRow(surf);
        const fresh = try self.gpa.alloc(u8, ph * stride);
        defer self.gpa.free(fresh);
        @memset(fresh, 0);
        if (self.is_rgb565) self.rasterDirty(true, fresh, pw, ph, stride, .{ 0, 0, pw, ph }) else self.rasterDirty(false, fresh, pw, ph, stride, .{ 0, 0, pw, ph });
        _ = IOSurfaceLock(surf, 1, null);
        defer _ = IOSurfaceUnlock(surf, 1, null);
        const shown = IOSurfaceGetBaseAddress(surf)[0 .. ph * stride];
        const bpp: usize = if (self.is_rgb565) 2 else 4;
        var stale: usize = 0;
        for (0..ph) |y| for (0..pw) |x| {
            const at = y * stride + x * bpp;
            if (!std.mem.eql(u8, shown[at..][0..bpp], fresh[at..][0..bpp])) stale += 1;
        };
        return stale;
    }

    fn atlasOnlyGrew(self: *Surface) bool {
        const atlas = &self.tester.text.atlas;
        if (atlas.generation == self.last_atlas_gen) return true;
        if (self.last_atlas_gen == 0 or atlas.size != self.last_atlas_size) return false;
        return atlasFill(atlas) >= self.last_atlas_fill and atlas.sprites.count() + atlas.symbols.count() >= self.last_atlas_glyphs;
    }

    fn atlasFill(atlas: anytype) u64 {
        return (@as(u64, atlas.shelf_y) << 32) | atlas.shelf_x;
    }

    fn matches(sh: ?Shift, x: *const Instance, y: *const Instance) bool {
        if (sh) |s| if (s.holds(x.clip)) {
            const moved = s.moved(x);
            return sameInstance(&moved, y);
        };
        return sameInstance(x, y);
    }

    fn dirtyOld(d: *DirtySet, sh: ?Shift, inst: *const Instance, scale: f32, pw: usize, ph: usize) void {
        if (sh) |s| if (s.holds(inst.clip)) {
            const moved = s.moved(inst);
            expandDirty(d, &moved, scale, pw, ph);
            return;
        };
        expandDirty(d, inst, scale, pw, ph);
    }

    fn dirtyInBox(d: *DirtySet, inst: *const Instance, box: [4]usize, scale: f32, pw: usize, ph: usize) void {
        const ib = instBounds(inst, scale, pw, ph) orelse return;
        d.add(.{ @max(ib[0], box[0]), @max(ib[1], box[1]), @min(ib[2], box[2]), @min(ib[3], box[3]) });
    }

    fn sameInstance(x: *const Instance, y: *const Instance) bool {
        if (!std.mem.eql(u8, std.mem.asBytes(&x.rect), std.mem.asBytes(&y.rect))) return false;
        if (std.mem.eql(u8, std.mem.asBytes(x), std.mem.asBytes(y))) return true;
        if (!sameColor(x.color, y.color) or !sameColor(x.border_color, y.border_color)) return false;
        var xs = x.*;
        var ys = y.*;
        xs.color = @splat(0);
        ys.color = @splat(0);
        xs.border_color = @splat(0);
        ys.border_color = @splat(0);
        return std.mem.eql(u8, std.mem.asBytes(&xs), std.mem.asBytes(&ys));
    }

    fn sameColor(x: [4]f32, y: [4]f32) bool {
        if (unit8(x[3]) != unit8(y[3])) return false;
        inline for (0..3) |k| if (unit8(x[k] * x[3]) != unit8(y[k] * y[3])) return false;
        return true;
    }

    fn realign(sh: ?Shift, a: []const Instance, b: []const Instance, i: usize, j: usize, reach: usize) struct { a: usize, b: usize } {
        for (1..reach + 1) |k| {
            if (i + k >= a.len and j + k >= b.len) break;
            if (i + k < a.len and matches(sh, &a[i + k], &b[j])) return .{ .a = k, .b = 0 };
            if (j + k < b.len and matches(sh, &a[i], &b[j + k])) return .{ .a = 0, .b = k };
        }
        return .{ .a = 0, .b = 0 };
    }

    fn expandRect(d: *DirtySet, rect: [4]f32, clip: [4]f32, scale: f32, pw: usize, ph: usize) void {
        const x0 = @max(rect[0] - 2, clip[0]);
        const y0 = @max(rect[1] - 2, clip[1]);
        const x1 = @min(rect[0] + rect[2] + 2, clip[2]);
        const y1 = @min(rect[1] + rect[3] + 2, clip[3]);
        if (x1 > x0 and y1 > y0) d.add(.{ clampPix(@floor(x0 * scale), pw), clampPix(@floor(y0 * scale), ph), clampPix(@ceil(x1 * scale), pw), clampPix(@ceil(y1 * scale), ph) });
    }
    fn expandDirty(d: *DirtySet, inst: *const Instance, scale: f32, pw: usize, ph: usize) void {
        d.add(instBounds(inst, scale, pw, ph) orelse return);
    }
    fn instBounds(inst: *const Instance, scale: f32, pw: usize, ph: usize) ?[4]usize {
        const grow: f32 = if (inst.kind == 2) inst.border_width * 3 else 1;
        const x0 = clampPix(@floor(@max(inst.rect[0] - grow, inst.clip[0]) * scale), pw);
        const y0 = clampPix(@floor(@max(inst.rect[1] - grow, inst.clip[1]) * scale), ph);
        const x1 = clampPix(@ceil(@min(inst.rect[0] + inst.rect[2] + grow, inst.clip[2]) * scale), pw);
        const y1 = clampPix(@ceil(@min(inst.rect[1] + inst.rect[3] + grow, inst.clip[3]) * scale), ph);
        return if (x1 > x0 and y1 > y0) .{ x0, y0, x1, y1 } else null;
    }
    fn clampPix(v: f32, limit: usize) usize {
        if (v <= 0) return 0;
        const fl: f32 = @floatFromInt(limit);
        return if (v >= fl) limit else @intFromFloat(v);
    }

    fn opaqueHole(inst: *const Instance, scale: f32, pw: usize, ph: usize) ?[4]usize {
        if (inst.kind != 0 or inst.color[3] < 0.999 or inst.clip_round > 0) return null;
        const border = if (inst.border_width > 0 and inst.border_color[3] > 0) inst.border_width else 0;
        const r = @min(inst.radius, @min(inst.rect[2] * 0.5, inst.rect[3] * 0.5));
        const pad = if (r > 0.01 or border > 0) @max(r, 0) + border + 1 else 0;
        const x0 = @max(clampPix(@ceil(@max(inst.rect[0] + pad, inst.clip[0]) * scale), pw), 0);
        const y0 = @max(clampPix(@ceil(@max(inst.rect[1] + pad, inst.clip[1]) * scale), ph), 0);
        const x1 = clampPix(@floor(@min(inst.rect[0] + inst.rect[2] - pad, inst.clip[2]) * scale), pw);
        const y1 = clampPix(@floor(@min(inst.rect[1] + inst.rect[3] - pad, inst.clip[3]) * scale), ph);
        return if (x0 < x1 and y0 < y1) .{ x0, y0, x1, y1 } else null;
    }

    fn rasterDirty(self: *Surface, comptime is16: bool, bytes: []u8, pw: usize, ph: usize, stride: usize, dirty: [4]usize) void {
        const scale = self.scale;
        const items = self.tester.instances.items;
        var start_idx: usize = 0;
        var bg = self.tester.theme.background;
        var i = items.len;
        while (i > 0) {
            i -= 1;
            const hole = opaqueHole(&items[i], scale, pw, ph) orelse continue;
            if (hole[0] <= dirty[0] and hole[1] <= dirty[1] and hole[2] >= dirty[2] and hole[3] >= dirty[3]) {
                bg = .{ .r = items[i].color[0], .g = items[i].color[1], .b = items[i].color[2], .a = 1 };
                start_idx = i + 1;
                break;
            }
        }
        const bgr = unit8(bg.r);
        const bgg = unit8(bg.g);
        const bgb = unit8(bg.b);
        var covers: [32]*const Instance = undefined;
        var n_covers: usize = 0;
        var glass: [8][4]f32 = undefined;
        var n_glass: usize = 0;
        for (items[start_idx..]) |*inst| {
            if (inst.kind == 4) {
                if (n_glass == glass.len) break;
                glass[n_glass] = inst.rect;
                n_glass += 1;
                continue;
            }
            if (inst.kind != 0 or inst.color[3] < 0.999 or inst.clip_round > 0) continue;
            if (inst.rect[2] * inst.rect[3] * scale * scale < 4096) continue;
            const ib = instBounds(inst, scale, pw, ph) orelse continue;
            if (ib[0] >= dirty[2] or ib[2] <= dirty[0] or ib[1] >= dirty[3] or ib[3] <= dirty[1]) continue;
            const under_glass = for (glass[0..n_glass]) |g| {
                if (g[0] < inst.rect[0] + inst.rect[2] and inst.rect[0] < g[0] + g[2] and g[1] < inst.rect[1] + inst.rect[3] and inst.rect[1] < g[1] + g[3]) break true;
            } else false;
            if (under_glass) continue;
            covers[n_covers] = inst;
            n_covers += 1;
            if (n_covers == covers.len) break;
        }
        const inv = 1 / scale;
        for (dirty[1]..dirty[3]) |y| {
            const wy = (@as(f32, @floatFromInt(y)) + 0.5) * inv;
            var spans: [32][2]usize = undefined;
            var n_spans: usize = 0;
            for (covers[0..n_covers]) |c| {
                if (wy < c.rect[1] or wy > c.rect[1] + c.rect[3]) continue;
                const s = opaqueSpan(c, wy, scale) orelse continue;
                const s0 = @max(s[0], dirty[0]);
                const s1 = @min(s[1], dirty[2]);
                if (s0 >= s1) continue;
                var at = n_spans;
                while (at > 0 and spans[at - 1][0] > s0) : (at -= 1) spans[at] = spans[at - 1];
                spans[at] = .{ s0, s1 };
                n_spans += 1;
            }
            var x = dirty[0];
            for (spans[0..n_spans]) |s| {
                if (s[0] > x) writeSolid(is16, bytes, stride, y, x, s[0], bgr, bgg, bgb);
                x = @max(x, s[1]);
            }
            writeSolid(is16, bytes, stride, y, x, dirty[2], bgr, bgg, bgb);
        }

        const atlas = &self.tester.text.atlas;
        const texs = self.tester.ctx.textures.items;
        for (items[start_idx..], start_idx..) |*inst, idx| {
            const ib = instBounds(inst, scale, pw, ph) orelse continue;
            const b = [4]usize{ @max(ib[0], dirty[0]), @max(ib[1], dirty[1]), @min(ib[2], dirty[2]), @min(ib[3], dirty[3]) };
            if (b[0] >= b[2] or b[1] >= b[3]) continue;
            if (inst.kind == 0) {
                drawQuad(is16, bytes, stride, inst, scale, b);
            } else if (inst.kind == 1) {
                drawGlyph(is16, bytes, stride, inst, atlas.pixels, atlas.size, scale, b);
            } else if (inst.kind == 2) {
                drawShadow(is16, bytes, stride, inst, scale, b, if (idx + 1 < items.len) &items[idx + 1] else null);
            } else if (inst.kind == 4) {
                const key = glassKey(items[0 .. idx + 1], pw, self.tester.theme.background);
                const hit = for (&self.glass_cache) |*g| {
                    if (g.valid and g.key == key) break g;
                } else null;
                const slot = hit orelse blk: {
                    const g = &self.glass_cache[self.glass_next];
                    self.glass_next = (self.glass_next + 1) % self.glass_cache.len;
                    break :blk g;
                };
                const whole = instBounds(inst, scale, pw, ph) orelse b;
                const covered = dirty[0] <= whole[0] and dirty[1] <= whole[1] and dirty[2] >= whole[2] and dirty[3] >= whole[3];
                drawGlass(is16, bytes, pw, ph, stride, inst, scale, b, &slot.tiles, hit != null);
                if (hit == null) {
                    slot.key = key;
                    slot.valid = covered;
                }
            } else if (inst.kind == 5) {
                const slot: usize = @intFromFloat(@max(0, inst.border_width));
                if (slot < texs.len) {
                    const tex = texs[slot];
                    if (inst.uv[0] < 0) drawDotMatrix(is16, bytes, stride, inst, tex, scale, b) else drawTexture(is16, bytes, stride, inst, tex, scale, b);
                }
            }
        }
        for (self.cur_icons.items) |ic| {
            const b = [4]usize{
                @max(clampPix(@floor(@max(ic.rect[0], ic.clip[0]) * scale), pw), dirty[0]),
                @max(clampPix(@floor(@max(ic.rect[1], ic.clip[1]) * scale), ph), dirty[1]),
                @min(clampPix(@ceil(@min(ic.rect[0] + ic.rect[2], ic.clip[2]) * scale), pw), dirty[2]),
                @min(clampPix(@ceil(@min(ic.rect[1] + ic.rect[3], ic.clip[3]) * scale), ph), dirty[3]),
            };
            if (b[0] < b[2] and b[1] < b[3]) drawFallbackIcon(is16, bytes, stride, ic, scale, b);
        }
        drawLights(is16, bytes, stride, scale, dirty);
    }

    fn updateCursor(self: *Surface) void {
        const c = &self.tester.ctx;
        const want: ui.Cursor = c.cursor orelse if (c.cursor_text) .text else if (c.cursor_hand) .hand else .arrow;
        if (want == self.cursor) return;
        self.cursor = want;
        const name: [:0]const u8 = switch (want) {
            .arrow => "arrowCursor",
            .hand => "pointingHandCursor",
            .text => "IBeamCursor",
            .resize_left_right => "resizeLeftRightCursor",
            .resize_up_down => "resizeUpDownCursor",
            .open_hand => "openHandCursor",
            .closed_hand => "closedHandCursor",
            .not_allowed => "operationNotAllowedCursor",
            .crosshair => "crosshairCursor",
            .custom => "arrowCursor",
        };
        objc.msg(void, objc.msg(objc.Object, objc.class("NSCursor"), name, .{}), "set", .{});
    }

    fn setMouse(self: *Surface, event: objc.Object) void {
        const local = objc.msg(objc.CGPoint, self.nsview, "convertPoint:fromView:", .{ objc.msg(objc.CGPoint, event, "locationInWindow", .{}), @as(?objc.Object, null) });
        const in = &self.tester.ctx.input;
        in.mouse = .{ .x = @floatCast(local.x), .y = @floatCast(local.y) };
        const flags = objc.msg(objc.NSUInteger, event, "modifierFlags", .{});
        in.shift = flags & (1 << 17) != 0;
        in.cmd = flags & (1 << 20) != 0;
        in.ctrl = flags & (1 << 18) != 0;
        in.alt = flags & (1 << 19) != 0;
    }

    fn pushOp(self: *Surface, op: ui.TextOp) void {
        self.ops.append(self.gpa, op) catch return;
        if (!self.collecting) self.flushOps();
    }
    fn flushOps(self: *Surface) void {
        if (self.ops.items.len == 0) return;
        self.tester.ctx.input.ops = self.ops.items;
        self.frame();
        self.tester.ctx.input.ops = &.{};
        self.ops.clearRetainingCapacity();
        _ = self.op_arena.reset(.retain_capacity);
    }
};

fn unit8(v: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
}
fn hypot(a: f32, b: f32) f32 {
    return @sqrt(a * a + b * b);
}
inline fn pack565Fast(r: u16, g: u16, b: u16) u16 {
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3);
}
inline fn pack565(r: u16, g: u16, b: u16, x: usize, y: usize) u16 {
    const d = bayer2[((y & 1) << 1) | (x & 1)];
    const r5: u16 = @min(@as(u16, 31), (r + (d << 1)) >> 3);
    const g6: u16 = @min(@as(u16, 63), (g + d) >> 2);
    const b5: u16 = @min(@as(u16, 31), (b + (d << 1)) >> 3);
    return (r5 << 11) | (g6 << 5) | b5;
}
inline fn unpack565(p: u16) [3]u16 {
    const r5 = (p >> 11) & 31;
    const g6 = (p >> 5) & 63;
    const b5 = p & 31;
    return .{ (r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2) };
}
inline fn writeSolid(comptime is16: bool, bytes: []u8, stride: usize, y: usize, x0: usize, x1: usize, r: u8, g: u8, b: u8) void {
    if (x0 >= x1) return;
    if (is16) {
        const dst: [*]u16 = @ptrCast(@alignCast(bytes.ptr + y * stride));
        const p0 = pack565(r, g, b, x0, y);
        const p1 = pack565(r, g, b, x0 + 1, y);
        if (p0 == p1) {
            @memset(dst[x0..x1], p0);
        } else {
            var px = x0;
            if (@intFromPtr(dst + px) & 3 != 0) {
                dst[px] = p0;
                px += 1;
            }
            const even = if (px & 1 == x0 & 1) [2]u16{ p0, p1 } else [2]u16{ p1, p0 };
            const pairs = (x1 - px) / 2;
            const wide: [*]u32 = @ptrCast(@alignCast(dst + px));
            @memset(wide[0..pairs], @bitCast(even));
            px += pairs * 2;
            if (px < x1) dst[px] = even[0];
        }
    } else {
        const dst: [*]u32 = @ptrCast(@alignCast(bytes.ptr + y * stride));
        @memset(dst[x0..x1], @as(u32, @bitCast([4]u8{ b, g, r, 255 })));
    }
}
inline fn blendPx(comptime is16: bool, bytes: []u8, stride: usize, y: usize, x: usize, sr: u16, sg: u16, sb: u16, sa: u16) void {
    if (sa == 0) return;
    if (is16) {
        const dst: [*]u16 = @ptrCast(@alignCast(bytes.ptr + y * stride));
        if (sa >= 255) {
            dst[x] = pack565Fast(sr, sg, sb);
            return;
        }
        const inv: u16 = 255 - sa;
        const dc = unpack565(dst[x]);
        dst[x] = pack565Fast(@min(255, sr + ((dc[0] * inv + 127) >> 8)), @min(255, sg + ((dc[1] * inv + 127) >> 8)), @min(255, sb + ((dc[2] * inv + 127) >> 8)));
    } else {
        const d = bytes[y * stride + x * 4 ..][0..4];
        if (sa >= 255) {
            d.* = .{ @intCast(sb), @intCast(sg), @intCast(sr), 255 };
            return;
        }
        const inv: u16 = 255 - sa;
        d.* = .{
            @intCast(@min(255, sb + ((@as(u16, d[0]) * inv + 127) >> 8))),
            @intCast(@min(255, sg + ((@as(u16, d[1]) * inv + 127) >> 8))),
            @intCast(@min(255, sr + ((@as(u16, d[2]) * inv + 127) >> 8))),
            @intCast(@min(255, sa + ((@as(u16, d[3]) * inv + 127) >> 8))),
        };
    }
}
inline fn readPix(comptime is16: bool, bytes: []u8, stride: usize, y: usize, x: usize) [3]u16 {
    if (is16) {
        const dst: [*]const u16 = @ptrCast(@alignCast(bytes.ptr + y * stride));
        return unpack565(dst[x]);
    }
    const p = bytes[y * stride + x * 4 ..][0..4];
    return .{ p[2], p[1], p[0] };
}
inline fn blendFloat(comptime is16: bool, bytes: []u8, stride: usize, y: usize, x: usize, r: f32, g: f32, bl: f32, a: f32) void {
    if (a <= 0) return;
    blendPx(is16, bytes, stride, y, x, unit8(r), unit8(g), unit8(bl), unit8(a));
}
fn clipBox(b: [4]usize, clip: [4]f32, clip_round: f32, scale: f32) [4]usize {
    if (clip_round > 0) return b;
    return .{
        @max(b[0], Surface.clampPix(@ceil(clip[0] * scale - 0.5), b[2])),
        @max(b[1], Surface.clampPix(@ceil(clip[1] * scale - 0.5), b[3])),
        @min(b[2], Surface.clampPix(@floor(clip[2] * scale + 0.5), b[2])),
        @min(b[3], Surface.clampPix(@floor(clip[3] * scale + 0.5), b[3])),
    };
}
fn smoothstep(e0: f32, e1: f32, x: f32) f32 {
    const t = std.math.clamp((x - e0) / (e1 - e0), 0, 1);
    return t * t * (3 - 2 * t);
}
fn roundedBox(px: f32, py: f32, hw: f32, hh: f32, r: f32) f32 {
    const qx = @abs(px) - hw + r;
    const qy = @abs(py) - hh + r;
    return hypot(@max(qx, 0), @max(qy, 0)) + @min(@max(qx, qy), 0) - r;
}
fn clipCover(clip: [4]f32, clip_round: f32, wx: f32, wy: f32, inv: f32) f32 {
    if (wx < clip[0] or wy < clip[1] or wx > clip[2] or wy > clip[3]) return 0;
    if (clip_round <= 0) return 1;
    const m = @floor(clip_round / 4096);
    const rad = clip_round - m * 4096;
    const chw = (clip[2] - clip[0]) * 0.5;
    const chh = (clip[3] - clip[1]) * 0.5;
    const qx = wx - clip[0] - chw;
    const qy = wy - clip[1] - chh;
    const bit: u4 = if (qy < 0) (if (qx < 0) 1 else 2) else (if (qx < 0) 8 else 4);
    if (@as(u4, @intFromFloat(m)) & bit == 0) return 1;
    return 1 - smoothstep(-0.5 * inv, 0.5 * inv, roundedBox(qx, qy, chw, chh, @min(rad, @min(chw, chh))));
}

fn fillSpan(comptime is16: bool, bytes: []u8, stride: usize, y: usize, x0: usize, x1: usize, col: [4]f32) void {
    if (x0 >= x1 or col[3] <= 0) return;
    if (col[3] >= 0.999) {
        writeSolid(is16, bytes, stride, y, x0, x1, unit8(col[0]), unit8(col[1]), unit8(col[2]));
        return;
    }
    const sa: u16 = unit8(col[3]);
    if (sa == 0) return;
    const sr: u16 = unit8(col[0] * col[3]);
    const sg: u16 = unit8(col[1] * col[3]);
    const sb: u16 = unit8(col[2] * col[3]);
    if (is16) {
        const dst: [*]u16 = @ptrCast(@alignCast(bytes.ptr + y * stride));
        const inv: u16 = 255 - sa;
        const L = 16;
        const V = @Vector(L, u16);
        var xv = x0;
        while (xv + L <= x1) : (xv += L) {
            const p: V = dst[xv..][0..L].*;
            const r5 = (p >> @splat(11)) & @as(V, @splat(31));
            const g6 = (p >> @splat(5)) & @as(V, @splat(63));
            const b5 = p & @as(V, @splat(31));
            const r8 = (r5 << @splat(3)) | (r5 >> @splat(2));
            const g8 = (g6 << @splat(2)) | (g6 >> @splat(4));
            const b8 = (b5 << @splat(3)) | (b5 >> @splat(2));
            const iv: V = @splat(inv);
            const h: V = @splat(127);
            const m: V = @splat(255);
            const ro: V = @min(m, @as(V, @splat(sr)) + ((r8 * iv + h) >> @splat(8)));
            const go: V = @min(m, @as(V, @splat(sg)) + ((g8 * iv + h) >> @splat(8)));
            const bo: V = @min(m, @as(V, @splat(sb)) + ((b8 * iv + h) >> @splat(8)));
            dst[xv..][0..L].* = ((ro >> @splat(3)) << @splat(11)) | ((go >> @splat(2)) << @splat(5)) | (bo >> @splat(3));
        }
        var last_in: u16 = 0;
        var last_out: u16 = 0;
        var have = false;
        for (xv..x1) |x| {
            const p = dst[x];
            if (have and p == last_in) {
                dst[x] = last_out;
                continue;
            }
            const dc = unpack565(p);
            const out = pack565Fast(@min(255, sr + ((dc[0] * inv + 127) >> 8)), @min(255, sg + ((dc[1] * inv + 127) >> 8)), @min(255, sb + ((dc[2] * inv + 127) >> 8)));
            last_in = p;
            last_out = out;
            have = true;
            dst[x] = out;
        }
    } else {
        for (x0..x1) |x| blendPx(false, bytes, stride, y, x, sr, sg, sb, sa);
    }
}

fn rowHalf(hw: f32, hh: f32, r: f32, e: f32, py: f32) ?f32 {
    const re = @max(r - e, 0);
    const hwe = hw - e;
    const hhe = hh - e;
    if (hwe <= 0 or py > hhe) return null;
    const dy = @max(0, py - (hhe - re));
    return hwe - re + @sqrt(@max(0, re * re - dy * dy));
}

fn drawQuad(comptime is16: bool, bytes: []u8, stride: usize, inst: *const Instance, scale: f32, raw_b: [4]usize) void {
    const b = clipBox(raw_b, inst.clip, inst.clip_round, scale);
    if (b[0] >= b[2] or b[1] >= b[3]) return;
    const inv = 1 / scale;
    const hw = inst.rect[2] * 0.5;
    const hh = inst.rect[3] * 0.5;
    const r = @min(inst.radius, @min(hw, hh));
    const has_border = inst.border_width > 0 and inst.border_color[3] > 0;
    const cx = inst.rect[0] + hw;
    const cy = inst.rect[1] + hh;
    const aa = 0.5 * inv;
    const clip_simple = inst.clip_round <= 0;
    const inner_e = (if (has_border) inst.border_width else 0) + aa;
    for (b[1]..b[3]) |y| {
        const wy = (@as(f32, @floatFromInt(y)) + 0.5) * inv;
        if (clip_simple) {
            const ho = rowHalf(hw, hh, r, -aa, @abs(wy - cy)) orelse continue;
            const ox0 = @max(b[0], Surface.clampPix(@ceil((cx - ho) * scale - 0.5), b[2]));
            const ox1 = @min(b[2], Surface.clampPix(@floor((cx + ho) * scale - 0.5) + 1, b[2]));
            if (ox0 >= ox1) continue;
            if (rowHalf(hw, hh, r, inner_e, @abs(wy - cy))) |hi| {
                const ix0 = std.math.clamp(Surface.clampPix(@ceil((cx - hi) * scale - 0.5), b[2]), ox0, ox1);
                const ix1 = std.math.clamp(Surface.clampPix(@floor((cx + hi) * scale - 0.5) + 1, b[2]), ix0, ox1);
                if (ix0 < ix1) {
                    fillSpan(is16, bytes, stride, y, ix0, ix1, inst.color);
                    for (ox0..ix0) |x| shadeQuadPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, aa, has_border, true, inst);
                    for (ix1..ox1) |x| shadeQuadPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, aa, has_border, true, inst);
                    continue;
                }
            }
            const qy = @abs(wy - cy) - hh + r;
            const span_hw = hw - r + @min(0, qy);
            const xs0 = std.math.clamp(Surface.clampPix(@ceil((cx - span_hw) * scale - 0.5), b[2]), ox0, ox1);
            const xs1 = std.math.clamp(Surface.clampPix(@floor((cx + span_hw) * scale - 0.5) + 1, b[2]), xs0, ox1);
            if (span_hw > 0 and xs0 < xs1) {
                const d = qy - r;
                var col = inst.color;
                if (has_border) {
                    const t = smoothstep(-inst.border_width - aa, -inst.border_width + aa, d);
                    inline for (0..4) |k| col[k] += (inst.border_color[k] - col[k]) * t;
                }
                col[3] *= 1 - smoothstep(-aa, aa, d);
                fillSpan(is16, bytes, stride, y, xs0, xs1, col);
                for (ox0..xs0) |x| shadeQuadPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, aa, has_border, true, inst);
                for (xs1..ox1) |x| shadeQuadPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, aa, has_border, true, inst);
                continue;
            }
            for (ox0..ox1) |x| shadeQuadPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, aa, has_border, true, inst);
            continue;
        }
        for (b[0]..b[2]) |x| shadeQuadPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, aa, has_border, clip_simple, inst);
    }
}

inline fn shadeQuadPx(comptime is16: bool, bytes: []u8, stride: usize, y: usize, x: usize, wy: f32, inv: f32, cx: f32, cy: f32, hw: f32, hh: f32, r: f32, aa: f32, has_border: bool, clip_simple: bool, inst: *const Instance) void {
    const wx = (@as(f32, @floatFromInt(x)) + 0.5) * inv;
    const d = roundedBox(wx - cx, wy - cy, hw, hh, r);
    var cov = 1 - smoothstep(-aa, aa, d);
    if (!clip_simple) cov *= clipCover(inst.clip, inst.clip_round, wx, wy, inv);
    if (cov <= 0) return;
    var col = inst.color;
    if (has_border) {
        const t = smoothstep(-inst.border_width - aa, -inst.border_width + aa, d);
        inline for (0..4) |k| col[k] += (inst.border_color[k] - col[k]) * t;
    }
    const a = col[3] * cov;
    blendFloat(is16, bytes, stride, y, x, col[0] * a, col[1] * a, col[2] * a, a);
}

fn drawGlyph(comptime is16: bool, bytes: []u8, stride: usize, inst: *const Instance, pixels: []const u8, size: u32, scale: f32, raw_b: [4]usize) void {
    const cb_box = clipBox(raw_b, inst.clip, inst.clip_round, scale);
    if (size == 0 or inst.rect[2] <= 0 or inst.rect[3] <= 0) return;
    const b = [4]usize{
        @max(cb_box[0], Surface.clampPix(@floor(inst.rect[0] * scale), cb_box[2])),
        @max(cb_box[1], Surface.clampPix(@floor(inst.rect[1] * scale), cb_box[3])),
        @min(cb_box[2], Surface.clampPix(@ceil((inst.rect[0] + inst.rect[2]) * scale), cb_box[2])),
        @min(cb_box[3], Surface.clampPix(@ceil((inst.rect[1] + inst.rect[3]) * scale), cb_box[3])),
    };
    if (b[0] >= b[2] or b[1] >= b[3]) return;
    const inv = 1 / scale;
    const fs: f32 = @floatFromInt(size);
    const cell_x0: i64 = @intFromFloat(std.math.clamp(@floor(@min(inst.uv[0], inst.uv[2]) * fs), 0, fs - 1));
    const cell_x1: i64 = @intFromFloat(std.math.clamp(@ceil(@max(inst.uv[0], inst.uv[2]) * fs) - 1, 0, fs - 1));
    const cell_y0: f32 = std.math.clamp(@floor(@min(inst.uv[1], inst.uv[3]) * fs), 0, fs - 1);
    const cell_y1: f32 = std.math.clamp(@ceil(@max(inst.uv[1], inst.uv[3]) * fs) - 1, 0, fs - 1);
    const cr: u16 = unit8(inst.color[0]);
    const cg: u16 = unit8(inst.color[1]);
    const cb: u16 = unit8(inst.color[2]);
    const ca: u16 = unit8(inst.color[3]);
    const clip_simple = inst.clip_round <= 0;
    const du_px = @as(i64, @intFromFloat(((inst.uv[2] - inst.uv[0]) / inst.rect[2]) * inv * fs * 65536.0));
    const wx0 = (@as(f32, @floatFromInt(b[0])) + 0.5) * inv;
    const u_start = inst.uv[0] + (wx0 - inst.rect[0]) * ((inst.uv[2] - inst.uv[0]) / inst.rect[2]);
    const u0_fp: i64 = @intFromFloat((u_start * fs - 0.5) * 65536.0);
    const unit_step = clip_simple and @abs(du_px - 65536) <= 128;
    const solid_565 = pack565Fast(cr, cg, cb);
    for (b[1]..b[3]) |y| {
        const wy = (@as(f32, @floatFromInt(y)) + 0.5) * inv;
        const v = inst.uv[1] + (wy - inst.rect[1]) * ((inst.uv[3] - inst.uv[1]) / inst.rect[3]);
        const py: usize = @intFromFloat(std.math.clamp(v * fs - 0.5, cell_y0, cell_y1));
        const p_row = pixels[py * size ..][0..size];
        if (unit_step) {
            const p0: i64 = u0_fp >> 16;
            const span = b[2] - b[0];
            if (p0 >= cell_x0 and p0 + @as(i64, @intCast(span)) <= cell_x1 + 1) {
                const pu0: usize = @intCast(p0);
                if (is16) {
                    const dst: [*]u16 = @ptrCast(@alignCast(bytes.ptr + y * stride));
                    for (0..span) |k| {
                        const ma = p_row[pu0 + k];
                        if (ma == 0) continue;
                        const x = b[0] + k;
                        if (ma == 255 and ca == 255) {
                            dst[x] = solid_565;
                        } else {
                            const sa = (ma * ca + 127) >> 8;
                            if (sa == 0) continue;
                            const inv_a: u16 = 255 - sa;
                            const dc = unpack565(dst[x]);
                            dst[x] = pack565Fast(
                                @min(255, ((cr * sa + 127) >> 8) + ((dc[0] * inv_a + 127) >> 8)),
                                @min(255, ((cg * sa + 127) >> 8) + ((dc[1] * inv_a + 127) >> 8)),
                                @min(255, ((cb * sa + 127) >> 8) + ((dc[2] * inv_a + 127) >> 8)),
                            );
                        }
                    }
                    continue;
                }
            }
        }
        var u_fp = u0_fp;
        for (b[0]..b[2]) |x| {
            defer u_fp += du_px;
            const px: usize = @intCast(std.math.clamp(u_fp >> 16, cell_x0, cell_x1));
            const ma = p_row[px];
            if (ma == 0) continue;
            var sa = (ma * ca + 127) >> 8;
            if (!clip_simple) {
                const wx = (@as(f32, @floatFromInt(x)) + 0.5) * inv;
                const cc = clipCover(inst.clip, inst.clip_round, wx, wy, inv);
                if (cc <= 0) continue;
                sa = @intFromFloat(@as(f32, @floatFromInt(sa)) * cc);
            }
            if (sa == 0) continue;
            blendPx(is16, bytes, stride, y, x, (cr * sa + 127) >> 8, (cg * sa + 127) >> 8, (cb * sa + 127) >> 8, sa);
        }
    }
}

fn drawDotMatrix(comptime is16: bool, bytes: []u8, stride: usize, inst: *const Instance, tex: ui.Texture, scale: f32, raw_b: [4]usize) void {
    const b = clipBox(raw_b, inst.clip, inst.clip_round, scale);
    const cols: usize = tex.width;
    const rows: usize = tex.height;
    if (cols == 0 or rows == 0 or b[0] >= b[2] or b[1] >= b[3] or tex.bgra.len < cols * rows * 4) return;
    const dot_pt = -inst.uv[0];
    const gap_pt = -inst.uv[1];
    if (dot_pt <= 0) return;
    const dim: usize = @min(24, @max(3, @as(usize, @intFromFloat(@ceil(dot_pt * scale))) + 2));
    const center_px = @as(f32, @floatFromInt(dim)) * 0.5;
    const rad = dot_pt * 0.5 * scale;
    var mask: [24 * 24]u8 = undefined;
    for (0..dim) |y| {
        const dy = @as(f32, @floatFromInt(y)) + 0.5 - center_px;
        for (0..dim) |x| {
            const dx = @as(f32, @floatFromInt(x)) + 0.5 - center_px;
            const d = @sqrt(dx * dx + dy * dy) - rad;
            mask[y * dim + x] = @intFromFloat(@round(std.math.clamp(0.5 - d, 0, 1) * 255));
        }
    }
    const step_x: f32 = if (cols > 1) @max(0, inst.rect[2] - dot_pt) / @as(f32, @floatFromInt(cols - 1)) else 0;
    const step_y: f32 = dot_pt + gap_pt;
    const step_x_px = step_x * scale;
    const step_y_px = step_y * scale;
    const ox0 = (inst.rect[0] + dot_pt * 0.5) * scale;
    const oy0 = (inst.rect[1] + dot_pt * 0.5) * scale;
    const r0: usize = if (step_y_px > 0) @intFromFloat(@max(0, @floor((@as(f32, @floatFromInt(b[1])) - oy0 - center_px) / step_y_px))) else 0;
    const r1: usize = @min(rows, if (step_y_px > 0) @as(usize, @intFromFloat(@max(0, @ceil((@as(f32, @floatFromInt(b[3])) - oy0 + center_px) / step_y_px)))) + 1 else rows);
    const c0: usize = if (step_x_px > 0) @intFromFloat(@max(0, @floor((@as(f32, @floatFromInt(b[0])) - ox0 - center_px) / step_x_px))) else 0;
    const c1: usize = @min(cols, if (step_x_px > 0) @as(usize, @intFromFloat(@max(0, @ceil((@as(f32, @floatFromInt(b[2])) - ox0 + center_px) / step_x_px)))) + 1 else cols);
    for (r0..r1) |row| {
        const cy_px = oy0 + @as(f32, @floatFromInt(row)) * step_y_px;
        const dy_top: isize = @intFromFloat(@round(cy_px - center_px));
        const y0: usize = @max(b[1], @as(usize, @intCast(@max(@as(isize, 0), dy_top))));
        const y1: usize = @min(b[3], @as(usize, @intCast(@max(@as(isize, 0), dy_top + @as(isize, @intCast(dim))))));
        if (y0 >= y1) continue;
        const t_row = tex.bgra[row * cols * 4 ..];
        for (c0..c1) |col| {
            const s = t_row[col * 4 ..][0..4];
            if (s[3] == 0) continue;
            const cx_px = ox0 + @as(f32, @floatFromInt(col)) * step_x_px;
            const dx_left: isize = @intFromFloat(@round(cx_px - center_px));
            const x0: usize = @max(b[0], @as(usize, @intCast(@max(@as(isize, 0), dx_left))));
            const x1: usize = @min(b[2], @as(usize, @intCast(@max(@as(isize, 0), dx_left + @as(isize, @intCast(dim))))));
            if (x0 >= x1) continue;
            for (y0..y1) |y| {
                const my: usize = @intCast(@as(isize, @intCast(y)) - dy_top);
                const mrow = mask[my * dim ..][0..dim];
                for (x0..x1) |x| {
                    const mx: usize = @intCast(@as(isize, @intCast(x)) - dx_left);
                    const cov = mrow[mx];
                    if (cov == 0) continue;
                    blendPx(is16, bytes, stride, y, x, (@as(u16, s[2]) * cov + 127) >> 8, (@as(u16, s[1]) * cov + 127) >> 8, (@as(u16, s[0]) * cov + 127) >> 8, (@as(u16, s[3]) * cov + 127) >> 8);
                }
            }
        }
    }
}

fn drawTexture(comptime is16: bool, bytes: []u8, stride: usize, inst: *const Instance, tex: ui.Texture, scale: f32, raw_b: [4]usize) void {
    const b = clipBox(raw_b, inst.clip, inst.clip_round, scale);
    if (tex.width == 0 or tex.height == 0 or inst.rect[2] <= 0 or inst.rect[3] <= 0 or b[0] >= b[2] or b[1] >= b[3]) return;
    const tstride = if (tex.stride > 0) tex.stride else tex.width * 4;
    if (tex.bgra.len < tstride * tex.height) return;
    const inv = 1 / scale;
    const hw = inst.rect[2] * 0.5;
    const hh = inst.rect[3] * 0.5;
    const r = @min(inst.radius, @min(hw, hh));
    const cx = inst.rect[0] + hw;
    const cy = inst.rect[1] + hh;
    const fw: f32 = @floatFromInt(tex.width);
    const fh: f32 = @floatFromInt(tex.height);
    const clip_simple = inst.clip_round <= 0;
    const fast_rect = clip_simple and r <= 0.01 and inst.color[3] >= 0.999;
    for (b[1]..b[3]) |y| {
        const wy = (@as(f32, @floatFromInt(y)) + 0.5) * inv;
        if (wy < inst.rect[1] or wy > inst.rect[1] + inst.rect[3]) continue;
        const sy: usize = @intFromFloat(std.math.clamp((inst.uv[1] + (inst.uv[3] - inst.uv[1]) * ((wy - inst.rect[1]) / inst.rect[3])) * fh, 0, fh - 1));
        const trow = tex.bgra[sy * tstride ..][0..tstride];
        for (b[0]..b[2]) |x| {
            const wx = (@as(f32, @floatFromInt(x)) + 0.5) * inv;
            const sx: usize = @intFromFloat(std.math.clamp((inst.uv[0] + (inst.uv[2] - inst.uv[0]) * ((wx - inst.rect[0]) / inst.rect[2])) * fw, 0, fw - 1));
            const s = trow[sx * 4 ..][0..4];
            if (s[3] == 0) continue;
            if (fast_rect and wx >= inst.rect[0] and wx <= inst.rect[0] + inst.rect[2]) {
                blendPx(is16, bytes, stride, y, x, s[2], s[1], s[0], s[3]);
                continue;
            }
            var cov = (1 - smoothstep(-0.5 * inv, 0.5 * inv, roundedBox(wx - cx, wy - cy, hw, hh, r))) * inst.color[3];
            if (!clip_simple) cov *= clipCover(inst.clip, inst.clip_round, wx, wy, inv);
            if (cov <= 0) continue;
            const k = @as(u16, unit8(cov));
            blendPx(is16, bytes, stride, y, x, (@as(u16, s[2]) * k + 127) >> 8, (@as(u16, s[1]) * k + 127) >> 8, (@as(u16, s[0]) * k + 127) >> 8, (@as(u16, s[3]) * k + 127) >> 8);
        }
    }
}

fn drawGlass(comptime is16: bool, bytes: []u8, pw: usize, ph: usize, stride: usize, inst: *const Instance, scale: f32, raw_b: [4]usize, shaded: *[glass_max_w * glass_max_h][3]u8, reuse: bool) void {
    const b = clipBox(raw_b, inst.clip, inst.clip_round, scale);
    if (b[0] >= b[2] or b[1] >= b[3]) return;
    const gx0 = Surface.clampPix(@floor(inst.rect[0] * scale), pw);
    const gy0 = Surface.clampPix(@floor(inst.rect[1] * scale), ph);
    const gx1 = Surface.clampPix(@ceil((inst.rect[0] + inst.rect[2]) * scale), pw);
    const gy1 = Surface.clampPix(@ceil((inst.rect[1] + inst.rect[3]) * scale), ph);
    if (gx1 <= gx0 or gy1 <= gy0) return;
    const gw = gx1 - gx0;
    const gh = gy1 - gy0;
    const down = @max(@as(usize, 4), @max((gw + glass_max_w - 1) / glass_max_w, (gh + glass_max_h - 1) / glass_max_h));
    const bw: usize = @min(glass_max_w, @max(1, (gw + down - 1) / down));
    const bh: usize = @min(glass_max_h, @max(1, (gh + down - 1) / down));
    if (!reuse) {
        var tex: [glass_max_w * glass_max_h][3]f32 = undefined;
        for (0..bh) |ty| {
            const sy = @min(ph - 1, gy0 + ty * down + down / 2);
            for (0..bw) |tx| {
                const p = readPix(is16, bytes, stride, sy, @min(pw - 1, gx0 + tx * down + down / 2));
                tex[ty * bw + tx] = .{ @as(f32, @floatFromInt(p[0])) / 255.0, @as(f32, @floatFromInt(p[1])) / 255.0, @as(f32, @floatFromInt(p[2])) / 255.0 };
            }
        }
        const t_low = inst.border_color[0];
        const t_diff = inst.border_color[1] - t_low;
        const t_sat = t_diff * inst.border_color[3];
        for (0..bh) |ty| {
            const y0 = ty -| 1;
            const y2 = @min(bh - 1, ty + 1);
            for (0..bw) |tx| {
                const x0 = tx -| 1;
                const x2 = @min(bw - 1, tx + 1);
                var sum: [3]f32 = .{ 0, 0, 0 };
                inline for (.{ y0, ty, y2 }) |ry| inline for (.{ x0, tx, x2 }) |rx| {
                    const c = tex[ry * bw + rx];
                    sum[0] += c[0];
                    sum[1] += c[1];
                    sum[2] += c[2];
                };
                const ar = sum[0] / 9.0;
                const ag = sum[1] / 9.0;
                const ab = sum[2] / 9.0;
                const l = 0.2126 * ar + 0.7152 * ag + 0.0722 * ab;
                const omt = @max(1.0 - l, 0);
                const tl = t_low + t_diff * (1.0 - omt * omt);
                var cr = std.math.clamp(tl + (ar - l) * t_sat, 0, 1);
                var cg = std.math.clamp(tl + (ag - l) * t_sat, 0, 1);
                var cb = std.math.clamp(tl + (ab - l) * t_sat, 0, 1);
                cr += (inst.color[0] - cr) * inst.color[3];
                cg += (inst.color[1] - cg) * inst.color[3];
                cb += (inst.color[2] - cb) * inst.color[3];
                shaded[ty * bw + tx] = .{ unit8(cr), unit8(cg), unit8(cb) };
            }
        }
    }
    const inv = 1 / scale;
    const hw = inst.rect[2] * 0.5;
    const hh = inst.rect[3] * 0.5;
    const r = @min(inst.radius, @min(hw, hh));
    const cx = inst.rect[0] + hw;
    const cy = inst.rect[1] + hh;
    const clip_simple = inst.clip_round <= 0;
    const cr_px = if (r > 0.01) Surface.clampPix(@ceil((r + 1) * scale), pw) else 0;
    const sx0 = Surface.clampPix(@ceil((inst.rect[0] + 1) * scale), pw);
    const sx1 = Surface.clampPix(@floor((inst.rect[0] + inst.rect[2] - 1) * scale), pw);
    const sy0 = Surface.clampPix(@ceil((inst.rect[1] + 1) * scale), ph);
    const sy1 = Surface.clampPix(@floor((inst.rect[1] + inst.rect[3] - 1) * scale), ph);
    const mid_x0 = @min(sx1, sx0 + cr_px);
    const mid_x1 = @max(mid_x0, sx1 -| cr_px);
    const mid_y0 = @min(sy1, sy0 + cr_px);
    const mid_y1 = @max(mid_y0, sy1 -| cr_px);
    const opaque_glass = clip_simple and inst.uv[2] >= 0.999;
    for (b[1]..b[3]) |y| {
        const wy = (@as(f32, @floatFromInt(y)) + 0.5) * inv;
        const ty = @min(bh - 1, (y -| gy0) / down);
        var safe0: usize = b[2];
        var safe1: usize = b[0];
        if (opaque_glass and y >= sy0 and y < sy1) {
            if (y >= mid_y0 and y < mid_y1) {
                safe0 = sx0;
                safe1 = sx1;
            } else {
                safe0 = mid_x0;
                safe1 = mid_x1;
            }
        }
        safe0 = std.math.clamp(safe0, b[0], b[2]);
        safe1 = std.math.clamp(safe1, safe0, b[2]);
        if (safe0 < safe1) {
            var gx = safe0;
            while (gx < safe1) {
                const tx = @min(bw - 1, (gx -| gx0) / down);
                const run_end = if (tx + 1 >= bw) safe1 else @min(safe1, gx0 + (tx + 1) * down);
                const col = shaded[ty * bw + tx];
                const end_x = @max(gx + 1, run_end);
                writeSolid(is16, bytes, stride, y, gx, end_x, col[0], col[1], col[2]);
                gx = end_x;
            }
            for (b[0]..safe0) |x| shadeGlassPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, gx0, down, bw, ty, shaded, clip_simple, inst);
            for (safe1..b[2]) |x| shadeGlassPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, gx0, down, bw, ty, shaded, clip_simple, inst);
        } else {
            for (b[0]..b[2]) |x| shadeGlassPx(is16, bytes, stride, y, x, wy, inv, cx, cy, hw, hh, r, gx0, down, bw, ty, shaded, clip_simple, inst);
        }
    }
}

inline fn shadeGlassPx(comptime is16: bool, bytes: []u8, stride: usize, y: usize, x: usize, wy: f32, inv: f32, cx: f32, cy: f32, hw: f32, hh: f32, r: f32, gx0: usize, down: usize, bw: usize, ty: usize, shaded: *const [glass_max_w * glass_max_h][3]u8, clip_simple: bool, inst: *const Instance) void {
    const wx = (@as(f32, @floatFromInt(x)) + 0.5) * inv;
    var cov = (1 - smoothstep(-0.5 * inv, 0.5 * inv, roundedBox(wx - cx, wy - cy, hw, hh, r))) * inst.uv[2];
    if (!clip_simple) cov *= clipCover(inst.clip, inst.clip_round, wx, wy, inv);
    if (cov <= 0) return;
    const tx = @min(bw - 1, (x -| gx0) / down);
    const col = shaded[ty * bw + tx];
    const ca: u16 = unit8(cov);
    blendPx(is16, bytes, stride, y, x, (@as(u16, col[0]) * ca + 127) >> 8, (@as(u16, col[1]) * ca + 127) >> 8, (@as(u16, col[2]) * ca + 127) >> 8, ca);
}

fn erf(x: f32) f32 {
    const s: f32 = if (x < 0) -1 else 1;
    const a = @abs(x);
    var y = 1 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
    y *= y;
    return s - s / (y * y);
}

fn opaqueSpan(c: *const Instance, wy: f32, scale: f32) ?[2]usize {
    if (c.kind != 0 or c.color[3] < 0.999 or c.clip_round > 0) return null;
    if (wy < c.clip[1] or wy > c.clip[3]) return null;
    const e = 1 + if (c.border_width > 0 and c.border_color[3] > 0) c.border_width else 0;
    const hw = c.rect[2] * 0.5;
    const hh = c.rect[3] * 0.5;
    const r = @max(@min(c.radius, @min(hw, hh)) - e, 0);
    const ihw = hw - e;
    const ihh = hh - e;
    const py = @abs(wy - (c.rect[1] + hh));
    if (ihw <= 0 or py > ihh) return null;
    const dy = @max(0, py - (ihh - r));
    const half = ihw - r + @sqrt(@max(0, r * r - dy * dy));
    const cx = c.rect[0] + hw;
    const lo = @max(cx - half, c.clip[0]) * scale;
    const hi = @min(cx + half, c.clip[2]) * scale;
    if (hi - lo < 2) return null;
    return .{ @intFromFloat(@ceil(@max(lo, 0))), @intFromFloat(@floor(@max(hi, 0))) };
}

fn drawShadow(comptime is16: bool, bytes: []u8, stride: usize, inst: *const Instance, scale: f32, raw_b: [4]usize, cover: ?*const Instance) void {
    const b = clipBox(raw_b, inst.clip, inst.clip_round, scale);
    if (inst.color[3] <= 0.002 or b[0] >= b[2] or b[1] >= b[3]) return;
    const hw = inst.rect[2] * 0.5;
    const hh = inst.rect[3] * 0.5;
    const cx = inst.rect[0] + hw;
    const cy = inst.rect[1] + hh;
    const r = @min(inst.radius, @min(hw, hh));
    const sigma = @max(inst.border_width, 0.25);
    const inv = 1 / scale;
    const col = inst.color;
    const k = @sqrt(@as(f32, 0.5)) / sigma;
    const gnorm = 1.0 / (@sqrt(2 * std.math.pi) * sigma);
    const reach = 3 * sigma;
    const clip_simple = inst.clip_round <= 0;
    for (b[1]..b[3]) |y| {
        const wy = (@as(f32, @floatFromInt(y)) + 0.5) * inv;
        const py = wy - cy;
        const start = std.math.clamp(-reach, py - hh, py + hh);
        const end = std.math.clamp(reach, py - hh, py + hh);
        const step = (end - start) / 4;
        if (step <= 0) continue;
        var y_w: [4]f32 = undefined;
        var y_cur: [4]f32 = undefined;
        var row_sum: f32 = 0;
        var min_c: f32 = 1e9;
        var max_c: f32 = 0;
        for (0..4) |s_idx| {
            const yy = start + (@as(f32, @floatFromInt(s_idx)) + 0.5) * step;
            y_w[s_idx] = @exp(-(yy * yy) / (2 * sigma * sigma)) * gnorm * step;
            row_sum += y_w[s_idx];
            const delta = @min(hh - r - @abs(py - yy), 0);
            const cval = hw - r + @sqrt(@max(0, r * r - delta * delta));
            y_cur[s_idx] = cval;
            min_c = @min(min_c, cval);
            max_c = @max(max_c, cval);
        }
        if (row_sum * col[3] <= 0.002) continue;
        const rx0 = @max(b[0], Surface.clampPix(@floor((cx - max_c - reach) * scale), b[2]));
        const rx1 = @min(b[2], Surface.clampPix(@ceil((cx + max_c + reach) * scale), b[2]));
        if (rx0 >= rx1) continue;
        if (cover) |c| if (opaqueSpan(c, wy, scale)) |h| {
            drawShadowRow(is16, bytes, stride, y, rx0, @min(rx1, h[0]), wy, inv, cx, min_c, reach, scale, k, &y_cur, &y_w, row_sum, col, clip_simple, inst);
            drawShadowRow(is16, bytes, stride, y, @max(rx0, h[1]), rx1, wy, inv, cx, min_c, reach, scale, k, &y_cur, &y_w, row_sum, col, clip_simple, inst);
            continue;
        };
        drawShadowRow(is16, bytes, stride, y, rx0, rx1, wy, inv, cx, min_c, reach, scale, k, &y_cur, &y_w, row_sum, col, clip_simple, inst);
    }
}

fn drawShadowRow(comptime is16: bool, bytes: []u8, stride: usize, y: usize, rx0: usize, rx1: usize, wy: f32, inv: f32, cx: f32, min_c: f32, reach: f32, scale: f32, k: f32, y_cur: *const [4]f32, y_w: *const [4]f32, row_sum: f32, col: [4]f32, clip_simple: bool, inst: *const Instance) void {
    if (rx0 >= rx1) return;
    var ix0 = rx1;
    var ix1 = rx0;
    if (clip_simple and min_c > reach) {
        ix0 = @max(rx0, Surface.clampPix(@ceil((cx - (min_c - reach)) * scale), rx1));
        ix1 = @min(rx1, Surface.clampPix(@floor((cx + (min_c - reach)) * scale), rx1));
    }
    if (ix0 < ix1) {
        fillSpan(is16, bytes, stride, y, ix0, ix1, .{ col[0], col[1], col[2], row_sum * col[3] });
        for (rx0..ix0) |x| shadeShadowPx(is16, bytes, stride, y, x, wy, inv, cx, k, y_cur, y_w, col, clip_simple, inst);
        for (ix1..rx1) |x| shadeShadowPx(is16, bytes, stride, y, x, wy, inv, cx, k, y_cur, y_w, col, clip_simple, inst);
    } else {
        for (rx0..rx1) |x| shadeShadowPx(is16, bytes, stride, y, x, wy, inv, cx, k, y_cur, y_w, col, clip_simple, inst);
    }
}

inline fn shadeShadowPx(comptime is16: bool, bytes: []u8, stride: usize, y: usize, x: usize, wy: f32, inv: f32, cx: f32, k: f32, y_cur: *const [4]f32, y_w: *const [4]f32, col: [4]f32, clip_simple: bool, inst: *const Instance) void {
    const wx = (@as(f32, @floatFromInt(x)) + 0.5) * inv;
    const px = wx - cx;
    var alpha: f32 = 0;
    inline for (0..4) |s_idx| {
        const cval = y_cur[s_idx];
        alpha += ((0.5 + 0.5 * erf((px + cval) * k)) - (0.5 + 0.5 * erf((px - cval) * k))) * y_w[s_idx];
    }
    var a = alpha * col[3];
    if (!clip_simple) a *= clipCover(inst.clip, inst.clip_round, wx, wy, inv);
    if (a > 0) blendFloat(is16, bytes, stride, y, x, col[0] * a, col[1] * a, col[2] * a, a);
}

fn drawLights(comptime is16: bool, bytes: []u8, stride: usize, scale: f32, dirty: [4]usize) void {
    const rad: f32 = 5.8;
    const inv = 1 / scale;
    const aa = 0.5 * inv;
    for (lights) |l| {
        const x0 = @max(dirty[0], Surface.clampPix(@floor((l.x - rad - 1) * scale), dirty[2]));
        const y0 = @max(dirty[1], Surface.clampPix(@floor((l.y - rad - 1) * scale), dirty[3]));
        const x1 = @min(dirty[2], Surface.clampPix(@ceil((l.x + rad + 1) * scale), dirty[2]));
        const y1 = @min(dirty[3], Surface.clampPix(@ceil((l.y + rad + 1) * scale), dirty[3]));
        if (x0 >= x1 or y0 >= y1) continue;
        for (y0..y1) |y| {
            const wy = (@as(f32, @floatFromInt(y)) + 0.5) * inv;
            const dy = wy - l.y;
            for (x0..x1) |x| {
                const wx = (@as(f32, @floatFromInt(x)) + 0.5) * inv;
                const d = hypot(wx - l.x, dy) - rad;
                const a = 1 - smoothstep(-aa, aa, d);
                if (a > 0) blendFloat(is16, bytes, stride, y, x, l.r * a, l.g * a, l.b * a, a);
            }
        }
    }
}

fn segDist(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32) f32 {
    const abx = bx - ax;
    const aby = by - ay;
    const d2 = abx * abx + aby * aby;
    const t = if (d2 > 0) std.math.clamp(((px - ax) * abx + (py - ay) * aby) / d2, 0, 1) else 0;
    return hypot(px - (ax + t * abx), py - (ay + t * aby));
}
fn triDist(px: f32, py: f32, ax: f32, ay: f32, bx: f32, by: f32, cx: f32, cy: f32) f32 {
    const d = @min(segDist(px, py, ax, ay, bx, by), @min(segDist(px, py, bx, by, cx, cy), segDist(px, py, cx, cy, ax, ay)));
    const s1 = (bx - ax) * (py - ay) - (by - ay) * (px - ax);
    const s2 = (cx - bx) * (py - by) - (cy - by) * (px - bx);
    const s3 = (ax - cx) * (py - cy) - (ay - cy) * (px - cx);
    return if ((s1 >= 0 and s2 >= 0 and s3 >= 0) or (s1 <= 0 and s2 <= 0 and s3 <= 0)) -d else d;
}
fn iconSdf(name: []const u8, x: f32, y: f32) f32 {
    if (std.mem.eql(u8, name, "bolt.fill")) return @min(triDist(x, y, 13.5, 2, 5.5, 13, 12.5, 13), triDist(x, y, 18.5, 11, 10.5, 22, 11.5, 11));
    if (std.mem.eql(u8, name, "exclamationmark.triangle.fill")) return @max(triDist(x, y, 12, 3, 21, 19.5, 3, 19.5), -@min(segDist(x, y, 12, 9.5, 12, 14) - 1.1, hypot(x - 12, y - 16.8) - 1.1));
    if (std.mem.eql(u8, name, "clock")) return @min(@abs(hypot(x - 12, y - 12) - 8.5) - 0.9, @min(segDist(x, y, 12, 12, 12, 7.2) - 0.9, segDist(x, y, 12, 12, 16, 14) - 0.9));
    if (std.mem.eql(u8, name, "arrow.down.circle")) return @min(@abs(hypot(x - 12, y - 12) - 8.5) - 0.9, @min(segDist(x, y, 12, 7, 12, 16.5) - 0.9, @min(segDist(x, y, 8.5, 13, 12, 16.5), segDist(x, y, 15.5, 13, 12, 16.5)) - 0.9));
    if (std.mem.eql(u8, name, "app.fill")) return roundedBox(x - 12, y - 12, 8.5, 8.5, 4);
    if (std.mem.eql(u8, name, "laptopcomputer")) return @min(@abs(roundedBox(x - 12, y - 10, 8, 5.2, 1.2)) - 0.85, segDist(x, y, 2, 17.5, 22, 17.5) - 1.0);
    if (std.mem.eql(u8, name, "display") or std.mem.eql(u8, name, "macmini")) {
        const box = @abs(roundedBox(x - 12, y - 11, 9, if (std.mem.eql(u8, name, "macmini")) 2.6 else 6, 2)) - 0.9;
        return if (std.mem.eql(u8, name, "macmini")) @min(box, hypot(x - 18, y - 11) - 1) else @min(box, @min(segDist(x, y, 12, 17, 12, 20.5) - 0.9, segDist(x, y, 8, 20.5, 16, 20.5) - 0.9));
    }
    if (std.mem.eql(u8, name, "macstudio") or std.mem.eql(u8, name, "macpro.gen3")) return @abs(roundedBox(x - 12, y - 12, 7, if (std.mem.eql(u8, name, "macpro.gen3")) 8.5 else 5.5, 2.2)) - 0.9;
    if (std.mem.eql(u8, name, "archivebox") or std.mem.eql(u8, name, "shippingbox")) return @min(@abs(roundedBox(x - 12, y - 12.5, 8, 7, 1.8)) - 0.9, @min(segDist(x, y, 4, 8.5, 20, 8.5) - 0.8, segDist(x, y, 9.5, 13, 14.5, 13) - 0.8));
    if (std.mem.eql(u8, name, "hammer")) return @min(segDist(x, y, 5, 19, 14, 10) - 1.3, segDist(x, y, 10, 6, 17.5, 13.5) - 1.8);
    if (std.mem.eql(u8, name, "bubble.left.and.bubble.right")) return @min(@abs(roundedBox(x - 9.5, y - 10, 6, 4.5, 2.5)) - 0.85, @abs(roundedBox(x - 15, y - 14.5, 5.5, 4, 2.2)) - 0.85);
    if (std.mem.eql(u8, name, "lock.shield")) return @min(@abs(roundedBox(x - 12, y - 12, 7.5, 8.5, 3.5)) - 0.9, segDist(x, y, 12, 9.5, 12, 14.5) - 1.0);
    if (std.mem.eql(u8, name, "externaldrive")) return @min(@abs(roundedBox(x - 12, y - 12, 8.5, 5, 2)) - 0.9, hypot(x - 17, y - 12) - 1.1);
    if (std.mem.eql(u8, name, "cup.and.saucer.fill")) return @min(roundedBox(x - 11, y - 11, 5.5, 4.5, 2), segDist(x, y, 4, 18, 18, 18) - 1.0);
    if (std.mem.eql(u8, name, "powerplug.fill")) return @min(roundedBox(x - 12, y - 13, 4.5, 4, 2), @min(segDist(x, y, 9.5, 5, 9.5, 9) - 0.9, segDist(x, y, 14.5, 5, 14.5, 9) - 0.9));
    if (std.mem.eql(u8, name, "square.grid.3x3.fill")) {
        var d: f32 = 1e6;
        inline for ([3]f32{ 6, 12, 18 }) |gy| inline for ([3]f32{ 6, 12, 18 }) |gx| {
            d = @min(d, roundedBox(x - gx, y - gy, 2.1, 2.1, 0.7));
        };
        return d;
    }
    return @abs(roundedBox(x - 12, y - 12, 7, 7, 2)) - 0.9;
}
fn drawFallbackIcon(comptime is16: bool, bytes: []u8, stride: usize, ic: MissingIcon, scale: f32, b: [4]usize) void {
    const inv = 1 / scale;
    const side = @max(1, @min(ic.rect[2], ic.rect[3]));
    const ox = ic.rect[0] + (ic.rect[2] - side) * 0.5;
    const oy = ic.rect[1] + (ic.rect[3] - side) * 0.5;
    const to24 = 24.0 / side;
    const aa = 0.7 * to24 * inv;
    const clip_simple = ic.clip_round <= 0;
    for (b[1]..b[3]) |y| {
        const wy = (@as(f32, @floatFromInt(y)) + 0.5) * inv;
        const ny = (wy - oy) * to24;
        for (b[0]..b[2]) |x| {
            const wx = (@as(f32, @floatFromInt(x)) + 0.5) * inv;
            var a = ic.color[3] * (1 - smoothstep(-aa, aa, iconSdf(ic.name, (wx - ox) * to24, ny)));
            if (!clip_simple) a *= clipCover(ic.clip, ic.clip_round, wx, wy, inv);
            if (a > 0) blendFloat(is16, bytes, stride, y, x, ic.color[0] * a, ic.color[1] * a, ic.color[2] * a, a);
        }
    }
}

fn surfaceOf(obj: objc.Object) ?*Surface {
    return objc.getZig(Surface, obj);
}
fn yes(_: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    return objc.YES;
}
fn yes1(_: objc.Object, _: objc.SEL, _: ?objc.Object) callconv(.c) objc.BOOL {
    return objc.YES;
}
fn mouseDown(obj: objc.Object, _: objc.SEL, event: objc.Object) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    _ = objc.msg(objc.BOOL, s.window.nswindow, "makeFirstResponder:", .{obj});
    s.setMouse(event);
    const pt = s.tester.ctx.input.mouse;
    if (pt.y >= 12 and pt.y <= 32) {
        for (lights, 0..) |l, idx| {
            const dx = pt.x - l.x;
            const dy = pt.y - l.y;
            if (dx * dx + dy * dy <= 64) {
                if (idx == 0) objc.msg(void, s.window.nswindow, "close", .{}) else if (idx == 1) objc.msg(void, s.window.nswindow, "miniaturize:", .{@as(?objc.Object, null)}) else objc.msg(void, s.window.nswindow, "zoom:", .{@as(?objc.Object, null)});
                return;
            }
        }
    }
    s.tester.ctx.updateHot();
    s.tester.ctx.input.click_count = @intCast(objc.msg(objc.NSInteger, event, "clickCount", .{}));
    s.tester.ctx.pointerDown();
    s.frame();
}
fn mouseUp(obj: objc.Object, _: objc.SEL, event: objc.Object) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    s.setMouse(event);
    s.tester.ctx.updateHot();
    s.tester.ctx.pointerUp();
    s.frame();
}
fn mouseDragged(obj: objc.Object, _: objc.SEL, event: objc.Object) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    s.setMouse(event);
    s.tester.ctx.updateHot();
    s.frame();
}
fn mouseMoved(obj: objc.Object, _: objc.SEL, event: objc.Object) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    s.setMouse(event);
    const before = s.tester.ctx.hot;
    s.tester.ctx.updateHot();
    if (s.tester.ctx.hot != before or s.tester.ctx.wants_moves) return s.frame();
    const over = s.tester.ctx.pointerOverText();
    if (over != s.tester.ctx.cursor_text) {
        s.tester.ctx.cursor_text = over;
        s.updateCursor();
    }
}
fn mouseExited(obj: objc.Object, _: objc.SEL, _: objc.Object) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    s.tester.ctx.input.mouse = .{ .x = -1e6, .y = -1e6 };
    if (s.tester.ctx.hot != 0) {
        s.tester.ctx.updateHot();
        s.frame();
    }
}
fn scrollWheel(obj: objc.Object, _: objc.SEL, event: objc.Object) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    s.setMouse(event);
    var dy: f32 = @floatCast(objc.msg(f64, event, "scrollingDeltaY", .{}));
    if (!objc.msg(objc.BOOL, event, "hasPreciseScrollingDeltas", .{})) dy *= 12;
    if (s.tester.ctx.applyScroll(dy)) {
        s.frame();
        s.tester.ctx.updateHot();
    } else if (s.tester.ctx.wants_wheel) {
        s.tester.ctx.input.scroll = .{ .y = dy };
        s.frame();
    }
}
fn keyDown(obj: objc.Object, _: objc.SEL, event: objc.Object) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    const code = objc.msg(u16, event, "keyCode", .{});
    const flags = objc.msg(objc.NSUInteger, event, "modifierFlags", .{});
    const in = &s.tester.ctx.input;
    in.cmd = flags & (1 << 20) != 0;
    in.shift = flags & (1 << 17) != 0;
    in.ctrl = flags & (1 << 18) != 0;
    in.alt = flags & (1 << 19) != 0;
    const ign = objc.fromNSString(objc.msg(?objc.Object, event, "charactersIgnoringModifiers", .{}));
    if (ign.len > 0) {
        const cp = std.unicode.utf8Decode(ign[0..(std.unicode.utf8ByteSequenceLength(ign[0]) catch 1)]) catch 0;
        const k: u21 = if (cp < 128) std.ascii.toLower(@intCast(cp)) else cp;
        if (in.cmd or in.ctrl or in.alt or k == 0xF700 or k == 0xF701 or k == '\t' or k == 0x1b) {
            s.tester.ctx.shortcut_taken = false;
            in.shortcut = .{ .key = k, .cmd = in.cmd, .ctrl = in.ctrl, .alt = in.alt, .shift = in.shift };
            s.frame();
            in.shortcut = null;
            if (s.tester.ctx.shortcut_taken) return;
        }
    }
    if (s.tester.ctx.focused_text != null) {
        s.collecting = true;
        objc.msg(void, s.nsview, "interpretKeyEvents:", .{objc.msg(objc.Object, objc.class("NSArray"), "arrayWithObject:", .{event})});
        s.collecting = false;
        s.flushOps();
        return;
    }
    in.key = switch (code) {
        51 => .backspace,
        117 => .delete,
        123 => .left,
        124 => .right,
        125 => .down,
        126 => .up,
        115 => .home,
        119 => .end,
        36, 76 => .enter,
        48 => .tab,
        53 => .escape,
        116 => .page_up,
        121 => .page_down,
        else => null,
    };
    var buf: [64]u8 = undefined;
    var n: usize = 0;
    if (in.key == null and !in.cmd and !in.ctrl) {
        const chars = objc.fromNSString(objc.msg(?objc.Object, event, "characters", .{}));
        var i: usize = 0;
        while (i < chars.len) {
            const len = std.unicode.utf8ByteSequenceLength(chars[i]) catch 1;
            const seq = chars[i..@min(chars.len, i + len)];
            if (seq[0] >= 0x20 and seq[0] != 0x7f and !(seq.len == 3 and seq[0] == 0xef and seq[1] >= 0x9c and seq[1] <= 0x9f) and n + seq.len <= buf.len) {
                @memcpy(buf[n .. n + seq.len], seq);
                n += seq.len;
            }
            i += len;
        }
    }
    in.chars = buf[0..n];
    if (in.key != null or n > 0) s.frame();
}
fn paste(obj: objc.Object, _: objc.SEL, _: ?objc.Object) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    s.tester.ctx.shortcut_taken = false;
    s.tester.ctx.input.shortcut = .{ .key = 'v', .cmd = true };
    s.frame();
    s.tester.ctx.input.shortcut = null;
    if (s.tester.ctx.shortcut_taken) return;
    const bytes = objc.fromNSString(objc.msg(?objc.Object, objc.msg(objc.Object, objc.class("NSPasteboard"), "generalPasteboard", .{}), "stringForType:", .{objc.nsString("public.utf8-plain-text")}));
    s.pasted.clearRetainingCapacity();
    s.pasted.appendSlice(s.gpa, bytes) catch return;
    for (s.pasted.items) |*ch| if (ch.* == '\n' or ch.* == '\r') {
        ch.* = ' ';
    };
    if (s.tester.ctx.focused_text != null) s.pushOp(.{ .insert = s.pasted.items });
}
fn setFrameSize(obj: objc.Object, _: objc.SEL, size: objc.CGSize) callconv(.c) void {
    objc.msgSuper(void, obj, objc.class("NSView"), "setFrameSize:", .{size});
    if (surfaceOf(obj)) |s| {
        s.updateGeometry();
        s.frame();
    }
}
fn backingChanged(obj: objc.Object, _: objc.SEL) callconv(.c) void {
    if (surfaceOf(obj)) |s| {
        s.updateGeometry();
        s.frame();
    }
}
fn updateTrackingAreas(obj: objc.Object, _: objc.SEL) callconv(.c) void {
    objc.msgSuper(void, obj, objc.class("NSView"), "updateTrackingAreas", .{});
    const s = surfaceOf(obj) orelse return;
    if (s.tracking) |tr| {
        objc.msg(void, obj, "removeTrackingArea:", .{tr});
        objc.release(tr);
    }
    const area = objc.msg(objc.Object, objc.alloc("NSTrackingArea"), "initWithRect:options:owner:userInfo:", .{ objc.CGRect{}, @as(objc.NSUInteger, 0x01 | 0x02 | 0x80 | 0x200), obj, @as(?objc.Object, null) });
    objc.msg(void, obj, "addTrackingArea:", .{area});
    s.tracking = area;
}
const NSRange = extern struct { location: usize, length: usize };
const not_found: usize = @as(usize, std.math.maxInt(isize));
fn stringOf(obj: objc.Object) []const u8 {
    return objc.fromNSString(if (objc.msg(objc.BOOL, obj, "isKindOfClass:", .{objc.class("NSAttributedString")})) objc.msg(?objc.Object, obj, "string", .{}) else obj);
}
fn insertText(obj: objc.Object, _: objc.SEL, str: objc.Object, _: NSRange) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    const t = stringOf(str);
    if (t.len == 1 and (t[0] < 0x20 or t[0] == 0x7f)) return;
    s.pushOp(.{ .insert = s.op_arena.allocator().dupe(u8, t) catch "" });
}
fn setMarkedText(obj: objc.Object, _: objc.SEL, str: objc.Object, sel: NSRange, _: NSRange) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    const duped = s.op_arena.allocator().dupe(u8, stringOf(str)) catch "";
    s.pushOp(.{ .set_marked = .{ .text = duped, .sel_start = @min(sel.location, duped.len), .sel_len = @min(sel.length, duped.len) } });
}
fn unmarkText(obj: objc.Object, _: objc.SEL) callconv(.c) void {
    if (surfaceOf(obj)) |s| s.pushOp(.unmark);
}
fn hasMarkedText(obj: objc.Object, _: objc.SEL) callconv(.c) objc.BOOL {
    return if (surfaceOf(obj)) |s| (if (s.tester.ctx.focused_text) |ft| ft.marked != null else false) else false;
}
fn markedRange(obj: objc.Object, _: objc.SEL) callconv(.c) NSRange {
    if (surfaceOf(obj)) |s| if (s.tester.ctx.focused_text) |ft| if (ft.marked) |m| return .{ .location = m[0], .length = m[1] - m[0] };
    return .{ .location = not_found, .length = 0 };
}
fn selectedRange(obj: objc.Object, _: objc.SEL) callconv(.c) NSRange {
    if (surfaceOf(obj)) |s| if (s.tester.ctx.focused_text) |ft| return .{ .location = @min(ft.caret, ft.anchor), .length = @max(ft.caret, ft.anchor) - @min(ft.caret, ft.anchor) };
    return .{ .location = 0, .length = 0 };
}
fn validAttributes(_: objc.Object, _: objc.SEL) callconv(.c) objc.Object {
    return objc.msg(objc.Object, objc.class("NSArray"), "array", .{});
}
fn attributedSubstring(_: objc.Object, _: objc.SEL, _: NSRange, _: ?*NSRange) callconv(.c) ?objc.Object {
    return null;
}
fn firstRect(obj: objc.Object, _: objc.SEL, _: NSRange, _: ?*NSRange) callconv(.c) objc.CGRect {
    const s = surfaceOf(obj) orelse return .{};
    const ft = s.tester.ctx.focused_text orelse return .{};
    const wr = objc.msg(objc.CGRect, obj, "convertRect:toView:", .{ objc.CGRect{ .origin = .{ .x = ft.caret_rect.x, .y = ft.caret_rect.y }, .size = .{ .width = ft.caret_rect.w, .height = ft.caret_rect.h } }, @as(?objc.Object, null) });
    return objc.msg(objc.CGRect, s.window.nswindow, "convertRectToScreen:", .{wr});
}
fn characterIndex(_: objc.Object, _: objc.SEL, _: objc.CGPoint) callconv(.c) objc.NSUInteger {
    return not_found;
}
fn doCommand(obj: objc.Object, _: objc.SEL, selector: objc.SEL) callconv(.c) void {
    const s = surfaceOf(obj) orelse return;
    const name = std.mem.span(sel_getName(selector));
    const map = [_]struct { []const u8, ui.Command }{
        .{ "deleteBackward:", .delete_backward },
        .{ "deleteForward:", .delete_forward },
        .{ "deleteWordBackward:", .delete_word_backward },
        .{ "deleteToBeginningOfLine:", .delete_to_line_start },
        .{ "moveLeft:", .move_left },
        .{ "moveRight:", .move_right },
        .{ "moveToBeginningOfLine:", .move_line_start },
        .{ "moveToEndOfLine:", .move_line_end },
        .{ "insertNewline:", .insert_newline },
        .{ "insertTab:", .insert_tab },
        .{ "cancelOperation:", .cancel },
        .{ "selectAll:", .select_all },
    };
    for (map) |e| if (std.mem.eql(u8, name, e[0])) {
        s.pushOp(.{ .command = e[1] });
        break;
    };
}
fn copyAction(obj: objc.Object, _: objc.SEL, _: ?objc.Object) callconv(.c) void {
    if (surfaceOf(obj)) |s| s.pushOp(.{ .command = .copy });
}
fn cutAction(obj: objc.Object, _: objc.SEL, _: ?objc.Object) callconv(.c) void {
    if (surfaceOf(obj)) |s| s.pushOp(.{ .command = .cut });
}
fn selectAllAction(obj: objc.Object, _: objc.SEL, _: ?objc.Object) callconv(.c) void {
    if (surfaceOf(obj)) |s| s.pushOp(.{ .command = .select_all });
}
const view_methods = [_]objc.Method{
    .{ .name = "isFlipped", .imp = &yes, .types = "c@:" },
    .{ .name = "acceptsFirstResponder", .imp = &yes, .types = "c@:" },
    .{ .name = "acceptsFirstMouse:", .imp = &yes1, .types = "c@:@" },
    .{ .name = "mouseDown:", .imp = &mouseDown, .types = "v@:@" },
    .{ .name = "mouseUp:", .imp = &mouseUp, .types = "v@:@" },
    .{ .name = "mouseDragged:", .imp = &mouseDragged, .types = "v@:@" },
    .{ .name = "mouseMoved:", .imp = &mouseMoved, .types = "v@:@" },
    .{ .name = "mouseExited:", .imp = &mouseExited, .types = "v@:@" },
    .{ .name = "scrollWheel:", .imp = &scrollWheel, .types = "v@:@" },
    .{ .name = "keyDown:", .imp = &keyDown, .types = "v@:@" },
    .{ .name = "paste:", .imp = &paste, .types = "v@:@" },
    .{ .name = "copy:", .imp = &copyAction, .types = "v@:@" },
    .{ .name = "cut:", .imp = &cutAction, .types = "v@:@" },
    .{ .name = "selectAll:", .imp = &selectAllAction, .types = "v@:@" },
    .{ .name = "setFrameSize:", .imp = &setFrameSize, .types = "v@:{CGSize=dd}" },
    .{ .name = "viewDidChangeBackingProperties", .imp = &backingChanged, .types = "v@:" },
    .{ .name = "viewDidChangeEffectiveAppearance", .imp = &backingChanged, .types = "v@:" },
    .{ .name = "updateTrackingAreas", .imp = &updateTrackingAreas, .types = "v@:" },
    .{ .name = "insertText:replacementRange:", .imp = &insertText, .types = "v@:@{_NSRange=QQ}" },
    .{ .name = "setMarkedText:selectedRange:replacementRange:", .imp = &setMarkedText, .types = "v@:@{_NSRange=QQ}{_NSRange=QQ}" },
    .{ .name = "unmarkText", .imp = &unmarkText, .types = "v@:" },
    .{ .name = "hasMarkedText", .imp = &hasMarkedText, .types = "c@:" },
    .{ .name = "markedRange", .imp = &markedRange, .types = "{_NSRange=QQ}@:" },
    .{ .name = "selectedRange", .imp = &selectedRange, .types = "{_NSRange=QQ}@:" },
    .{ .name = "validAttributesForMarkedText", .imp = &validAttributes, .types = "@@:" },
    .{ .name = "attributedSubstringForProposedRange:actualRange:", .imp = &attributedSubstring, .types = "@@:{_NSRange=QQ}^{_NSRange=QQ}" },
    .{ .name = "firstRectForCharacterRange:actualRange:", .imp = &firstRect, .types = "{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}" },
    .{ .name = "characterIndexForPoint:", .imp = &characterIndex, .types = "Q@:{CGPoint=dd}" },
    .{ .name = "doCommandBySelector:", .imp = &doCommand, .types = "v@::" },
};

fn glyphTestInstance(x: f32, y: f32) Instance {
    var inst = std.mem.zeroes(Instance);
    inst.kind = 1;
    inst.rect = .{ x, y, 1, 1 };
    inst.uv = .{ 2.0 / 8.0, 2.0 / 8.0, 4.0 / 8.0, 4.0 / 8.0 };
    inst.clip = .{ 0, 0, 100, 100 };
    inst.color = .{ 1, 1, 1, 1 };
    return inst;
}

fn inkedOutside(bytes: []const u8, side: usize, box: [4]usize) usize {
    var n: usize = 0;
    for (0..side) |y| for (0..side) |x| {
        if (x >= box[0] and x < box[2] and y >= box[1] and y < box[3]) continue;
        if (bytes[(y * side + x) * 4 + 3] != 0 or bytes[(y * side + x) * 4] != 0) n += 1;
    };
    return n;
}

test "a glyph draws only inside its own box even when the dirty area grows past it" {
    const side = 8;
    var atlas: [64]u8 = @splat(255);
    var bytes: [side * side * 4]u8 = @splat(0);
    const inst = glyphTestInstance(1, 1);
    drawGlyph(false, &bytes, side * 4, &inst, &atlas, 8, 2, .{ 0, 0, 6, 6 });
    try std.testing.expectEqual(@as(usize, 0), inkedOutside(&bytes, side, .{ 2, 2, 4, 4 }));
}

test "a glyph samples only its own atlas cell, never the glyph beside it" {
    const side = 8;
    var atlas: [64]u8 = @splat(255);
    for (2..4) |y| for (2..4) |x| {
        atlas[y * 8 + x] = 0;
    };
    var bytes: [side * side * 4]u8 = @splat(0);
    const inst = glyphTestInstance(1.25, 1.25);
    drawGlyph(false, &bytes, side * 4, &inst, &atlas, 8, 2, .{ 0, 0, 7, 7 });
    try std.testing.expectEqual(@as(usize, 0), inkedOutside(&bytes, side, .{ 0, 0, 0, 0 }));
}

test "a quad drawn with spans matches the quad shaded pixel by pixel" {
    const w = 160;
    const h = 120;
    const scale: f32 = 2;
    const cases = [_]struct { rect: [4]f32, radius: f32, border: f32, alpha: f32 }{
        .{ .rect = .{ 4, 5, 60, 40 }, .radius = 18, .border = 0.5, .alpha = 1 },
        .{ .rect = .{ 3.3, 7.7, 50.2, 30.1 }, .radius = 6, .border = 0, .alpha = 0.022 },
        .{ .rect = .{ 10, 10, 40, 30 }, .radius = 0, .border = 1, .alpha = 1 },
        .{ .rect = .{ 2.25, 4.5, 70, 20 }, .radius = 12, .border = 0.5, .alpha = 0 },
        .{ .rect = .{ 5, 5, 30, 30 }, .radius = 15, .border = 2, .alpha = 0.6 },
    };
    for (cases) |cs| {
        var inst = std.mem.zeroes(Instance);
        inst.rect = cs.rect;
        inst.radius = cs.radius;
        inst.border_width = cs.border;
        inst.border_color = .{ 0.2, 0.3, 0.4, 0.8 };
        inst.color = .{ 0.9, 0.5, 0.1, cs.alpha };
        inst.clip = .{ -1e6, -1e6, 1e6, 1e6 };
        var fast: [w * h * 4]u8 = undefined;
        for (0..w * h) |i| fast[i * 4 ..][0..4].* = .{ 200, 190, 180, 255 };
        var slow = fast;
        drawQuad(false, &fast, w * 4, &inst, scale, .{ 0, 0, w, h });
        const inv = 1 / scale;
        const hw = inst.rect[2] * 0.5;
        const hh = inst.rect[3] * 0.5;
        const r = @min(inst.radius, @min(hw, hh));
        for (0..h) |y| for (0..w) |x| {
            shadeQuadPx(false, &slow, w * 4, y, x, (@as(f32, @floatFromInt(y)) + 0.5) * inv, inv, inst.rect[0] + hw, inst.rect[1] + hh, hw, hh, r, 0.5 * inv, cs.border > 0, true, &inst);
        };
        var worst: u8 = 0;
        for (fast, slow) |a, b| worst = @max(worst, if (a > b) a - b else b - a);
        try std.testing.expect(worst <= 2);
    }
}
