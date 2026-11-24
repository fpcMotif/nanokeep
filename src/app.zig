const std = @import("std");
const nanoui = @import("nanoui");
const surface = @import("surface.zig");
const procs = @import("procs.zig");
const groups = @import("groups.zig");
const cleaner = @import("cleaner.zig");
const apps = @import("apps.zig");
const fuzzy = @import("fuzzy.zig");
const fda = @import("fda.zig");
const metrics = @import("metrics.zig");
const machine = @import("machine.zig");
const iokit = @import("iokit.zig");
const usage = @import("usage.zig");
const assert = std.debug.assert;

extern "c" fn time(t: ?*i64) i64;

pub const interval = 2.0;
pub const hidden_interval = 10.0;
const min_wait = 0.05;
const second_sample_after = 0.6;
const max_awake = 32;
pub const quit_grace = 5.0;
pub const quit_poll = 0.1;
const max_leaving = 8;
const max_reader_cycles: u32 = std.math.maxInt(u32);
const max_cond_waits: u32 = std.math.maxInt(u32);

pub const Leaving = struct {
    pid: i32,
    start: u64,
    force: bool,
    selection: Selection,
    since: ?f64 = null,
    name: [48]u8 = @splat(0),
};
pub const never_sampled = -std.math.inf(f64);
const no_selection = "the process";

pub const window_w = 1100;
pub const window_h = 720;
pub const min_window_w = 860;
pub const min_window_h = 520;

pub const Page = enum { overview, processes, cpu, memory, gpu, disk, network, energy, apps, cleanup, about };

pub const Range = enum {
    m1,
    m5,
    m15,
    h1,

    pub fn seconds(r: Range) f64 {
        return switch (r) {
            .m1 => std.time.s_per_min,
            .m5 => 5 * std.time.s_per_min,
            .m15 => 15 * std.time.s_per_min,
            .h1 => std.time.s_per_hour,
        };
    }

    pub fn title(r: Range) []const u8 {
        return switch (r) {
            .m1 => "1m",
            .m5 => "5m",
            .m15 => "15m",
            .h1 => "1h",
        };
    }
};

pub const AppSort = enum { name, version, size, kind, opened, source };

pub const Selection = struct { group: u64, pid: ?i32 = null };

pub const App = struct {
    gpa: std.mem.Allocator,
    sampler: procs.Sampler,
    cleaner: cleaner.Cleaner,
    inventory: apps.Inventory,
    table: groups.Table,
    everyone: groups.Table,
    metrics: metrics.Metrics,
    machine: machine.Machine = .{},
    usage: usage.Ledger,
    toaster: nanoui.kit.Toaster,
    page: Page = .overview,
    range: Range = .h1,
    awake: [max_awake]iokit.Assertion = undefined,
    awake_count: usize = 0,
    everyone_dirty: bool = false,
    show_serial: bool = false,
    live: bool = true,
    last: f64 = never_sampled,
    show: usize = @backingInt(groups.Show.mine),
    sort: groups.Sort = .memory,
    reversed: bool = false,
    query: nanoui.ui.TextBuffer = .{},
    expanded_groups: std.AutoHashMapUnmanaged(u64, void) = .empty,
    selected: ?Selection = null,
    confirm_quit: bool = false,
    force: bool = false,
    confirm_clean: bool = false,
    expanded: [cleaner.specs.len]bool = @splat(false),
    app_query: nanoui.ui.TextBuffer = .{},
    app_sort: AppSort = .name,
    app_reversed: bool = false,
    app_rows: std.ArrayList(u32) = .empty,
    app_ranks: std.ArrayList(i32) = .empty,
    app_selected: ?usize = null,
    app_selected_generation: u64 = 0,
    confirm_uninstall: bool = false,
    rebuilds: usize = 0,
    table_key: u64 = 0,
    apps_key: u64 = 0,
    apps_version: u64 = 0,
    expanded_version: u64 = 0,
    window: ?*surface.Window = null,
    clock: ?*const fn () f64 = null,
    send: *const fn (c_int, c_int) callconv(.c) c_int = procs.sendKill,
    trash_app: cleaner.TrashFn = nanoui.shell.trash,
    terminate_app: *const fn (i32, []const u8) bool = terminateApp,
    alive: *const fn (i32, u64) bool = procs.alive,
    async_sampling: bool = false,
    reader: ?*Reader = null,
    leaving: [max_leaving]Leaving = undefined,
    leaving_count: usize = 0,
    guide: ?fda.Guide = null,
    access_fn: *const fn (*App) void = beginGuide,

    pub fn init(gpa: std.mem.Allocator, home: [:0]const u8, tmpdir: []const u8, app_dirs: []const []const u8) App {
        var a: App = undefined;
        a.initInPlace(gpa, home, tmpdir, app_dirs);
        return a;
    }

    pub fn initInPlace(a: *App, gpa: std.mem.Allocator, home: [:0]const u8, tmpdir: []const u8, app_dirs: []const []const u8) void {
        assert(home.len > 0);
        a.* = .{
            .gpa = gpa,
            .sampler = .init(gpa, home),
            .cleaner = .init(gpa, home, tmpdir),
            .inventory = .{ .gpa = gpa, .dirs = app_dirs },
            .table = .{ .gpa = gpa },
            .everyone = .{ .gpa = gpa },
            .metrics = .init(),
            .usage = .{ .gpa = gpa, .home = home },
            .toaster = .{ .gpa = gpa },
        };
        assert(a.leaving_count == 0);
    }

    pub fn listen(a: *App) void {
        a.cleaner.on_change = .{ .ctx = a, .func = changed };
        a.inventory.on_change = .{ .ctx = a, .func = inventoryChanged };
        a.machine.on_change = .{ .ctx = a, .func = redraw };
    }

    pub fn deinit(a: *App) void {
        if (a.reader) |r| r.close();
        a.reader = null;
        if (a.guide) |*g| g.deinit();
        a.machine.deinit();
        a.metrics.deinit();
        a.everyone.deinit();
        a.app_rows.deinit(a.gpa);
        a.app_ranks.deinit(a.gpa);
        a.expanded_groups.deinit(a.gpa);
        a.table.deinit();
        a.toaster.deinit();
        if (a.usage.dirty) a.usage.save() catch {};
        a.usage.deinit();
        a.inventory.deinit();
        a.cleaner.deinit();
        a.sampler.deinit();
    }

    pub fn now(_: *const App) i64 {
        return time(null);
    }

    fn changed(ctx: *anyopaque) void {
        const a: *App = @ptrCast(@alignCast(ctx));
        a.reportClean();
        if (a.window) |w| w.redraw();
    }

    fn noteUsage(a: *App) void {
        const t = a.now();
        a.usage.observe(a.sampler.procs.items, t);
        if (a.usage.apply(a.inventory.apps.items) and a.app_sort == .opened) a.apps_version += 1;
        if (a.usage.dirty and t - a.usage.saved_at >= usage.save_every) {
            a.usage.save() catch {};
            a.usage.saved_at = t;
        }
    }

    fn inventoryChanged(ctx: *anyopaque) void {
        const a: *App = @ptrCast(@alignCast(ctx));
        if (a.app_selected_generation != a.inventory.generation) a.app_selected = null;
        _ = a.usage.apply(a.inventory.apps.items);
        a.apps_version += 1;
        changed(ctx);
    }

    fn redraw(ctx: *anyopaque) void {
        const a: *App = @ptrCast(@alignCast(ctx));
        if (a.window) |w| w.redraw();
    }

    pub fn reportClean(a: *App) void {
        const r = a.cleaner.last orelse return;
        a.cleaner.last = null;
        var b1: [32]u8 = undefined;
        var b2: [32]u8 = undefined;
        var msg: [160]u8 = undefined;
        const text = if (r.deleted > 0)
            std.fmt.bufPrint(&msg, "Moved {s} to the Trash, removed {s} for good.", .{ procs.bytes(&b1, r.moved), procs.bytes(&b2, r.deleted) }) catch ""
        else
            std.fmt.bufPrint(&msg, "Moved {s} to the Trash. Empty the Trash to free it.", .{procs.bytes(&b1, r.moved)}) catch "";
        a.toaster.push(.{ .status = if (r.failed > 0) .warning else .success, .title = if (r.failed > 0) "Cleaned, with some left" else "Cleaned", .message = text });
    }

    fn showsThreads(a: *const App) bool {
        return a.page == .processes or a.page == .cpu;
    }

    pub fn tick(a: *App, t: f64) f32 {
        assert(a.leaving_count <= max_leaving);
        a.settleQuits(t);
        const wanted = a.showsThreads();
        if (wanted and !a.sampler.count_threads) a.last = never_sampled;
        a.sampler.count_threads = wanted;
        if (a.live and t - a.last >= interval) a.sample(t);
        a.refreshForPage();
        const wait = @max(min_wait, interval - (t - a.last));
        const next_wait: f32 = @floatCast(if (a.leaving_count > 0) @min(wait, quit_poll) else wait);
        assert(next_wait >= min_wait);
        return next_wait;
    }

    fn settleQuits(a: *App, t: f64) void {
        assert(a.leaving_count <= max_leaving);
        var i: usize = 0;
        for (0..max_leaving) |_| {
            if (i >= a.leaving_count) break;
            const l = &a.leaving[i];
            const since = l.since orelse t;
            l.since = since;
            const gone = !a.alive(l.pid, l.start);
            if (!gone and t - since < quit_grace) {
                i += 1;
                continue;
            }
            if (gone) a.last = never_sampled else a.stillRunning(l);
            a.leaving[i] = a.leaving[a.leaving_count - 1];
            a.leaving_count -= 1;
        }
        assert(a.leaving_count <= max_leaving);
    }

    fn stillRunning(a: *App, l: *const Leaving) void {
        assert(l.pid > 0);
        const name = std.mem.sliceTo(&l.name, 0);
        var msg: [160]u8 = undefined;
        if (l.force) {
            a.toaster.push(.{ .status = .danger, .title = std.fmt.bufPrint(&msg, "Couldn't force quit {s}", .{name}) catch "Couldn't force quit", .message = "macOS did not stop it." });
            return;
        }
        a.toaster.push(.{ .status = .warning, .title = std.fmt.bufPrint(&msg, "{s} is still running", .{name}) catch "Still running", .message = "It may be asking you to save. Force Quit stops it at once.", .duration = 8 });
        if (a.selected == null) a.selected = l.selection;
    }

    pub fn heartbeat(a: *App, t: f64) void {
        if (a.live and t - a.last >= hidden_interval) a.sample(t);
    }

    fn sample(a: *App, t: f64) void {
        if (a.async_sampling) if (a.readerThread()) |r| {
            r.request(t, a.sampler.count_threads);
            a.last = t;
            return;
        };
        a.sampler.sample(t);
        a.sampled(&a.sampler.reading.sys, t);
    }

    fn readerThread(a: *App) ?*Reader {
        if (a.reader) |r| return r;
        const r = a.gpa.create(Reader) catch return null;
        r.* = .{ .gpa = a.gpa, .app = a, .reading = .{ .gpa = a.gpa, .home = a.sampler.home } };
        r.thread = std.Thread.spawn(.{}, Reader.work, .{r}) catch {
            a.gpa.destroy(r);
            return null;
        };
        a.reader = r;
        return r;
    }

    pub fn finishSample(a: *App, reading: *const procs.Reading, t: f64) void {
        a.sampler.applyWith(reading.items.items, &reading.sys, t);
        a.sampled(&reading.sys, t);
    }

    fn needsEveryone(a: *const App) bool {
        return switch (a.page) {
            .overview, .cpu, .memory, .disk, .energy => true,
            else => false,
        };
    }

    fn sampled(a: *App, sys: *const metrics.SysSnapshot, t: f64) void {
        a.metrics.applySnapshot(sys, t, a.sampler.system.power);
        const n = @min(sys.awake_count, a.awake.len);
        @memcpy(a.awake[0..n], sys.awake[0..n]);
        a.awake_count = n;
        if (a.needsEveryone()) {
            a.everyone.build(a.sampler.procs.items, .{ .show = .all, .sort = .memory, .uid = a.sampler.uid }, &no_expanded) catch {};
            a.everyone_dirty = false;
        } else a.everyone_dirty = true;
        a.noteUsage();
        a.last = t;
        if (a.sampler.samples == 1) a.last = t - interval + second_sample_after;
    }

    pub fn refresh(a: *App) void {
        if (a.tableKey() != a.table_key) a.order();
        if (a.appsKey() != a.apps_key) a.orderApps();
    }

    pub fn refreshForPage(a: *App) void {
        if ((a.page == .processes or a.selected != null) and a.tableKey() != a.table_key) a.order();
        if (a.page == .apps and a.appsKey() != a.apps_key) a.orderApps();
        if (a.everyone_dirty and a.needsEveryone()) {
            a.everyone.build(a.sampler.procs.items, .{ .show = .all, .sort = .memory, .uid = a.sampler.uid }, &no_expanded) catch {};
            a.everyone_dirty = false;
        }
    }

    fn tableKey(a: *const App) u64 {
        var h: std.hash.Wyhash = .init(0);
        h.update(std.mem.asBytes(&[_]u64{ a.sampler.samples, a.sampler.procs.items.len, a.show, @backingInt(a.sort), @intFromBool(a.reversed), a.expanded_version }));
        h.update(std.mem.trim(u8, a.query.text(), " "));
        return h.final();
    }

    fn appsKey(a: *const App) u64 {
        var h: std.hash.Wyhash = .init(0);
        const q = std.mem.trim(u8, a.app_query.text(), " ");
        const runs = if (q.len > 0) a.usage.runs else 0;
        h.update(std.mem.asBytes(&[_]u64{ a.apps_version, @backingInt(a.app_sort), @intFromBool(a.app_reversed), runs }));
        h.update(q);
        return h.final();
    }

    pub fn order(a: *App) void {
        a.rebuilds += 1;
        a.table_key = a.tableKey();
        a.table.build(a.sampler.procs.items, .{
            .show = @fromBackingInt(@intCast(a.show)),
            .sort = a.sort,
            .reversed = a.reversed,
            .query = std.mem.trim(u8, a.query.text(), " "),
            .uid = a.sampler.uid,
            .ledger = &a.usage,
            .now = a.now(),
        }, &a.expanded_groups) catch {};
    }

    pub fn selectRow(a: *App, g: *const groups.Group, pid: ?i32) void {
        const s: Selection = .{ .group = g.key, .pid = pid };
        if (a.selected != null and std.meta.eql(a.selected.?, s)) {
            a.selected = null;
            return;
        }
        a.selected = s;
        a.usage.pick(g.bundle);
    }

    pub fn selectApp(a: *App, index: usize) void {
        if (a.app_selected == index) {
            a.app_selected = null;
            return;
        }
        a.app_selected = index;
        a.app_selected_generation = a.inventory.generation;
        a.usage.pick(a.inventory.apps.items[index].path);
    }

    pub fn sortBy(a: *App, s: groups.Sort) void {
        if (a.sort == s) a.reversed = !a.reversed else {
            a.sort = s;
            a.reversed = false;
        }
    }

    pub fn toggleGroup(a: *App, key: u64) void {
        a.expanded_version += 1;
        if (a.expanded_groups.remove(key)) return;
        a.expanded_groups.put(a.gpa, key, {}) catch {};
    }

    pub fn orderApps(a: *App) void {
        a.rebuilds += 1;
        a.apps_key = a.appsKey();
        a.app_rows.clearRetainingCapacity();
        const q = std.mem.trim(u8, a.app_query.text(), " ");
        a.app_ranks.resize(a.gpa, a.inventory.apps.items.len) catch return;
        const t = a.now();
        for (a.inventory.apps.items, a.app_ranks.items, 0..) |info, *rank, i| {
            rank.* = 0;
            if (q.len > 0) rank.* = (fuzzy.score(q, info.name) orelse continue) + a.usage.boost(info.path, t);
            a.app_rows.append(a.gpa, @intCast(i)) catch return;
        }
        const Ctx = struct {
            list: []const apps.AppInfo,
            ranks: []const i32,
            sort: AppSort,
            reversed: bool,
            fn lt(c: @This(), x: u32, y: u32) bool {
                if (c.ranks[x] != c.ranks[y]) return c.ranks[x] > c.ranks[y];
                const p = c.list[x];
                const q2 = c.list[y];
                const ord: std.math.Order = switch (c.sort) {
                    .name => std.ascii.orderIgnoreCase(p.name, q2.name),
                    .version => std.mem.order(u8, p.version, q2.version),
                    .size => std.math.order(q2.size.bytes, p.size.bytes),
                    .kind => std.math.order(@backingInt(p.kind), @backingInt(q2.kind)),
                    .opened => std.math.order(q2.last_opened, p.last_opened),
                    .source => std.math.order(@intFromBool(q2.app_store), @intFromBool(p.app_store)),
                };
                if (ord == .eq) return std.ascii.orderIgnoreCase(p.name, q2.name) == .lt;
                return if (c.reversed) ord == .gt else ord == .lt;
            }
        };
        std.mem.sort(u32, a.app_rows.items, Ctx{ .list = a.inventory.apps.items, .ranks = a.app_ranks.items, .sort = a.app_sort, .reversed = a.app_reversed }, Ctx.lt);
    }

    pub fn sortAppsBy(a: *App, s: AppSort) void {
        if (a.app_sort == s) a.app_reversed = !a.app_reversed else {
            a.app_sort = s;
            a.app_reversed = false;
        }
        a.orderApps();
    }

    pub fn quitTargets(a: *App, out: *std.ArrayList(i32)) void {
        const sel = a.selected orelse return;
        if (sel.pid) |pid| {
            out.append(a.gpa, pid) catch {};
            return;
        }
        const g = a.table.group(sel.group) orelse return;
        a.table.pidsOf(g, a.sampler.procs.items, out) catch {};
    }

    pub fn selectionName(a: *App) []const u8 {
        const sel = a.selected orelse return no_selection;
        if (sel.pid) |pid| if (a.sampler.find(pid)) |p| return p.name;
        if (a.table.group(sel.group)) |g| return g.name;
        return no_selection;
    }

    pub fn quitSelected(a: *App) void {
        var pids: std.ArrayList(i32) = .empty;
        defer pids.deinit(a.gpa);
        var parents: std.ArrayList(i32) = .empty;
        defer parents.deinit(a.gpa);
        a.quitTargets(&pids);
        if (pids.items.len == 0) return;
        const sel = a.selected orelse return;
        const name = a.selectionName();
        for (pids.items) |pid| parents.append(a.gpa, a.sampler.parentOf(pid)) catch return;
        procs.rootsFirst(pids.items, parents.items);
        var failed: usize = 0;
        var why: []const u8 = "";
        var lead: ?i32 = if (a.force) null else a.askApp(sel.group, pids.items);
        if (lead == null) for (pids.items) |pid| {
            if (a.sampler.quit(pid, if (a.force) .force else .quit, a.send)) |_| {
                if (lead == null) lead = pid;
            } else |err| {
                if (err == error.Gone) continue;
                failed += 1;
                why = switch (err) {
                    error.NotYours => "It belongs to another user.",
                    error.Itself => "nanokeep can't quit itself here.",
                    error.Failed => "The process didn't take the signal.",
                    error.Protected => "macOS needs it running. Quitting it would log you out.",
                    error.Gone => unreachable,
                };
            }
        };
        if (lead) |pid| a.expectExit(pid, sel, name);
        var msg: [160]u8 = undefined;
        if (failed > 0) {
            const title = if (pids.items.len == 1) std.fmt.bufPrint(&msg, "Couldn't quit {s}", .{name}) else std.fmt.bufPrint(&msg, "Couldn't quit {d} of {d}", .{ failed, pids.items.len });
            a.toaster.push(.{ .status = .danger, .title = title catch "Couldn't quit", .message = why });
        } else {
            a.toaster.push(.{ .status = .success, .title = std.fmt.bufPrint(&msg, "{s} {s}", .{ if (a.force) "Force quit" else "Asked to quit", name }) catch "Quit" });
        }
        a.selected = null;
    }

    fn askApp(a: *App, group: u64, pids: []const i32) ?i32 {
        const g = a.table.group(group) orelse return null;
        if (g.bundle.len == 0) return null;
        for (pids) |pid| {
            a.sampler.mayQuit(pid) catch continue;
            if (a.terminate_app(pid, g.bundle)) return pid;
        }
        return null;
    }

    fn expectExit(a: *App, pid: i32, sel: Selection, name: []const u8) void {
        if (a.leaving_count == a.leaving.len) return;
        var l: Leaving = .{ .pid = pid, .start = a.sampler.startOf(pid), .force = a.force, .selection = sel };
        const n = @min(name.len, l.name.len - 1);
        @memcpy(l.name[0..n], name[0..n]);
        a.leaving[a.leaving_count] = l;
        a.leaving_count += 1;
    }

    pub fn requestAccess(a: *App) void {
        a.access_fn(a);
    }

    fn beginGuide(a: *App) void {
        if (a.guide == null) a.guide = .{ .home = a.sampler.home, .on_granted = .{ .ctx = a, .func = accessGranted } };
        a.guide.?.begin();
    }

    fn accessGranted(ctx: *anyopaque) void {
        const a: *App = @ptrCast(@alignCast(ctx));
        a.toaster.push(.{ .status = .success, .title = "Full Disk Access is on", .message = "Looking through Installers and the Trash now." });
        a.confirm_clean = false;
        a.cleaner.scan();
        if (a.window) |w| w.redraw();
    }

    pub fn selectedApp(a: *App) ?*apps.AppInfo {
        const i = a.app_selected orelse return null;
        if (a.inventory.listing != null or a.app_selected_generation != a.inventory.generation) return null;
        if (i >= a.inventory.apps.items.len) return null;
        return &a.inventory.apps.items[i];
    }

    pub fn appRunning(a: *const App, info: *const apps.AppInfo) bool {
        return a.sampler.running(info.path);
    }

    pub fn uninstallSelected(a: *App) void {
        const i = a.app_selected orelse return;
        const info = a.selectedApp() orelse return;
        var msg: [160]u8 = undefined;
        if (a.appRunning(info)) {
            a.toaster.push(.{ .status = .warning, .title = std.fmt.bufPrint(&msg, "{s} is open", .{info.name}) catch "It's open", .message = "Quit it first, then uninstall it." });
            return;
        }
        if (!a.trash_app(info.path)) {
            a.toaster.push(.{ .status = .danger, .title = std.fmt.bufPrint(&msg, "Couldn't move {s} to the Trash", .{info.name}) catch "Couldn't uninstall", .message = "macOS may ask an administrator's password for apps it installed." });
            return;
        }
        a.toaster.push(.{ .status = .success, .title = std.fmt.bufPrint(&msg, "Moved {s} to the Trash", .{info.name}) catch "Uninstalled", .message = "Its settings and data stay. You can put it back from the Trash." });
        a.app_selected = null;
        a.inventory.remove(i);
        a.orderApps();
    }
};

const no_expanded: std.AutoHashMapUnmanaged(u64, void) = .empty;

fn terminateApp(pid: i32, bundle: []const u8) bool {
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    const running = objc.msg(?objc.Object, objc.class("NSRunningApplication"), "runningApplicationWithProcessIdentifier:", .{@as(c_int, pid)}) orelse return false;
    const url = objc.msg(?objc.Object, running, "bundleURL", .{}) orelse return false;
    if (!std.mem.eql(u8, objc.fromNSString(objc.msg(?objc.Object, url, "path", .{})), bundle)) return false;
    return objc.msg(objc.BOOL, running, "terminate", .{});
}

const Reader = struct {
    gpa: std.mem.Allocator,
    app: *App,
    reading: procs.Reading,
    thread: ?std.Thread = null,
    mutex: std.c.pthread_mutex_t = std.c.PTHREAD_MUTEX_INITIALIZER,
    cond: std.c.pthread_cond_t = std.c.PTHREAD_COND_INITIALIZER,
    wanted: bool = false,
    stop: bool = false,
    count_threads: bool = true,
    posted: bool = false,
    busy: bool = false,
    orphan: bool = false,
    at: f64 = 0,
    again_at: ?f64 = null,

    fn request(r: *Reader, t: f64, count_threads: bool) void {
        if (r.busy) {
            r.again_at = t;
            return;
        }
        assert(!r.orphan);
        r.busy = true;
        _ = std.c.pthread_mutex_lock(&r.mutex);
        r.at = t;
        r.count_threads = count_threads;
        r.wanted = true;
        _ = std.c.pthread_cond_signal(&r.cond);
        _ = std.c.pthread_mutex_unlock(&r.mutex);
    }

    fn work(r: *Reader) void {
        for (0..max_reader_cycles) |_| {
            _ = std.c.pthread_mutex_lock(&r.mutex);
            for (0..max_cond_waits) |_| {
                if (r.wanted or r.stop) break;
                _ = std.c.pthread_cond_wait(&r.cond, &r.mutex);
            }
            const stop = r.stop;
            const wanted = r.wanted;
            const count_threads = r.count_threads;
            r.wanted = false;
            if (!stop and wanted) r.posted = true;
            _ = std.c.pthread_mutex_unlock(&r.mutex);
            if (stop) return;
            if (!wanted) continue;
            r.reading.read(count_threads);
            nanoui.objc.dispatchMain(r, arrived);
        }
        assert(r.stop);
    }

    fn arrived(ctx: ?*anyopaque) callconv(.c) void {
        assert(ctx != null);
        const r: *Reader = @ptrCast(@alignCast(ctx));
        if (r.orphan) return r.free();
        assert(r.busy);
        r.posted = false;
        r.busy = false;
        r.app.finishSample(&r.reading, r.at);
        if (r.again_at) |t| {
            r.again_at = null;
            r.request(t, r.app.sampler.count_threads);
        }
        if (r.app.window) |w| w.redraw();
    }

    fn close(r: *Reader) void {
        if (r.thread) |th| {
            _ = std.c.pthread_mutex_lock(&r.mutex);
            r.stop = true;
            _ = std.c.pthread_cond_signal(&r.cond);
            _ = std.c.pthread_mutex_unlock(&r.mutex);
            th.join();
        }
        if (r.posted) r.orphan = true else r.free();
    }

    fn free(r: *Reader) void {
        r.reading.deinit();
        r.gpa.destroy(r);
    }
};
