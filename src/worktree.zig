const std = @import("std");
const run = @import("run.zig");
const assert = std.debug.assert;

extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
extern "c" fn lstat(path: [*:0]const u8, buf: *Stat) c_int;

const F_OK = 0;
const S_IFMT: u16 = 0o170000;
const S_IFREG: u16 = 0o100000;
const Stat = extern struct {
    dev: i32,
    mode: u16,
    nlink: u16,
    ino: u64,
    uid: u32,
    gid: u32,
    rdev: i32,
    pad0: i32,
    atimespec: [2]isize,
    mtimespec: [2]isize,
    ctimespec: [2]isize,
    birthtimespec: [2]isize,
    size: i64,
    blocks: i64,
    blksize: i32,
    flags: u32,
    gen: u32,
    lspare: i32,
    qspare: [2]i64,
};
const repo_depth: u8 = 2;
const max_dir_entries: u32 = 1 << 16;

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
    for (0..text.len + 1) |_| {
        const line = lines.next() orelse break;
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
    assert(home.len > 0);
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
    assert(dir.len > 0);
    const dot = std.fmt.allocPrintSentinel(gpa, "{s}/.git", .{dir}, 0) catch return false;
    defer gpa.free(dot);

    return access(dot, F_OK) == 0;
}

fn collect(gpa: std.mem.Allocator, out: *std.ArrayList([:0]u8), root_dir: [:0]const u8, max_depth: u8) !void {
    assert(root_dir.len > 0);
    assert(max_depth <= repo_depth);

    const Pending = struct { path: [:0]u8, depth: u8 };
    var queue: std.ArrayList(Pending) = .empty;
    defer {
        for (queue.items) |item| gpa.free(item.path);
        queue.deinit(gpa);
    }

    try queue.append(gpa, .{ .path = try gpa.dupeSentinel(u8, root_dir, 0), .depth = max_depth });
    var head: usize = 0;
    for (0..max_dir_entries) |_| {
        if (head >= queue.items.len) break;
        const cur = queue.items[head];
        head += 1;
        if (isRepo(gpa, cur.path)) try out.append(gpa, try gpa.dupeSentinel(u8, cur.path, 0));
        if (cur.depth == 0) continue;

        var d = Dir.open(cur.path) orelse continue;
        defer d.close();

        for (0..max_dir_entries) |_| {
            const ent = d.next() orelse break;
            if (ent.kind != DT_DIR) continue;
            const name = ent.name;
            if (name.len == 0 or name[0] == '.') continue;
            if (isSkipped(name)) continue;
            const child = try std.fmt.allocPrintSentinel(gpa, "{s}/{s}", .{ cur.path, name }, 0);
            queue.append(gpa, .{ .path = child, .depth = cur.depth - 1 }) catch |err| {
                gpa.free(child);
                return err;
            };
        }
    }
    assert(head == queue.items.len);
}

fn isSkipped(name: []const u8) bool {
    for (skipped) |s| if (std.mem.eql(u8, s, name)) return true;
    return std.mem.endsWith(u8, name, "-cache") or std.mem.eql(u8, name, ".zig-cache");
}

pub fn isClean(gpa: std.mem.Allocator, path: []const u8) bool {
    assert(path.len > 0);
    const st = run.capture(gpa, &.{ git, "-C", path, "status", "--porcelain", "--untracked-files=normal" }) catch return false;
    defer st.deinit(gpa);

    return st.code == 0 and std.mem.trim(u8, st.out, " \n").len == 0;
}

pub fn headIsReferenced(gpa: std.mem.Allocator, path: []const u8) bool {
    assert(path.len > 0);
    const refs = run.capture(gpa, &.{ git, "-C", path, "for-each-ref", "--count=1", "--contains", "HEAD" }) catch return false;
    defer refs.deinit(gpa);

    return refs.code == 0 and std.mem.trim(u8, refs.out, " \n").len > 0;
}

pub fn isRemovable(gpa: std.mem.Allocator, path: []const u8) bool {
    assert(path.len > 0);
    return isClean(gpa, path) and headIsReferenced(gpa, path);
}

fn hasWorktrees(gpa: std.mem.Allocator, dir: []const u8) bool {
    const wt = std.fmt.allocPrintSentinel(gpa, "{s}/.git/worktrees", .{dir}, 0) catch return false;
    defer gpa.free(wt);
    if (access(wt, F_OK) == 0) return true;
    const dot = std.fmt.allocPrintSentinel(gpa, "{s}/.git", .{dir}, 0) catch return false;
    defer gpa.free(dot);
    var st: Stat = undefined;
    if (lstat(dot, &st) != 0) return false;
    return (st.mode & S_IFMT) == S_IFREG;
}

pub fn find(gpa: std.mem.Allocator, home: []const u8) !std.ArrayList(Found) {
    assert(home.len > 0);
    var dirs = try candidates(gpa, home);
    defer {
        for (dirs.items) |p| gpa.free(p);
        dirs.deinit(gpa);
    }

    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer {
        var it = seen.keyIterator();
        while (it.next()) |k| gpa.free(k.*);
        seen.deinit(gpa);
    }

    var out: std.ArrayList(Found) = .empty;
    errdefer {
        for (out.items) |f| {
            gpa.free(f.path);
            gpa.free(f.repo);
        }
        out.deinit(gpa);
    }

    for (dirs.items) |dir| {
        if (!hasWorktrees(gpa, dir)) continue;
        const listed = run.capture(gpa, &.{ git, "-C", dir, "worktree", "list", "--porcelain" }) catch continue;
        defer listed.deinit(gpa);

        if (listed.code != 0) continue;
        const entries = parseList(gpa, listed.out) catch continue;
        defer gpa.free(entries);

        if (entries.len <= 1) continue;
        const main = entries[0].path;
        if (seen.contains(main)) continue;
        const main_copy = try gpa.dupe(u8, main);
        seen.put(gpa, main_copy, {}) catch |err| {
            gpa.free(main_copy);
            return err;
        };
        for (entries[1..]) |e| {
            if (e.locked or e.prunable or e.bare) continue;
            const path = try gpa.dupeSentinel(u8, e.path, 0);
            if (access(path, F_OK) != 0 or !isRemovable(gpa, path)) {
                gpa.free(path);
                continue;
            }
            const repo = gpa.dupeSentinel(u8, main, 0) catch |err| {
                gpa.free(path);
                return err;
            };
            out.append(gpa, .{ .path = path, .repo = repo }) catch |err| {
                gpa.free(path);
                gpa.free(repo);
                return err;
            };
        }
    }
    return out;
}

pub fn remove(gpa: std.mem.Allocator, repo: []const u8, path: []const u8) bool {
    assert(repo.len > 0);
    assert(path.len > 0);
    const r = run.capture(gpa, &.{ git, "-C", repo, "worktree", "remove", path }) catch return false;
    defer r.deinit(gpa);

    return r.code == 0;
}
