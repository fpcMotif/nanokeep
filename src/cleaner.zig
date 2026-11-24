const std = @import("std");
const nanoui = @import("nanoui");
const walk = @import("walk.zig");
const run = @import("run.zig");
const worktree = @import("worktree.zig");
const objc = nanoui.objc;
const assert = std.debug.assert;

extern "c" fn clock_gettime_nsec_np(clock: c_int) u64;
extern "c" fn time(t: ?*i64) i64;
extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;

const Dir = @import("dir.zig").Dir;
const DT_DIR = @import("dir.zig").DT_DIR;
const DT_REG = @import("dir.zig").DT_REG;

const CLOCK_MONOTONIC_RAW = 4;
const F_OK = 0;
const stale_seconds = 3 * std.time.s_per_day;
const max_session_depth: u8 = 4;
const max_dir_entries: u32 = 1 << 16;
const rm_forever = [_][]const u8{ "/bin/rm", "-rf", "--" };
const forever_batch = 100;

pub const Kind = enum { caches, packages, developer, agents, installers, logs, temporary, trash };

pub const Filter = enum { any, not_apple, installer };

pub const SourceKind = enum { children, worktrees, temp, sessions };

const session_age = 30 * std.time.s_per_day;

fn minAge(kind: Kind) ?i64 {
    return switch (kind) {
        .temporary => stale_seconds,
        .agents => session_age,
        else => null,
    };
}

pub const Source = struct { dir: []const u8 = "", filter: Filter = .any, kind: SourceKind = .children };

pub const Spec = struct {
    kind: Kind,
    title: []const u8,
    desc: []const u8,
    note: []const u8,
    doing: []const u8,
    sources: []const Source,
    forever: bool = false,
    selected: bool = true,
};

pub const specs = [_]Spec{
    .{ .kind = .caches, .title = "Caches", .desc = "Apps make them again as they need them", .note = "Open apps may rebuild some of them right away.", .doing = "Measuring caches…", .sources = &.{.{ .dir = "Library/Caches", .filter = .not_apple }} },
    .{ .kind = .packages, .title = "Package Caches", .desc = "Downloads package managers fetch again as they install", .note = "The next install downloads these packages again.", .doing = "Measuring package caches…", .selected = false, .sources = &.{
        .{ .dir = ".npm/_cacache" },
        .{ .dir = ".bun/install/cache" },
        .{ .dir = ".cache/uv" },
        .{ .dir = ".cache/zig" },
        .{ .dir = ".cargo/registry/cache" },
        .{ .dir = ".gradle/caches" },
    } },
    .{ .kind = .developer, .title = "Developer", .desc = "Xcode's builds, and git worktrees with nothing to commit", .note = "Xcode builds from scratch the next time. Git removes the worktrees and the ignored files in them. Commits on a branch or tag stay.", .doing = "Measuring git worktrees…", .selected = false, .sources = &.{
        .{ .dir = "Library/Developer/Xcode/DerivedData" },
        .{ .dir = "Library/Developer/Xcode/iOS DeviceSupport" },
        .{ .dir = "Library/Developer/Xcode/macOS DeviceSupport" },
        .{ .dir = "Library/Developer/Xcode/UserData/Previews" },
        .{ .dir = "Library/Developer/CoreSimulator/Caches" },
        .{ .kind = .worktrees },
    } },
    .{ .kind = .agents, .title = "Agent Sessions", .desc = "Claude Code's and Codex's sessions over a month old", .note = "You can't resume these conversations after they go.", .doing = "Looking through agent sessions…", .selected = false, .sources = &.{
        .{ .dir = ".claude/projects", .kind = .sessions },
        .{ .dir = ".codex/sessions", .kind = .sessions },
        .{ .dir = ".codex/archived_sessions", .kind = .sessions },
    } },
    .{ .kind = .installers, .title = "Installers", .desc = "Disk images and packages left in Downloads", .note = "Download them again to install the apps again.", .doing = "Looking for installers in Downloads…", .selected = false, .sources = &.{.{ .dir = "Downloads", .filter = .installer }} },
    .{ .kind = .logs, .title = "Logs", .desc = "Apps' logs and crash reports", .note = "Crash reports you have not sent go too.", .doing = "Measuring logs…", .sources = &.{.{ .dir = "Library/Logs" }} },
    .{ .kind = .temporary, .title = "Temporary Files", .desc = "Left by apps, unchanged for three days", .note = "Only files nothing changed for three days.", .doing = "Measuring temporary files…", .sources = &.{.{ .kind = .temp, .filter = .not_apple }} },
    .{ .kind = .trash, .title = "Trash", .desc = "Deleted for good", .note = "What is in the Trash is deleted for good.", .doing = "Measuring the Trash…", .forever = true, .selected = false, .sources = &.{.{ .dir = ".Trash" }} },
};

comptime {
    assert(specs.len == std.enums.values(Kind).len);
    for (specs, 0..) |spec, i| assert(@backingInt(spec.kind) == i);
}

pub const Item = struct {
    path: [:0]u8,
    repo: ?[:0]u8 = null,
    size: walk.Size = .{},
};

pub const Gathered = struct {
    items: std.ArrayList(Item) = .empty,
    denied: bool = false,
};

fn keepItems(gpa: std.mem.Allocator, from: *const Gathered) Gathered {
    var g: Gathered = .{ .denied = from.denied };
    g.items.ensureTotalCapacityPrecise(gpa, from.items.items.len) catch return g;
    for (from.items.items) |*it| {
        const path = gpa.dupeSentinel(u8, it.path, 0) catch break;
        const repo = if (it.repo) |r| gpa.dupeSentinel(u8, r, 0) catch break else null;
        g.items.appendAssumeCapacity(.{ .path = path, .repo = repo, .size = it.size });
    }
    assert(g.items.items.len <= from.items.items.len);
    return g;
}

pub const Category = struct {
    spec: *const Spec,
    found: Gathered = .{},
    selected: bool,
    measured: bool = false,

    pub fn items(cat: *const Category) []const Item {
        return cat.found.items.items;
    }

    pub fn bytes(cat: *const Category) u64 {
        var n: u64 = 0;
        for (cat.found.items.items) |it| n += it.size.bytes;
        return n;
    }

    pub fn files(cat: *const Category) u64 {
        var n: u64 = 0;
        for (cat.found.items.items) |it| n += it.size.files;
        return n;
    }

    pub fn newest(cat: *const Category) i64 {
        var n: i64 = 0;
        for (cat.found.items.items) |it| n = @max(n, it.size.newest);
        return n;
    }
};

pub const Phase = enum { idle, scanning, cleaning };

pub const Result = struct {
    moved: u64 = 0,
    deleted: u64 = 0,
    failed: u32 = 0,
    kept: u32 = 0,
};

pub const Notify = struct { ctx: *anyopaque, func: *const fn (*anyopaque) void };

pub const TrashFn = *const fn ([]const u8) bool;

const How = enum { trash, forever, worktree };

const Action = struct { path: [:0]u8, repo: ?[:0]u8, how: How, bytes: u64, min_age: ?i64 = null };

pub fn keep(filter: Filter, name: []const u8) bool {
    if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    return switch (filter) {
        .any => true,
        .not_apple => !std.mem.startsWith(u8, name, "com.apple."),
        .installer => std.mem.endsWith(u8, name, ".dmg") or std.mem.endsWith(u8, name, ".pkg"),
    };
}

pub const Env = struct { home: []const u8, tmpdir: []const u8, now: i64 };

pub const Progress = struct {
    stop: std.atomic.Value(bool) = .init(false),
    measured: std.atomic.Value(u64) = .init(0),
    listed: std.atomic.Value(u64) = .init(0),
};

pub const Caches = struct { old: *const walk.Cache, new: *walk.Cache, gpa: std.mem.Allocator };

pub fn measureCategory(gpa: std.mem.Allocator, env: *const Env, g: *Gathered, spec: *const Spec, progress: *Progress, caches: *const Caches) void {
    assert(env.home.len > 0);
    for (spec.sources) |*src| listSource(gpa, env, g, src) catch {};
    const age: ?i64 = minAge(spec.kind);
    const n = g.items.items.len;
    const cached = if (age == null) n else 0;

    const paths = gpa.alloc([:0]const u8, n) catch return;
    defer gpa.free(paths);

    const prev = gpa.alloc(?*const walk.Tree, cached) catch return;
    defer gpa.free(prev);

    const trees = gpa.alloc(?walk.Tree, cached) catch return;
    defer gpa.free(trees);

    @memset(trees, null);
    for (g.items.items, paths) |it, *p| p.* = it.path;
    for (paths[0..cached], prev) |p, *t| t.* = caches.old.get(p);

    const out = gpa.alloc(walk.Size, n) catch return;
    defer gpa.free(out);

    @memset(out, .{});
    var pool: walk.Pool = .{ .gpa = caches.gpa, .paths = paths, .out = out, .stop = &progress.stop, .measured = &progress.measured, .listed = &progress.listed, .prev = prev, .trees = trees };
    pool.run();
    for (paths[0..cached], trees) |p, t| if (t) |tree| caches.new.put(caches.gpa, p, tree);
    for (g.items.items, out) |*it, size| it.size = size;
    if (age) |min_age| {
        var k: usize = 0;
        for (0..n) |_| {
            if (k >= g.items.items.len) break;
            const it = g.items.items[k];
            if (env.now - it.size.newest < min_age) {
                _ = progress.measured.fetchSub(it.size.bytes, .monotonic);
                _ = g.items.swapRemove(k);
            } else k += 1;
        }
    }
    std.mem.sort(Item, g.items.items, {}, struct {
        fn gt(_: void, a: Item, b: Item) bool {
            return a.size.bytes > b.size.bytes;
        }
    }.gt);
}

fn listSource(gpa: std.mem.Allocator, env: *const Env, g: *Gathered, src: *const Source) !void {
    assert(env.home.len > 0);
    if (src.kind == .worktrees) {
        var found = try worktree.find(gpa, env.home);
        defer found.deinit(gpa);

        for (found.items) |f| try g.items.append(gpa, .{ .path = f.path, .repo = f.repo });
        return;
    }
    if (src.kind == .sessions) {
        const root = try std.fmt.allocPrintSentinel(gpa, "{s}/{s}", .{ env.home, src.dir }, 0);
        defer gpa.free(root);

        if (access(root, F_OK) != 0) return;
        return listSessions(gpa, g, root);
    }
    if (src.kind == .temp and env.tmpdir.len == 0) return;
    const dir_z = if (src.kind == .temp)
        try gpa.dupeSentinel(u8, std.mem.trimEnd(u8, env.tmpdir, "/"), 0)
    else
        try std.fmt.allocPrintSentinel(gpa, "{s}/{s}", .{ env.home, src.dir }, 0);
    defer gpa.free(dir_z);

    if (access(dir_z, F_OK) != 0) return;
    var dir = Dir.open(dir_z) orelse {
        g.denied = true;
        return;
    };
    defer dir.close();

    for (0..max_dir_entries) |_| {
        const ent = dir.next() orelse break;
        const name = ent.name;
        if (!keep(src.filter, name)) continue;
        const path = try std.fmt.allocPrintSentinel(gpa, "{s}/{s}", .{ dir_z, name }, 0);
        g.items.append(gpa, .{ .path = path }) catch {
            gpa.free(path);
            return error.OutOfMemory;
        };
    }
}

fn listSessions(gpa: std.mem.Allocator, g: *Gathered, root_z: [:0]const u8) !void {
    assert(root_z.len > 0);
    const Pending = struct { path: [:0]u8, depth: u8 };
    var queue: std.ArrayList(Pending) = .empty;
    defer {
        for (queue.items) |item| gpa.free(item.path);
        queue.deinit(gpa);
    }

    try queue.append(gpa, .{ .path = try gpa.dupeSentinel(u8, root_z, 0), .depth = 0 });
    var head: usize = 0;
    for (0..max_dir_entries) |_| {
        if (head >= queue.items.len) break;
        const cur = queue.items[head];
        head += 1;

        var dir = Dir.open(cur.path) orelse {
            g.denied = true;
            continue;
        };
        defer dir.close();

        for (0..max_dir_entries) |_| {
            const ent = dir.next() orelse break;
            const name = ent.name;
            if (!keep(.any, name)) continue;
            if (ent.kind == DT_DIR and cur.depth < max_session_depth) {
                const sub = try std.fmt.allocPrintSentinel(gpa, "{s}/{s}", .{ cur.path, name }, 0);
                queue.append(gpa, .{ .path = sub, .depth = cur.depth + 1 }) catch |err| {
                    gpa.free(sub);
                    return err;
                };
            } else if (ent.kind == DT_REG and std.mem.endsWith(u8, name, ".jsonl")) {
                const path = try std.fmt.allocPrintSentinel(gpa, "{s}/{s}", .{ cur.path, name }, 0);
                g.items.append(gpa, .{ .path = path }) catch {
                    gpa.free(path);
                    return error.OutOfMemory;
                };
            }
        }
    }
    assert(head == queue.items.len);
}

fn stillWanted(gpa: std.mem.Allocator, a: *const Action, now: i64) bool {
    assert(a.path.len > 0);
    if (a.how == .worktree) return worktree.isRemovable(gpa, a.path);
    if (access(a.path, F_OK) != 0) return false;
    const min_age = a.min_age orelse return true;
    return now - walk.measure(gpa, a.path).newest >= min_age;
}

fn deleteForever(gpa: std.mem.Allocator, batch: []const Action, r: *Result) void {
    assert(batch.len > 0);
    assert(batch.len <= forever_batch);
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(gpa);

    const ran = ran: {
        argv.appendSlice(gpa, &rm_forever) catch break :ran false;
        for (batch) |*a| argv.append(gpa, a.path) catch break :ran false;
        const done = run.capture(gpa, argv.items) catch break :ran false;
        done.deinit(gpa);
        break :ran true;
    };
    for (batch) |*a| {
        if (ran and access(a.path, F_OK) != 0) r.deleted += a.bytes else r.failed += 1;
    }
}

fn perform(gpa: std.mem.Allocator, actions: []const Action, trash_fn: TrashFn, now: i64) Result {
    var r: Result = .{};
    var forever: std.ArrayList(Action) = .empty;
    defer forever.deinit(gpa);

    var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer scratch.deinit();

    for (actions) |*a| {
        _ = scratch.reset(.retain_capacity);
        if (!stillWanted(scratch.allocator(), a, now)) {
            r.kept += 1;
            continue;
        }
        switch (a.how) {
            .trash => if (trash_fn(a.path)) {
                r.moved += a.bytes;
            } else {
                r.failed += 1;
            },
            .worktree => if (worktree.remove(gpa, a.repo.?, a.path)) {
                r.deleted += a.bytes;
            } else {
                r.failed += 1;
            },
            .forever => forever.append(gpa, a.*) catch {
                r.failed += 1;
            },
        }
    }
    var rest: []const Action = forever.items;
    for (0..actions.len + 1) |_| {
        if (rest.len == 0) break;
        const n = @min(rest.len, forever_batch);
        deleteForever(gpa, rest[0..n], &r);
        rest = rest[n..];
    }
    assert(rest.len == 0);
    return r;
}

const Job = struct {
    cl: *Cleaner,
    env: Env,
    clean: bool,
    lists: [specs.len]Gathered = @splat(.{}),
    actions: []Action = &.{},
    result: Result = .{},
    skipped: u32 = 0,
    thread: ?std.Thread = null,
    progress: Progress = .{},
    done: std.atomic.Value(usize) = .init(0),
    cache: walk.Cache = .{},
    found_mem: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    cache_mem: std.heap.ArenaAllocator = .init(std.heap.page_allocator),

    fn work(j: *Job) void {
        j.execute(true);
        objc.dispatchMain(j, finished);
    }

    fn execute(j: *Job, threaded: bool) void {
        if (j.clean) {
            j.result = perform(j.cl.gpa, j.actions, j.cl.trash_fn, j.env.now);
            j.result.failed += j.skipped;
            return;
        }
        var scratch: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
        defer scratch.deinit();

        const caches: Caches = .{ .old = &j.cl.cache, .new = &j.cache, .gpa = j.cache_mem.allocator() };
        for (&j.lists, &specs, 0..) |*g, *spec, i| {
            if (j.progress.stop.load(.monotonic)) return;
            _ = scratch.reset(.retain_capacity);
            var gathered: Gathered = .{};
            measureCategory(scratch.allocator(), &j.env, &gathered, spec, &j.progress, &caches);
            g.* = keepItems(j.found_mem.allocator(), &gathered);
            if (j.progress.stop.load(.monotonic)) return;
            j.done.store(i + 1, .release);
            if (threaded) objc.dispatchMain(j, stepped);
        }
    }

    fn stepped(ctx: ?*anyopaque) callconv(.c) void {
        const j: *Job = @ptrCast(@alignCast(ctx));
        j.cl.apply(j);
        j.cl.tell();
    }

    fn finished(ctx: ?*anyopaque) callconv(.c) void {
        const j: *Job = @ptrCast(@alignCast(ctx));
        j.cl.complete(j);
    }

    fn destroy(j: *Job, gpa: std.mem.Allocator) void {
        for (j.actions) |a| {
            gpa.free(a.path);
            if (a.repo) |r| gpa.free(r);
        }
        gpa.free(j.actions);
        j.found_mem.deinit();
        j.cache_mem.deinit();
        gpa.destroy(j);
    }
};

pub const Cleaner = struct {
    gpa: std.mem.Allocator,
    home: []const u8,
    tmpdir: []const u8,
    cats: [specs.len]Category,
    phase: Phase = .idle,
    scanned: bool = false,
    scanned_at: i64 = 0,
    started: u64 = 0,
    scan_ms: u64 = 0,
    listed: u64 = 0,
    cache: walk.Cache = .{},
    found_mem: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    cache_mem: std.heap.ArenaAllocator = .init(std.heap.page_allocator),
    applied: usize = 0,
    cancelled: bool = false,
    again: bool = false,
    last: ?Result = null,
    job: ?*Job = null,
    sync: bool = false,
    on_change: ?Notify = null,
    trash_fn: TrashFn = nanoui.shell.trash,

    pub fn init(gpa: std.mem.Allocator, home: []const u8, tmpdir: []const u8) Cleaner {
        var cats: [specs.len]Category = undefined;
        for (&cats, &specs) |*cat, *spec| cat.* = .{ .spec = spec, .selected = spec.selected };
        return .{ .gpa = gpa, .home = home, .tmpdir = tmpdir, .cats = cats };
    }

    pub fn deinit(cl: *Cleaner) void {
        if (cl.job) |j| {
            j.progress.stop.store(true, .monotonic);
            if (j.thread) |t| t.join();
            j.destroy(cl.gpa);
            cl.job = null;
        }
        cl.found_mem.deinit();
        cl.cache_mem.deinit();
    }

    pub fn total(cl: *const Cleaner) u64 {
        var n: u64 = 0;
        for (&cl.cats) |*c| n += c.bytes();
        return n;
    }

    pub fn selectedBytes(cl: *const Cleaner) u64 {
        var n: u64 = 0;
        for (&cl.cats) |*c| if (c.selected) {
            n += c.bytes();
        };
        return n;
    }

    pub fn selectedItems(cl: *const Cleaner) usize {
        var n: usize = 0;
        for (&cl.cats) |*c| if (c.selected) {
            n += c.items().len;
        };
        return n;
    }

    pub fn selectedForever(cl: *const Cleaner) bool {
        for (&cl.cats) |*c| if (c.selected and c.items().len > 0) {
            if (c.spec.forever) return true;
            for (c.items()) |it| if (it.repo != null) return true;
        };
        return false;
    }

    pub fn scan(cl: *Cleaner) void {
        if (cl.job) |j| {
            if (!j.clean) j.progress.stop.store(true, .monotonic);
            cl.again = true;
            return;
        }
        cl.again = false;
        for (&cl.cats) |*cat| {
            cat.found = .{};
            cat.measured = false;
        }
        cl.found_mem.deinit();
        cl.found_mem = .init(std.heap.page_allocator);
        cl.applied = 0;
        cl.cancelled = false;
        cl.scanned = false;
        cl.start(&.{ .cl = cl, .env = cl.env(), .clean = false }, .scanning);
    }

    pub fn cancel(cl: *Cleaner) void {
        const j = cl.job orelse return;
        if (j.clean) return;
        j.progress.stop.store(true, .monotonic);
        cl.cancelled = true;
        cl.again = false;
    }

    pub fn step(cl: *const Cleaner) ?*const Spec {
        const j = cl.job orelse return null;
        if (j.clean) return null;
        return &specs[@min(cl.applied, specs.len - 1)];
    }

    pub fn found(cl: *const Cleaner) u64 {
        const j = cl.job orelse return cl.total();
        if (j.clean) return cl.total();
        return @max(j.progress.measured.load(.monotonic), cl.total());
    }

    fn apply(cl: *Cleaner, j: *Job) void {
        const done = j.done.load(.acquire);
        assert(done <= specs.len);
        assert(cl.applied <= done);
        while (cl.applied < done) : (cl.applied += 1) {
            const c = &cl.cats[cl.applied];
            std.mem.swap(Gathered, &c.found, &j.lists[cl.applied]);
            c.measured = true;
        }
    }

    pub fn clean(cl: *Cleaner) void {
        if (cl.job != null) return;
        assert(cl.phase == .idle);
        var actions: std.ArrayList(Action) = .empty;
        var skipped: u32 = 0;
        for (&cl.cats) |*c| {
            if (!c.selected) continue;
            for (c.items()) |it| {
                const how: How = if (it.repo != null) .worktree else if (c.spec.forever) .forever else .trash;
                const path = cl.gpa.dupeSentinel(u8, it.path, 0) catch {
                    skipped += 1;
                    continue;
                };
                const repo: ?[:0]u8 = if (it.repo) |from| cl.gpa.dupeSentinel(u8, from, 0) catch {
                    cl.gpa.free(path);
                    skipped += 1;
                    continue;
                } else null;
                actions.append(cl.gpa, .{ .path = path, .repo = repo, .how = how, .bytes = it.size.bytes, .min_age = minAge(c.spec.kind) }) catch {
                    cl.gpa.free(path);
                    if (repo) |r| cl.gpa.free(r);
                    skipped += 1;
                };
            }
        }
        const owned = actions.toOwnedSlice(cl.gpa) catch return actions.deinit(cl.gpa);
        cl.start(&.{ .cl = cl, .env = cl.env(), .clean = true, .actions = owned, .skipped = skipped }, .cleaning);
    }

    fn env(cl: *const Cleaner) Env {
        return .{ .home = cl.home, .tmpdir = cl.tmpdir, .now = time(null) };
    }

    fn start(cl: *Cleaner, job: *const Job, phase: Phase) void {
        assert(cl.job == null);
        assert(phase != .idle);
        const j = cl.gpa.create(Job) catch {
            for (job.actions) |a| {
                cl.gpa.free(a.path);
                if (a.repo) |r| cl.gpa.free(r);
            }
            cl.gpa.free(job.actions);
            return;
        };
        j.* = job.*;
        cl.job = j;
        cl.phase = phase;
        cl.started = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        if (cl.sync) {
            j.execute(false);
            return cl.complete(j);
        }
        j.thread = std.Thread.spawn(.{}, Job.work, .{j}) catch {
            j.execute(false);
            return cl.complete(j);
        };
        cl.tell();
    }

    fn complete(cl: *Cleaner, j: *Job) void {
        if (j.thread) |t| t.join();
        j.thread = null;
        cl.job = null;
        cl.phase = .idle;
        if (j.clean) {
            cl.last = j.result;
            j.destroy(cl.gpa);
            cl.tell();
            return cl.scan();
        }
        cl.apply(j);
        std.mem.swap(std.heap.ArenaAllocator, &cl.found_mem, &j.found_mem);
        cl.scan_ms = (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) -| cl.started) / std.time.ns_per_ms;
        cl.listed = j.progress.listed.load(.monotonic);
        if (cl.applied == specs.len) {
            cl.scanned = true;
            cl.scanned_at = j.env.now;
            std.mem.swap(walk.Cache, &cl.cache, &j.cache);
            std.mem.swap(std.heap.ArenaAllocator, &cl.cache_mem, &j.cache_mem);
        }
        j.destroy(cl.gpa);
        if (cl.again) return cl.scan();
        cl.tell();
    }

    fn tell(cl: *Cleaner) void {
        if (cl.on_change) |n| n.func(n.ctx);
    }
};
