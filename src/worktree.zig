const std = @import("std");
const run = @import("run.zig");

extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;

const F_OK = 0;
const repo_depth = 2;

const Dir = @import("dir.zig").Dir;
const DT_DIR = @import("dir.zig").DT_DIR;

pub const git = "/usr/bin/git";

pub const roots = [_][]const u8{ "devv", "Developer", "Projects", "projects", "code", "Code", "src", "work", "repos", "git", "GitHub", "github", "Documents/GitHub", ".codex/worktrees", ".claude/worktrees" };

const skipped = [_][]const u8{ "node_modules", "target", "zig-out", "build", "dist", "vendor", "DerivedData", "Library", "Pods" };

pub const Entry = struct {
    path: []const u8,
    locked: bool = false,
    prunable: bool = false,
    bare: bool = false,
};

pub const Found = struct {
    path: [:0]u8,
    repo: [:0]u8,
};

pub fn parseList(gpa: std.mem.Allocator, text: []const u8) ![]Entry {
    var out: std.ArrayList(Entry) = .empty;
    errdefer out.deinit(gpa);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "worktree ")) {
            try out.append(gpa, .{ .path = line["worktree ".len..] });
            continue;
        }
        if (out.items.len == 0) continue;
        const last = &out.items[out.items.len - 1];
        if (std.mem.eql(u8, line, "bare")) last.bare = true;
        if (std.mem.startsWith(u8, line, "locked")) last.locked = true;
        if (std.mem.startsWith(u8, line, "prunable")) last.prunable = true;
    }
    return out.toOwnedSlice(gpa);
}

pub fn candidates(gpa: std.mem.Allocator, home: []const u8) !std.ArrayList([:0]u8) {
    var out: std.ArrayList([:0]u8) = .empty;
    errdefer {
        for (out.items) |p| gpa.free(p);
        out.deinit(gpa);
    }
    for (roots) |root| {
        const dir = try std.fmt.allocPrintSentinel(gpa, "{s}/{s}", .{ home, root }, 0);
        defer gpa.free(dir);
        try collect(gpa, &out, dir, repo_depth);
    }
    return out;
}

fn isRepo(gpa: std.mem.Allocator, dir: []const u8) bool {
    const dot = std.fmt.allocPrintSentinel(gpa, "{s}/.git", .{dir}, 0) catch return false;
    defer gpa.free(dot);
    return access(dot, F_OK) == 0;
}

fn collect(gpa: std.mem.Allocator, out: *std.ArrayList([:0]u8), dir: [:0]const u8, depth: u8) !void {
    if (isRepo(gpa, dir)) try out.append(gpa, try gpa.dupeSentinel(u8, dir, 0));
    if (depth == 0) return;
    var d = Dir.open(dir) orelse return;
    defer d.close();
    while (d.next()) |ent| {
        if (ent.kind != DT_DIR) continue;
        const name = ent.name;
        if (name.len == 0 or name[0] == '.') continue;
        if (isSkipped(name)) continue;
        const child = try std.fmt.allocPrintSentinel(gpa, "{s}/{s}", .{ dir, name }, 0);
        defer gpa.free(child);
        try collect(gpa, out, child, depth - 1);
    }
}

fn isSkipped(name: []const u8) bool {
    for (skipped) |s| if (std.mem.eql(u8, s, name)) return true;
    return std.mem.endsWith(u8, name, "-cache") or std.mem.eql(u8, name, ".zig-cache");
}

pub fn isClean(gpa: std.mem.Allocator, path: []const u8) bool {
    const st = run.capture(gpa, &.{ git, "-C", path, "status", "--porcelain" }) catch return false;
    defer st.deinit(gpa);
    return st.code == 0 and std.mem.trim(u8, st.out, " \n").len == 0;
}

const probe_threads = 8;

fn fanOut(comptime T: type, items: []T, comptime func: fn (*T) void) void {
    if (items.len == 0) return;
    const Ctx = struct {
        items: []T,
        next: std.atomic.Value(usize) = .init(0),

        fn work(c: *@This()) void {
            for (0..c.items.len) |_| {
                const i = c.next.fetchAdd(1, .monotonic);
                if (i >= c.items.len) return;
                func(&c.items[i]);
            }
        }
    };
    var ctx: Ctx = .{ .items = items };
    const spawn_n = @min(probe_threads - 1, items.len - 1);
    var helpers: [probe_threads - 1]?std.Thread = @splat(null);
    for (helpers[0..spawn_n]) |*t| t.* = std.Thread.spawn(.{}, Ctx.work, .{&ctx}) catch null;
    ctx.work();
    for (helpers[0..spawn_n]) |t| if (t) |th| th.join();
}

const Listing = struct { dir: []const u8, text: ?[]u8 = null };

fn listOne(l: *Listing) void {
    const gpa = std.heap.page_allocator;
    const out = run.capture(gpa, &.{ git, "-C", l.dir, "worktree", "list", "--porcelain" }) catch return;
    if (out.code != 0) return out.deinit(gpa);
    l.text = out.out;
}

const Probe = struct { path: [:0]const u8, ok: bool = false };

fn probeOne(p: *Probe) void {
    const gpa = std.heap.page_allocator;
    p.ok = access(p.path, F_OK) == 0 and isClean(gpa, p.path);
}

const Cand = struct { path: [:0]u8, repo: []const u8 };

fn gather(
    gpa: std.mem.Allocator,
    listings: []const Listing,
    seen: *std.StringHashMapUnmanaged(void),
    cands: *std.ArrayList(Cand),
) !void {
    for (listings) |l| {
        const text = l.text orelse continue;
        const entries = parseList(gpa, text) catch continue;
        defer gpa.free(entries);
        if (entries.len <= 1) continue;
        const main = entries[0].path;
        if (seen.contains(main)) continue;
        const key = try gpa.dupe(u8, main);
        seen.put(gpa, key, {}) catch |err| {
            gpa.free(key);
            return err;
        };
        for (entries[1..]) |e| {
            if (e.locked or e.prunable or e.bare) continue;
            const path = try gpa.dupeSentinel(u8, e.path, 0);
            cands.append(gpa, .{ .path = path, .repo = key }) catch |err| {
                gpa.free(path);
                return err;
            };
        }
    }
}

fn keep(gpa: std.mem.Allocator, probes: []const Probe, cands: []const Cand) !std.ArrayList(Found) {
    var out: std.ArrayList(Found) = .empty;
    errdefer {
        for (out.items) |f| {
            gpa.free(f.path);
            gpa.free(f.repo);
        }
        out.deinit(gpa);
    }
    for (probes, cands) |p, c| {
        if (!p.ok) continue;
        const path = try gpa.dupeSentinel(u8, c.path, 0);
        const repo = gpa.dupeSentinel(u8, c.repo, 0) catch |err| {
            gpa.free(path);
            return err;
        };
        out.append(gpa, .{ .path = path, .repo = repo }) catch |err| {
            gpa.free(path);
            gpa.free(repo);
            return err;
        };
    }
    return out;
}

pub fn find(gpa: std.mem.Allocator, home: []const u8) !std.ArrayList(Found) {
    var dirs = try candidates(gpa, home);
    defer {
        for (dirs.items) |p| gpa.free(p);
        dirs.deinit(gpa);
    }

    var listings: std.ArrayList(Listing) = .empty;
    defer {
        for (listings.items) |l| if (l.text) |x| std.heap.page_allocator.free(x);
        listings.deinit(gpa);
    }
    for (dirs.items) |dir| try listings.append(gpa, .{ .dir = dir });
    fanOut(Listing, listings.items, listOne);

    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer {
        var it = seen.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        seen.deinit(gpa);
    }
    var cands: std.ArrayList(Cand) = .empty;
    defer {
        for (cands.items) |c| gpa.free(c.path);
        cands.deinit(gpa);
    }
    try gather(gpa, listings.items, &seen, &cands);

    const probes = try gpa.alloc(Probe, cands.items.len);
    defer gpa.free(probes);
    for (probes, cands.items) |*p, c| p.* = .{ .path = c.path };
    fanOut(Probe, probes, probeOne);
    return keep(gpa, probes, cands.items);
}

pub fn remove(gpa: std.mem.Allocator, repo: []const u8, path: []const u8) bool {
    const r = run.capture(gpa, &.{ git, "-C", repo, "worktree", "remove", path }) catch return false;
    defer r.deinit(gpa);
    return r.code == 0;
}
