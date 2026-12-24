const std = @import("std");
const nanoui = @import("nanoui");
const surface = @import("surface.zig");
const app_mod = @import("app.zig");
const App = app_mod.App;
const assert = std.debug.assert;

extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;
extern "c" fn clock_gettime_nsec_np(clock: c_int) u64;

const CLOCK_MONOTONIC_RAW = 4;
const drain_steps_max = 60;

pub fn seconds() f64 {
    return @as(f64, @floatFromInt(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW))) / std.time.ns_per_s;
}

pub fn start(a: *App, app: *nanoui.App) !*surface.Window {
    assert(a.window == null);
    a.listen();
    a.clock = seconds;
    a.async_sampling = true;
    a.machine.read();
    a.machine.lookUpName();
    a.usage.load();
    nanoui.objc.dispatchMain(a, loadApps);
    nanoui.objc.dispatchMain(a, heartbeat);
    const w = try surface.Window.create(app, .{
        .title = "nanokeep",
        .width = app_mod.window_w,
        .height = app_mod.window_h,
        .min_width = app_mod.min_window_w,
        .min_height = app_mod.min_window_h,
        .visible = !app.flags.hidden,
        .content = .{ .view = .init(a, @import("view.zig").view) },
    });
    a.window = w;
    assert(a.window != null);
    return w;
}

fn loadApps(ctx: ?*anyopaque) callconv(.c) void {
    assert(ctx != null);
    const a: *App = @ptrCast(@alignCast(ctx));
    a.inventory.load();
}

fn heartbeat(ctx: ?*anyopaque) callconv(.c) void {
    assert(ctx != null);
    const a: *App = @ptrCast(@alignCast(ctx));
    a.heartbeat(seconds());
    nanoui.objc.dispatchAfter(@as(u64, @intFromFloat(app_mod.hidden_interval)) * std.time.ns_per_s, a, heartbeat);
}

fn snapshot(a: *App, app: *nanoui.App, path: []const u8) !void {
    assert(path.len > 0);
    assert(app.flags.hidden);
    var waited: f64 = 0;
    while (waited < app.flags.wait) : (waited += 0.05) nanoui.runFor(0.05);
    var t: nanoui.ui.Tester = undefined;
    const size: nanoui.ui.TesterOptions = .{
        .width = app_mod.window_w,
        .height = app_mod.window_h,
        .dark = app.flags.dark,
    };
    try t.init(app.gpa, .init(a, @import("view.zig").view), size);
    defer t.deinit();
    t.settle(2);
    try t.runScript(app.flags.script);
    try t.screenshot(path);
    for (0..drain_steps_max) |_| {
        if (!settling(a)) break;
        nanoui.runFor(0.05);
    }
    std.debug.print("nanokeep: wrote {s}\n", .{path});
}

fn settling(a: *const App) bool {
    if (a.reader) |r| if (r.busy) return true;
    const w = a.window orelse return false;
    const s = w.surface orelse return false;
    return s.tick_scheduled or s.rest_scheduled;
}

pub fn main(init: std.process.Init) !void {
    const home: [:0]const u8 = if (getenv("HOME")) |h| std.mem.span(h) else "/";
    const tmpdir: []const u8 = if (getenv("TMPDIR")) |t| std.mem.span(t) else "";
    assert(home.len > 0);

    const user_apps = try std.fmt.allocPrint(init.gpa, "{s}/Applications", .{home});
    defer init.gpa.free(user_apps);

    const app_dirs = [_][]const u8{ "/Applications", user_apps };

    const app = try nanoui.App.create(init, .{ .name = "nanokeep" });
    defer app.destroy();

    const a = try init.gpa.create(App);
    defer init.gpa.destroy(a);
    a.initInPlace(init.gpa, home, tmpdir, &app_dirs);
    defer a.deinit();

    const w = try start(a, app);
    defer w.destroy();
    if (app.flags.snapshot) |path| return snapshot(a, app, path);
    try app.run();
    assert(app.stopping or app.flags.snapshot != null or app.flags.generate_dir != null);
}
