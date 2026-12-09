const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;

test {
    _ = @import("surface.zig");
}
const walk = @import("walk.zig");
const cleaner = @import("cleaner.zig");
const procs = @import("procs.zig");
const groups = @import("groups.zig");
const worktree = @import("worktree.zig");
const apps = @import("apps.zig");
const run = @import("run.zig");
const fda = @import("fda.zig");
const metrics = @import("metrics.zig");
const machine = @import("machine.zig");
const iokit = @import("iokit.zig");
const view_clean = @import("view_clean.zig");
const view_card = @import("view_card.zig");
const measure = @import("measure.zig");
const info_plist = @import("plist.zig");
const usage = @import("usage.zig");
const fuzzy = @import("fuzzy.zig");

test {
    _ = @import("design_tokens.zig");
}
const objc = nanoui.objc;

extern "c" fn opendir(path: [*:0]const u8) ?*anyopaque;
extern "c" fn readdir(dir: *anyopaque) ?*const Dirent;
extern "c" fn closedir(dir: *anyopaque) c_int;
extern "c" fn access(path: [*:0]const u8, mode: c_int) c_int;
const Dirent = extern struct { ino: u64, seekoff: u64, reclen: u16, namlen: u16, kind: u8, name: [1024]u8 };

extern "c" const kCFRunLoopDefaultMode: *anyopaque;
extern "c" fn CFRunLoopRunInMode(mode: *anyopaque, seconds: f64, once: bool) i32;
const App = @import("app.zig").App;
const view = @import("view.zig").view;

extern "c" fn mkdtemp(template: [*:0]u8) ?[*:0]u8;
extern "c" fn system(cmd: [*:0]const u8) c_int;
extern "c" fn popen(cmd: [*:0]const u8, mode: [*:0]const u8) ?*anyopaque;
extern "c" fn pclose(f: *anyopaque) c_int;
extern "c" fn fread(buf: [*]u8, size: usize, n: usize, f: *anyopaque) usize;
extern "c" fn time(t: ?*i64) i64;
extern "c" fn getppid() c_int;
extern "c" fn posix_spawn(pid: *c_int, path: [*:0]const u8, actions: ?*const anyopaque, attr: ?*const anyopaque, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) c_int;
extern "c" fn kill(pid: c_int, sig: c_int) c_int;
extern "c" fn waitpid(pid: c_int, status: *c_int, options: c_int) c_int;

const gpa = std.testing.allocator;

const compact_w = @import("app.zig").window_w;
const compact_h = @import("app.zig").window_h;
const wide_w = 1240;
const wide_h = 820;
const me_uid = 501;
const sampled_far_ahead = 1e9;
const spin_seconds = 0.05;
const max_spins = 600;

const Tmp = struct {
    buf: [64:0]u8,
    len: usize,

    const prefix = "/tmp/nanokeep-test-";

    fn make() !Tmp {
        var t: Tmp = .{ .buf = @splat(0), .len = 0 };
        const tmpl = prefix ++ "XXXXXX";
        @memcpy(t.buf[0..tmpl.len], tmpl);
        _ = mkdtemp(&t.buf) orelse return error.TmpDir;
        t.len = tmpl.len;
        return t;
    }

    fn path(t: *const Tmp) [:0]const u8 {
        return t.buf[0..t.len :0];
    }

    fn id(t: *const Tmp) []const u8 {
        return t.path()[prefix.len..];
    }

    fn sub(t: *const Tmp, buf: []u8, name: []const u8) ![:0]const u8 {
        return std.fmt.bufPrintSentinel(buf, "{s}/{s}", .{ t.path(), name }, 0);
    }

    fn sh(t: *const Tmp, comptime fmt: []const u8, args: anytype) !void {
        var cmd: [4096]u8 = undefined;
        const s = try std.fmt.bufPrintSentinel(&cmd, "cd '{s}' && (" ++ fmt ++ ") >/dev/null", .{t.path()} ++ args, 0);
        if (system(s) != 0) return error.Shell;
    }

    fn remove(t: *const Tmp) void {
        var cmd: [128]u8 = undefined;
        const s = std.fmt.bufPrintSentinel(&cmd, "rm -rf '{s}'", .{t.path()}, 0) catch return;
        _ = system(s);
    }
};

fn shellNumber(comptime fmt: []const u8, args: anytype) !u64 {
    var cmd: [1400]u8 = undefined;
    const s = try std.fmt.bufPrintSentinel(&cmd, fmt, args, 0);
    const f = popen(s, "r") orelse return error.Popen;
    var out: [256]u8 = undefined;
    const n = fread(&out, 1, out.len, f);
    _ = pclose(f);
    const text = std.mem.trim(u8, out[0..n], " \t\n");
    const end = std.mem.indexOfAny(u8, text, " \t") orelse text.len;
    return std.fmt.parseInt(u64, text[0..end], 10);
}

fn plutilString(buf: []u8, file: []const u8, key: []const u8) !?[]const u8 {
    const out = try run.capture(gpa, &.{ "/usr/bin/plutil", "-extract", key, "raw", "-expect", "string", "-o", "-", file });
    defer out.deinit(gpa);
    if (out.code != 0) return null;
    const trimmed = std.mem.trimEnd(u8, out.out, "\n");
    const len = @min(trimmed.len, buf.len);
    @memcpy(buf[0..len], trimmed[0..len]);
    return buf[0..len];
}

fn duBytes(path: []const u8) !u64 {
    return (try shellNumber("/usr/bin/du -sk '{s}' 2>/dev/null", .{path})) * 1024;
}

fn uniqueFiles(path: []const u8) !u64 {
    return shellNumber("/usr/bin/find '{s}' ! -type d -exec /usr/bin/stat -f %i {{}} + | /usr/bin/sort -u | /usr/bin/wc -l", .{path});
}

fn newestTime(path: []const u8) !u64 {
    return shellNumber("/usr/bin/find '{s}' -exec /usr/bin/stat -f %m {{}} + | /usr/bin/sort -n | /usr/bin/tail -1", .{path});
}

test "a directory read lists every entry and its kind across many buffer refills" {
    const Dir = @import("dir.zig").Dir;
    var t = try Tmp.make();
    defer t.remove();
    const long: [200]u8 = @splat('n');
    try t.sh("mkdir sub && for i in $(seq 1 600); do : > {s}$i; done", .{&long});
    try std.testing.expectEqual(601, try shellNumber("/bin/ls -A '{s}' | /usr/bin/wc -l", .{t.path()}));
    var d = Dir.open(t.path()) orelse return error.Open;
    defer d.close();
    var files: usize = 0;
    var dirs: usize = 0;
    while (d.next()) |e| {
        if (std.mem.eql(u8, e.name, ".") or std.mem.eql(u8, e.name, "..")) continue;
        if (e.kind == @import("dir.zig").DT_DIR) {
            try std.testing.expectEqualStrings("sub", e.name);
            dirs += 1;
        } else {
            try std.testing.expect(std.mem.startsWith(u8, e.name, &long));
            files += 1;
        }
    }
    try std.testing.expectEqual(600, files);
    try std.testing.expectEqual(1, dirs);
}

test "a directory read of a missing folder fails" {
    try std.testing.expect(@import("dir.zig").Dir.open("/nonexistent/nanokeep-dir") == null);
}

test "the walker agrees with du and find on sizes, files and change times" {
    const t = try Tmp.make();
    defer t.remove();
    const outside_mb = 3;
    try t.sh("mkdir -p a/b/c d && dd if=/dev/urandom of=a/one bs=1000 count=37 2>/dev/null && dd if=/dev/urandom of=a/b/c/two bs=4096 count=300 2>/dev/null && printf x > d/tiny && ln a/b/c/two d/same && dd if=/dev/urandom of=../nanokeep-outside-{s} bs=1m count={d} 2>/dev/null && ln -s ../nanokeep-outside-{s} d/link && touch -t 202001010000 a/one", .{ t.id(), outside_mb, t.id() });
    defer t.sh("rm -f ../nanokeep-outside-{s}", .{t.id()}) catch {};
    const got = walk.measure(gpa, t.path().ptr);
    try std.testing.expectEqual(try duBytes(t.path()), got.bytes);
    try std.testing.expectEqual(try uniqueFiles(t.path()), got.files);
    try std.testing.expectEqual(try newestTime(t.path()), @as(u64, @intCast(got.newest)));
    try std.testing.expect(got.bytes < outside_mb << 20);
}

test "the walker agrees with du and find on a real source tree" {
    const tree = "src";
    const got = walk.measure(gpa, tree);
    try std.testing.expectEqual(try duBytes(tree), got.bytes);
    try std.testing.expectEqual(try uniqueFiles(tree), got.files);
    try std.testing.expectEqual(try newestTime(tree), @as(u64, @intCast(got.newest)));
}

test "the walker measures a single file" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("dd if=/dev/urandom of=f.dmg bs=4096 count=10 2>/dev/null && touch -t 201901020304 f.dmg", .{});
    var p: [128]u8 = undefined;
    const f = try t.sub(&p, "f.dmg");
    const got = walk.measure(gpa, f.ptr);
    try std.testing.expectEqual(try duBytes(f), got.bytes);
    try std.testing.expectEqual(@as(u64, 1), got.files);
    try std.testing.expectEqual(try newestTime(f), @as(u64, @intCast(got.newest)));
}

test "the walker measures a tree deeper than a recursive walk could hold" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("p=$(printf 'd/%.0s' $(seq 400)) && mkdir -p $p && dd if=/dev/urandom of=${{p}}bottom bs=4096 count=3 2>/dev/null", .{});
    const got = walk.measure(gpa, t.path().ptr);
    try std.testing.expectEqual(try duBytes(t.path()), got.bytes);
    try std.testing.expectEqual(@as(u64, 1), got.files);
}

test "a repeat walk reuses unchanged folders and lists only the folders that changed" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p a b/c d/e/f && for f in 1 2 3; do printf x > a/$f; done && dd if=/dev/urandom of=b/c/one bs=4096 count=4 2>/dev/null && printf y > d/e/f/deep", .{});
    var first = walk.measureAgain(gpa, t.path().ptr, null, walk.max_nodes);
    defer if (first.tree) |*tr| tr.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 7), first.listed);
    try std.testing.expectEqual(try duBytes(t.path()), first.size.bytes);

    var second = walk.measureAgain(gpa, t.path().ptr, &first.tree.?, walk.max_nodes);
    defer if (second.tree) |*tr| tr.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 0), second.listed);
    try std.testing.expectEqual(first.size.bytes, second.size.bytes);
    try std.testing.expectEqual(first.size.files, second.size.files);
    try std.testing.expectEqual(first.size.newest, second.size.newest);

    try t.sh("dd if=/dev/urandom of=b/c/two bs=4096 count=9 2>/dev/null && mkdir a/new && printf z > a/new/file", .{});
    var third = walk.measureAgain(gpa, t.path().ptr, &second.tree.?, walk.max_nodes);
    defer if (third.tree) |*tr| tr.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 3), third.listed);
    try std.testing.expectEqual(try duBytes(t.path()), third.size.bytes);
    try std.testing.expectEqual(try uniqueFiles(t.path()), third.size.files);
    try std.testing.expectEqual(try newestTime(t.path()), @as(u64, @intCast(third.size.newest)));
}

test "a repeat walk of a tree deeper than one path can name reuses it and sees a change at the bottom" {
    const t = try Tmp.make();
    defer t.remove();
    const depth = 600;
    const block = 4096;
    const more_blocks = 5;
    try t.sh("for i in $(seq {d}); do mkdir d; cd d; done; printf x > bottom", .{depth});
    var first = walk.measureAgain(gpa, t.path().ptr, null, walk.max_nodes);
    defer if (first.tree) |*tr| tr.deinit(gpa);
    try std.testing.expectEqual(@as(u32, depth + 1), first.listed);
    try std.testing.expectEqual(@as(u64, block), first.size.bytes);
    var second = walk.measureAgain(gpa, t.path().ptr, &first.tree.?, walk.max_nodes);
    defer if (second.tree) |*tr| tr.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 0), second.listed);
    try std.testing.expectEqual(first.size.bytes, second.size.bytes);
    try std.testing.expectEqual(@as(u64, 1), second.size.files);
    try t.sh("for i in $(seq {d}); do cd d; done; dd if=/dev/urandom of=more bs={d} count={d} 2>/dev/null", .{ depth, block, more_blocks });
    var third = walk.measureAgain(gpa, t.path().ptr, &second.tree.?, walk.max_nodes);
    defer if (third.tree) |*tr| tr.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1), third.listed);
    try std.testing.expectEqual(@as(u64, block + more_blocks * block), third.size.bytes);
    try std.testing.expectEqual(@as(u64, 2), third.size.files);
}

test "a repeat walk counts a file hard-linked from an unchanged and a changed folder once" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir a b && dd if=/dev/urandom of=a/x bs=4096 count=6 2>/dev/null && ln a/x b/x", .{});
    var first = walk.measureAgain(gpa, t.path().ptr, null, walk.max_nodes);
    defer if (first.tree) |*tr| tr.deinit(gpa);
    try t.sh("printf y > b/new", .{});
    var second = walk.measureAgain(gpa, t.path().ptr, &first.tree.?, walk.max_nodes);
    defer if (second.tree) |*tr| tr.deinit(gpa);
    try std.testing.expectEqual(try duBytes(t.path()), second.size.bytes);
    try std.testing.expectEqual(try uniqueFiles(t.path()), second.size.files);
}

test "the scan cache keeps trees only while their folders fit in its bound" {
    var cache: walk.Cache = .{};
    defer cache.deinit(gpa);
    const half = walk.max_nodes / 2 + 1;
    for ([_][]const u8{ "/first", "/second" }) |p| {
        const nodes = try gpa.alloc(walk.Node, half);
        @memset(nodes, .{ .mtime = 0, .name_at = 0, .name_len = 0 });
        cache.put(gpa, p, .{ .nodes = nodes, .names = try gpa.alloc(u8, 0) });
    }
    try std.testing.expect(cache.get("/first") != null);
    try std.testing.expect(cache.get("/second") == null);
}

test "a walk over more folders than the cache holds records nothing and still measures right" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p a b/c d/e/f && printf x > a/1 && printf y > d/e/f/deep", .{});
    const m = walk.measureAgain(gpa, t.path().ptr, null, 3);
    try std.testing.expect(m.tree == null);
    try std.testing.expectEqual(try duBytes(t.path()), m.size.bytes);
    try std.testing.expectEqual(@as(u64, 2), m.size.files);
}

const plist_keys = [_][]const u8{ "CFBundleDisplayName", "CFBundleName", "CFBundleShortVersionString", "CFBundleVersion", "CFBundleIdentifier", "CFBundleExecutable" };

fn expectPlistLikePlutil(file: [:0]const u8) !void {
    const data = try info_plist.readFile(gpa, file);
    defer gpa.free(data);
    for (plist_keys) |key| {
        var want_buf: [1024]u8 = undefined;
        const want = try plutilString(&want_buf, file, key);
        const got = try info_plist.string(gpa, data, key);
        defer if (got) |g| gpa.free(g);
        if (want) |w| {
            std.testing.expect(got != null) catch |err| {
                std.debug.print("{s} {s}: want {s}, got none\n", .{ file, key, w });
                return err;
            };
            std.testing.expectEqualStrings(w, got.?) catch |err| {
                std.debug.print("{s} {s}\n", .{ file, key });
                return err;
            };
        } else try std.testing.expect(got == null);
    }
}

test "Info.plist strings read like plutil, in XML and binary form, with missing keys" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("printf '%s' '{s}' > xml.plist && printf '%s' '{s}' > odd.plist && cp odd.plist binary.plist && /usr/bin/plutil -convert binary1 binary.plist", .{ plist, odd_plist });
    for ([_][]const u8{ "xml.plist", "odd.plist", "binary.plist" }) |name| {
        var p: [128]u8 = undefined;
        try expectPlistLikePlutil(try t.sub(&p, name));
    }
}

test "a broken or hostile Info.plist reads as missing keys, never a crash" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("printf '%s' '{s}' > b.plist && /usr/bin/plutil -convert binary1 b.plist", .{odd_plist});
    var p: [128]u8 = undefined;
    const good = try info_plist.readFile(gpa, try t.sub(&p, "b.plist"));
    defer gpa.free(good);
    const bad = try gpa.dupe(u8, good);
    defer gpa.free(bad);
    for (0..good.len) |cut| try std.testing.expectEqual(null, try info_plist.string(gpa, good[0..cut], "CFBundleName"));
    for (0..good.len) |i| for ([_]u8{ 0x00, 0x18, 0x1f, 0x6f, 0xdf, 0xff }) |v| {
        @memcpy(bad, good);
        bad[i] = v;
        if (try info_plist.string(gpa, bad, "CFBundleName")) |s| gpa.free(s);
        if (i + 1 < bad.len) {
            bad[i] = v | 0x0f;
            bad[i + 1] = 0x1c;
            if (try info_plist.string(gpa, bad, "CFBundleName")) |s| gpa.free(s);
        }
    };
    for ([_][]const u8{ "</>", "<dict></>", "<plist><dict><key>CFBundleName</key></", "<dict><key>CFBundleName</key><string>&#xFFFFFFFF;&#;&", "<", "<dict" }) |xml| {
        try std.testing.expectEqual(null, try info_plist.string(gpa, xml, "CFBundleName"));
    }
}

test "Info.plist strings read like plutil for every installed app" {
    const fewest_apps = 10;
    var checked: usize = 0;
    for ([_][:0]const u8{ "/System/Applications", "/Applications" }) |root| {
        const dir = opendir(root) orelse continue;
        defer _ = closedir(dir);
        while (readdir(dir)) |ent| {
            const name = ent.name[0..ent.namlen];
            if (!std.mem.endsWith(u8, name, ".app")) continue;
            var p: [512]u8 = undefined;
            const file = try std.fmt.bufPrintSentinel(&p, "{s}/{s}/Contents/Info.plist", .{ root, name }, 0);
            if (access(file, 0) != 0) continue;
            try expectPlistLikePlutil(file);
            checked += 1;
        }
    }
    try std.testing.expect(checked > fewest_apps);
}

extern "c" fn _NSGetExecutablePath(buf: [*]u8, size: *u32) c_int;

test "nothing in nanokeep can call Spotlight" {
    var exe: [1024]u8 = undefined;
    var len: u32 = exe.len;
    try std.testing.expectEqual(@as(c_int, 0), _NSGetExecutablePath(&exe, &len));
    const path = std.mem.sliceTo(&exe, 0);
    try std.testing.expectEqual(@as(u64, 0), try shellNumber("/usr/bin/strings -a '{s}' | /usr/bin/grep -c -E 'M[D]Item|M[D]Query|NSMetadat[a]Query|mdfin[d]|CoreService[s]'", .{path}));
}

test "the parallel pool gives each path its own size" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir x y && dd if=/dev/urandom of=x/f bs=4096 count=50 2>/dev/null && dd if=/dev/urandom of=y/f bs=4096 count=5 2>/dev/null && printf z > y/g", .{});
    var px: [128]u8 = undefined;
    var py: [128]u8 = undefined;
    const paths = [_][:0]const u8{ try t.sub(&px, "x"), try t.sub(&py, "y") };
    var out: [2]walk.Size = .{ .{}, .{} };
    var pool: walk.Pool = .{ .gpa = gpa, .paths = &paths, .out = &out };
    pool.run();
    try std.testing.expectEqual(try duBytes(paths[0]), out[0].bytes);
    try std.testing.expectEqual(try duBytes(paths[1]), out[1].bytes);
    try std.testing.expectEqual(@as(u64, 1), out[0].files);
    try std.testing.expectEqual(@as(u64, 2), out[1].files);
}

test "filters keep what each source cleans" {
    try std.testing.expect(cleaner.keep(.any, ".DS_Store"));
    try std.testing.expect(!cleaner.keep(.any, ".."));
    try std.testing.expect(!cleaner.keep(.not_apple, "com.apple.Safari"));
    try std.testing.expect(cleaner.keep(.not_apple, "com.google.Chrome"));
    try std.testing.expect(cleaner.keep(.installer, "Zed.dmg"));
    try std.testing.expect(!cleaner.keep(.installer, "notes.txt"));
}

test "git's porcelain worktree list is parsed" {
    const text =
        \\worktree /r/main
        \\HEAD 1111111111111111111111111111111111111111
        \\branch refs/heads/main
        \\
        \\worktree /r/feature
        \\HEAD 2222222222222222222222222222222222222222
        \\branch refs/heads/feature
        \\
        \\worktree /r/held
        \\HEAD 3333333333333333333333333333333333333333
        \\detached
        \\locked reason here
        \\
        \\worktree /r/gone
        \\HEAD 4444444444444444444444444444444444444444
        \\prunable gitdir file points to non-existent location
        \\
    ;
    const list = try worktree.parseList(gpa, text);
    defer gpa.free(list);
    try std.testing.expectEqual(@as(usize, 4), list.len);
    try std.testing.expectEqualStrings("/r/feature", list[1].path);
    try std.testing.expect(!list[1].locked and !list[1].prunable);
    try std.testing.expect(list[2].locked);
    try std.testing.expect(list[3].prunable);
}

test "only clean, unlocked linked worktrees are found, and removing one keeps its branch" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p devv/repo && cd devv/repo && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init && git worktree add -q ../clean -b clean && git worktree add -q ../dirty -b dirty && printf x > ../dirty/new.txt && git worktree add -q ../held -b held && git worktree lock ../held", .{});
    var found = try worktree.find(gpa, t.path());
    defer {
        for (found.items) |f| {
            gpa.free(f.path);
            gpa.free(f.repo);
        }
        found.deinit(gpa);
    }
    try std.testing.expectEqual(@as(usize, 1), found.items.len);
    try std.testing.expect(std.mem.endsWith(u8, found.items[0].path, "/devv/clean"));
    try std.testing.expect(std.mem.endsWith(u8, found.items[0].repo, "/devv/repo"));
    try std.testing.expect(worktree.remove(gpa, found.items[0].repo, found.items[0].path));
    try t.sh("test ! -e devv/clean && git -C devv/repo rev-parse -q --verify refs/heads/clean >/dev/null", .{});
}

test "a detached worktree is offered only when a branch or tag holds its commits" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p devv/repo && cd devv/repo && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init && git worktree add -q --detach ../pinned && git worktree add -q --detach ../loose && git -C ../loose -c user.email=t@t -c user.name=t commit -q --allow-empty -m lost", .{});
    var found = try worktree.find(gpa, t.path());
    defer {
        for (found.items) |f| {
            gpa.free(f.path);
            gpa.free(f.repo);
        }
        found.deinit(gpa);
    }
    try std.testing.expectEqual(@as(usize, 1), found.items.len);
    try std.testing.expect(std.mem.endsWith(u8, found.items[0].path, "/devv/pinned"));
}

test "a worktree with untracked files is not offered when the repo hides untracked files from status" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p devv/repo && cd devv/repo && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init && git config status.showUntrackedFiles no && git worktree add -q ../quiet -b quiet && touch ../quiet/new.txt", .{});
    var found = try worktree.find(gpa, t.path());
    defer {
        for (found.items) |f| {
            gpa.free(f.path);
            gpa.free(f.repo);
        }
        found.deinit(gpa);
    }
    try std.testing.expectEqual(@as(usize, 0), found.items.len);
}

test "run captures a child's output and exit code" {
    const ok = try run.capture(gpa, &.{ "/bin/echo", "hello" });
    defer ok.deinit(gpa);
    try std.testing.expectEqualStrings("hello\n", ok.out);
    try std.testing.expectEqual(@as(u8, 0), ok.code);
    const bad = try run.capture(gpa, &.{ "/bin/sh", "-c", "exit 3" });
    defer bad.deinit(gpa);
    try std.testing.expectEqual(@as(u8, 3), bad.code);
}

test "run reports a child killed by a signal as an error, not as exit 0" {
    try std.testing.expectError(error.Signaled, run.capture(gpa, &.{ "/bin/sh", "-c", "kill -9 $$" }));
}

test "run captures output larger than one read" {
    const big = try run.capture(gpa, &.{ "/usr/bin/head", "-c", "200000", "/dev/zero" });
    defer big.deinit(gpa);
    try std.testing.expectEqual(@as(usize, 200000), big.out.len);
    try std.testing.expectEqual(@as(u8, 0), big.code);
}

var trashed: std.ArrayList([]const u8) = .empty;

fn recordTrash(path: []const u8) bool {
    trashed.append(gpa, gpa.dupe(u8, path) catch return false) catch return false;
    return true;
}

fn clearTrashed() void {
    for (trashed.items) |p| gpa.free(p);
    trashed.clearAndFree(gpa);
}

test "cleaning trashes only selected categories, and stale temporary files only" {
    const t = try Tmp.make();
    defer t.remove();
    defer clearTrashed();
    try t.sh("mkdir -p home/Library/Caches/com.vendor.app home/Library/Caches/com.apple.kept home/.Trash home/Downloads tmp/fresh tmp/com.apple.old && dd if=/dev/urandom of=home/Library/Caches/com.vendor.app/blob bs=4096 count=20 2>/dev/null && printf x > home/Downloads/Setup.dmg && printf y > home/Downloads/notes.txt && printf z > home/.Trash/old && printf o > tmp/stale.log && printf n > tmp/fresh/now && touch -t 202001010000 tmp/stale.log tmp/com.apple.old", .{});
    var hb: [128]u8 = undefined;
    var tb: [128]u8 = undefined;
    var cl: cleaner.Cleaner = .init(gpa, try t.sub(&hb, "home"), try t.sub(&tb, "tmp/"));
    defer cl.deinit();
    cl.trash_fn = recordTrash;
    cl.sync = true;
    cl.scan();
    try std.testing.expect(cl.scanned);
    const caches = &cl.cats[@backingInt(cleaner.Kind.caches)];
    try std.testing.expectEqual(@as(usize, 1), caches.items().len);
    try std.testing.expect(std.mem.endsWith(u8, caches.items()[0].path, "com.vendor.app"));
    var cb: [160]u8 = undefined;
    var sb: [160]u8 = undefined;
    const cache_bytes = try duBytes(try t.sub(&cb, "home/Library/Caches/com.vendor.app"));
    const stale_bytes = try duBytes(try t.sub(&sb, "tmp/stale.log"));
    try std.testing.expectEqual(cache_bytes, caches.bytes());
    try std.testing.expectEqual(@as(u64, 1), caches.files());
    const temp = &cl.cats[@backingInt(cleaner.Kind.temporary)];
    try std.testing.expectEqual(@as(usize, 1), temp.items().len);
    try std.testing.expect(std.mem.endsWith(u8, temp.items()[0].path, "tmp/stale.log"));
    const installers = &cl.cats[@backingInt(cleaner.Kind.installers)];
    try std.testing.expectEqual(@as(usize, 1), installers.items().len);
    try std.testing.expect(!installers.selected);
    try std.testing.expect(!cl.cats[@backingInt(cleaner.Kind.trash)].selected);
    try std.testing.expect(!cl.cats[@backingInt(cleaner.Kind.developer)].selected);
    try std.testing.expect(!cl.selectedForever());
    cl.clean();
    try std.testing.expectEqual(@as(usize, 2), trashed.items.len);
    var saw_cache = false;
    var saw_temp = false;
    for (trashed.items) |p| {
        saw_cache = saw_cache or std.mem.endsWith(u8, p, "Library/Caches/com.vendor.app");
        saw_temp = saw_temp or std.mem.endsWith(u8, p, "tmp/stale.log");
    }
    try std.testing.expect(saw_cache and saw_temp);
    try std.testing.expectEqual(cache_bytes + stale_bytes, cl.last.?.moved);
}

test "emptying the Trash counts each item, and one that can't be deleted doesn't hide the rest" {
    const t = try Tmp.make();
    defer t.remove();
    defer clearTrashed();
    try t.sh("mkdir -p home/.Trash/stuck tmp && dd if=/dev/urandom of=home/.Trash/good bs=4096 count=5 2>/dev/null && dd if=/dev/urandom of='home/.Trash/-rf two words' bs=4096 count=3 2>/dev/null && touch home/.Trash/stuck/held && chflags uchg home/.Trash/stuck/held", .{});
    defer t.sh("chflags -R nouchg home", .{}) catch {};
    var hb: [128]u8 = undefined;
    var tb: [128]u8 = undefined;
    var cl: cleaner.Cleaner = .init(gpa, try t.sub(&hb, "home"), try t.sub(&tb, "tmp/"));
    defer cl.deinit();
    cl.trash_fn = recordTrash;
    cl.sync = true;
    cl.scan();
    const trash = &cl.cats[@backingInt(cleaner.Kind.trash)];
    try std.testing.expectEqual(@as(usize, 3), trash.items().len);
    var gb: [160]u8 = undefined;
    var wb: [160]u8 = undefined;
    const freed = try duBytes(try t.sub(&gb, "home/.Trash/good")) + try duBytes(try t.sub(&wb, "home/.Trash/-rf two words"));
    for (&cl.cats) |*c| c.selected = c.spec.kind == .trash;
    cl.clean();
    try std.testing.expectEqual(freed, cl.last.?.deleted);
    try std.testing.expectEqual(@as(u32, 1), cl.last.?.failed);
    try std.testing.expectEqual(@as(usize, 0), trashed.items.len);
    try t.sh("test ! -e home/.Trash/good && test ! -e 'home/.Trash/-rf two words' && test -e home/.Trash/stuck/held", .{});
}

test "emptying a Trash with more items than one batch deletes all of them" {
    const t = try Tmp.make();
    defer t.remove();
    defer clearTrashed();
    try t.sh("mkdir -p home/.Trash tmp && cd home/.Trash && for i in $(seq 1 250); do touch f$i; done", .{});
    var hb: [128]u8 = undefined;
    var tb: [128]u8 = undefined;
    var cl: cleaner.Cleaner = .init(gpa, try t.sub(&hb, "home"), try t.sub(&tb, "tmp/"));
    defer cl.deinit();
    cl.trash_fn = recordTrash;
    cl.sync = true;
    cl.scan();
    try std.testing.expectEqual(@as(usize, 250), cl.cats[@backingInt(cleaner.Kind.trash)].items().len);
    for (&cl.cats) |*c| c.selected = c.spec.kind == .trash;
    cl.clean();
    try std.testing.expectEqual(@as(u32, 0), cl.last.?.failed);
    try t.sh("test -z \"$(ls -A home/.Trash)\"", .{});
}

test "a repeat scan lists no unchanged folder, and a change shows in the next scan" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p home/Library/Caches/com.vendor.app/data tmp && dd if=/dev/urandom of=home/Library/Caches/com.vendor.app/data/blob bs=4096 count=20 2>/dev/null", .{});
    var hb: [128]u8 = undefined;
    var tb: [128]u8 = undefined;
    var cl: cleaner.Cleaner = .init(gpa, try t.sub(&hb, "home"), try t.sub(&tb, "tmp/"));
    defer cl.deinit();
    cl.sync = true;
    const caches = &cl.cats[@backingInt(cleaner.Kind.caches)];
    cl.scan();
    const first = caches.bytes();
    try std.testing.expect(cl.listed > 0);
    cl.scan();
    try std.testing.expectEqual(@as(u64, 0), cl.listed);
    try std.testing.expectEqual(first, caches.bytes());
    try t.sh("dd if=/dev/urandom of=home/Library/Caches/com.vendor.app/data/more bs=4096 count=7 2>/dev/null", .{});
    cl.scan();
    try std.testing.expectEqual(@as(u64, 1), cl.listed);
    var cb: [160]u8 = undefined;
    try std.testing.expectEqual(try duBytes(try t.sub(&cb, "home/Library/Caches/com.vendor.app")), caches.bytes());
    try std.testing.expectEqual(@as(u64, 2), caches.files());
}

test "a file rewritten in place inside an old temporary folder keeps that folder out of the next scan" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p home tmp/old/inner && printf o > tmp/old/inner/file && touch -t 202001010000 tmp/old/inner/file tmp/old/inner tmp/old", .{});
    var hb: [128]u8 = undefined;
    var tb: [128]u8 = undefined;
    var cl: cleaner.Cleaner = .init(gpa, try t.sub(&hb, "home"), try t.sub(&tb, "tmp/"));
    defer cl.deinit();
    cl.sync = true;
    const temp = &cl.cats[@backingInt(cleaner.Kind.temporary)];
    cl.scan();
    try std.testing.expectEqual(@as(usize, 1), temp.items().len);
    try std.testing.expect(std.mem.endsWith(u8, temp.items()[0].path, "tmp/old"));
    try t.sh("printf n > tmp/old/inner/file", .{});
    cl.scan();
    try std.testing.expectEqual(@as(usize, 0), temp.items().len);
}

test "cleaning the developer category removes clean worktrees with git" {
    const t = try Tmp.make();
    defer t.remove();
    defer clearTrashed();
    try t.sh("mkdir -p devv/repo && cd devv/repo && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init && git worktree add -q ../spare -b spare && dd if=/dev/urandom of=../spare/data bs=4096 count=8 2>/dev/null && git -C ../spare add data && git -C ../spare -c user.email=t@t -c user.name=t commit -q -m data", .{});
    var cl: cleaner.Cleaner = .init(gpa, t.path(), "");
    defer cl.deinit();
    cl.trash_fn = recordTrash;
    cl.sync = true;
    cl.scan();
    const dev = &cl.cats[@backingInt(cleaner.Kind.developer)];
    try std.testing.expectEqual(@as(usize, 1), dev.items().len);
    try std.testing.expect(dev.items()[0].repo != null);
    var sb: [160]u8 = undefined;
    try std.testing.expectEqual(try duBytes(try t.sub(&sb, "devv/spare")), dev.bytes());
    for (&cl.cats) |*c| c.selected = c.spec.kind == .developer;
    try std.testing.expect(cl.selectedForever());
    cl.clean();
    try std.testing.expectEqual(@as(usize, 0), trashed.items.len);
    try t.sh("test ! -e devv/spare && git -C devv/repo rev-parse -q --verify refs/heads/spare >/dev/null", .{});
    try std.testing.expectEqual(@as(usize, 0), dev.items().len);
}

test "a temporary file changed after the scan is left alone, and one that vanished is not counted as failed" {
    const t = try Tmp.make();
    defer t.remove();
    defer clearTrashed();
    try t.sh("mkdir -p home tmp && printf a > tmp/busy.log && printf b > tmp/old.log && printf c > tmp/gone.log && touch -t 202001010000 tmp/busy.log tmp/old.log tmp/gone.log", .{});
    var hb: [128]u8 = undefined;
    var tb: [128]u8 = undefined;
    var cl: cleaner.Cleaner = .init(gpa, try t.sub(&hb, "home"), try t.sub(&tb, "tmp/"));
    defer cl.deinit();
    cl.trash_fn = recordTrash;
    cl.sync = true;
    cl.scan();
    try std.testing.expectEqual(@as(usize, 3), cl.cats[@backingInt(cleaner.Kind.temporary)].items().len);
    try t.sh("touch tmp/busy.log && rm tmp/gone.log", .{});
    cl.clean();
    try std.testing.expectEqual(@as(usize, 1), trashed.items.len);
    try std.testing.expect(std.mem.endsWith(u8, trashed.items[0], "tmp/old.log"));
    try std.testing.expectEqual(@as(u32, 2), cl.last.?.kept);
    try std.testing.expectEqual(@as(u32, 0), cl.last.?.failed);
}

test "a worktree that gained unreferenced commits after the scan is kept" {
    const t = try Tmp.make();
    defer t.remove();
    defer clearTrashed();
    try t.sh("mkdir -p devv/repo && cd devv/repo && git init -q -b main && git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init && git worktree add -q ../spare -b spare", .{});
    var cl: cleaner.Cleaner = .init(gpa, t.path(), "");
    defer cl.deinit();
    cl.trash_fn = recordTrash;
    cl.sync = true;
    cl.scan();
    try std.testing.expectEqual(@as(usize, 1), cl.cats[@backingInt(cleaner.Kind.developer)].items().len);
    try t.sh("git -C devv/spare checkout -q --detach && git -C devv/spare -c user.email=t@t -c user.name=t commit -q --allow-empty -m lost", .{});
    for (&cl.cats) |*c| c.selected = c.spec.kind == .developer;
    cl.clean();
    try t.sh("test -e devv/spare", .{});
    try std.testing.expectEqual(@as(u32, 1), cl.last.?.kept);
    try std.testing.expectEqual(@as(u32, 0), cl.last.?.failed);
}

fn refuse(_: c_int, _: c_int) callconv(.c) c_int {
    return -1;
}

var sent: std.ArrayList([2]c_int) = .empty;

fn record(pid: c_int, sig: c_int) callconv(.c) c_int {
    sent.append(gpa, .{ pid, sig }) catch return -1;
    return 0;
}

test "quitting refuses itself and other users' processes" {
    defer sent.clearAndFree(gpa);
    const launchd = 1;
    const root = 0;
    const mine = 4242;
    var s: procs.Sampler = .init(gpa, "/");
    defer s.deinit();
    try s.procs.append(gpa, .{ .pid = s.self_pid, .uid = s.uid });
    try s.procs.append(gpa, .{ .pid = launchd, .uid = root });
    try s.procs.append(gpa, .{ .pid = mine, .uid = s.uid });
    try std.testing.expectError(error.Itself, s.quit(s.self_pid, .quit, record));
    if (s.uid != root) try std.testing.expectError(error.NotYours, s.quit(launchd, .force, record));
    try s.quit(mine, .force, record);
    try s.quit(mine, .quit, record);
    try std.testing.expectEqualSlices([2]c_int, &.{ .{ mine, @backingInt(std.c.SIG.KILL) }, .{ mine, @backingInt(std.c.SIG.TERM) } }, sent.items);
    try std.testing.expectError(error.Failed, s.quit(mine, .quit, refuse));
}

test "quitting refuses loginwindow, which would end the login session" {
    defer sent.clearAndFree(gpa);
    var s: procs.Sampler = .init(gpa, "/");
    defer s.deinit();
    s.sample(1);
    const window = procNamed(&s, "loginwindow") orelse return error.SkipZigTest;
    if (window.uid != s.uid) return error.SkipZigTest;
    const pid = window.pid;
    try std.testing.expectError(error.Protected, s.quit(pid, .quit, record));
    try std.testing.expectError(error.Protected, s.quit(pid, .force, record));
    try std.testing.expectEqual(@as(usize, 0), sent.items.len);
    const copy = 4243;
    try s.procs.append(gpa, .{ .pid = copy, .uid = s.uid, .name = "loginwindow", .bundle = "/Users/someone/Applications/loginwindow.app" });
    try s.quit(copy, .quit, record);
    try std.testing.expectEqual(@as(usize, 1), sent.items.len);
}

test "quitting signals nothing when the pid now names a different process" {
    defer sent.clearAndFree(gpa);
    var s: procs.Sampler = .init(gpa, "/");
    defer s.deinit();
    s.sample(1);
    const parent = getppid();
    const p = s.find(parent) orelse return error.SkipZigTest;
    if (p.uid != s.uid) return error.SkipZigTest;
    const known = s.cache.getPtr(parent) orelse return error.SkipZigTest;
    if (known.start == 0) return error.SkipZigTest;
    try s.quit(parent, .quit, record);
    try std.testing.expectEqual(@as(usize, 1), sent.items.len);
    known.start += 1;
    try std.testing.expectError(error.Gone, s.quit(parent, .quit, record));
    try std.testing.expectEqual(@as(usize, 1), sent.items.len);
}

const chrome = "/Applications/Google Chrome.app";
const chrome_main = 7001;
const chrome_helper = 7002;
var asked: std.ArrayList(i32) = .empty;
var still_alive = true;

fn askChromeMain(pid: i32, bundle: []const u8) bool {
    asked.append(gpa, pid) catch return false;
    return pid == chrome_main and std.mem.eql(u8, bundle, chrome);
}

fn notAnApp(_: i32, _: []const u8) bool {
    return false;
}

fn fakeAlive(_: i32, _: u64) bool {
    return still_alive;
}

fn quitApp(a: *App) !void {
    a.live = false;
    a.send = record;
    a.alive = fakeAlive;
    try a.sampler.procs.append(gpa, .{ .pid = chrome_helper, .uid = a.sampler.uid, .name = "Google Chrome Helper", .bundle = chrome, .memory = 300, .known = true });
    try a.sampler.procs.append(gpa, .{ .pid = chrome_main, .uid = a.sampler.uid, .name = "Google Chrome", .bundle = chrome, .memory = 100, .known = true });
    a.order();
    a.selected = .{ .group = a.table.groups.items[0].key };
}

test "quit asks an app's main process the AppKit way and signals no helper" {
    defer sent.clearAndFree(gpa);
    defer asked.clearAndFree(gpa);
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    try quitApp(&a);
    a.terminate_app = askChromeMain;
    a.quitSelected();
    try std.testing.expectEqual(@as(usize, 0), sent.items.len);
    try std.testing.expectEqual(@as(i32, chrome_main), asked.items[asked.items.len - 1]);
    try std.testing.expectEqual(@as(usize, 1), a.leaving_count);
    try std.testing.expectEqual(@as(i32, chrome_main), a.leaving[0].pid);
}

test "quit signals a process that is not an app, and force quit never asks" {
    defer sent.clearAndFree(gpa);
    defer asked.clearAndFree(gpa);
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    try quitApp(&a);
    a.terminate_app = notAnApp;
    a.quitSelected();
    try std.testing.expectEqual(@as(usize, 2), sent.items.len);
    try std.testing.expectEqual(@as(c_int, @backingInt(std.c.SIG.TERM)), sent.items[0][1]);
    sent.clearRetainingCapacity();
    a.selected = .{ .group = a.table.groups.items[0].key };
    a.terminate_app = askChromeMain;
    asked.clearRetainingCapacity();
    a.force = true;
    a.quitSelected();
    try std.testing.expectEqual(@as(usize, 0), asked.items.len);
    try std.testing.expectEqual(@as(usize, 2), sent.items.len);
    try std.testing.expectEqual(@as(c_int, @backingInt(std.c.SIG.KILL)), sent.items[0][1]);
}

test "a group's root process comes first when its processes are signalled" {
    var pids = [_]i32{ 5, 3, 9 };
    var parents = [_]i32{ 3, 1, 5 };
    procs.rootsFirst(&pids, &parents);
    try std.testing.expectEqual(@as(i32, 3), pids[0]);
    try std.testing.expectEqual(@as(i32, 1), parents[0]);
}

test "a quit is forgotten when the process exits, and offered for Force Quit when it stays" {
    const app = @import("app.zig");
    defer sent.clearAndFree(gpa);
    defer asked.clearAndFree(gpa);
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    try quitApp(&a);
    a.terminate_app = askChromeMain;
    const chosen = a.selected.?;
    still_alive = true;
    defer still_alive = true;
    a.quitSelected();
    try std.testing.expect(a.selected == null);
    try std.testing.expect(a.tick(100) <= app.quit_poll);
    try std.testing.expectEqual(@as(usize, 1), a.leaving_count);
    _ = a.tick(100 + app.quit_grace + 0.1);
    try std.testing.expectEqual(@as(usize, 0), a.leaving_count);
    try std.testing.expectEqual(chosen.group, a.selected.?.group);

    a.quitSelected();
    a.last = 100;
    still_alive = false;
    _ = a.tick(200);
    try std.testing.expectEqual(@as(usize, 0), a.leaving_count);
    try std.testing.expect(a.selected == null);
    try std.testing.expectEqual(app.never_sampled, a.last);
}

test "the sampler reads this machine" {
    var s: procs.Sampler = .init(gpa, "/");
    defer s.deinit();
    s.sample(0);
    s.sample(1);
    const fewest_procs = 10;
    try std.testing.expect(s.procs.items.len > fewest_procs);
    const me = s.find(s.self_pid).?;
    try std.testing.expect(me.threads >= 1);
    try std.testing.expect(me.cpu_time_ns > 0);
    try std.testing.expect(me.user.len > 0);
    try std.testing.expect(s.system.mem_total > s.system.mem_used);
    try std.testing.expect(s.system.disk_total > s.system.disk_free);
}

test "a reading taken apart from the sampler applies to the same result as a sample" {
    var s: procs.Sampler = .init(gpa, "/");
    defer s.deinit();
    var r: procs.Reading = .{ .gpa = gpa };
    defer r.deinit();
    r.read(true);
    s.apply(r.items.items, 0);
    r.read(true);
    s.apply(r.items.items, 1);
    const fewest_procs = 10;
    try std.testing.expect(s.procs.items.len > fewest_procs);
    try std.testing.expectEqual(@as(usize, 2), s.samples);
    const me = s.find(s.self_pid).?;
    try std.testing.expect(me.known);
    try std.testing.expect(me.threads >= 1);
    try std.testing.expect(me.cpu_time_ns > 0);
    try std.testing.expect(me.memory > 0);
    r.read(false);
    s.apply(r.items.items, 2);
    try std.testing.expectEqual(@as(u32, 0), s.find(s.self_pid).?.threads);
}

test "a process whose kernel counters sit at the u64 limit samples without overflowing" {
    var s: procs.Sampler = .init(gpa, "/");
    defer s.deinit();
    var r: procs.Reading = .{ .gpa = gpa };
    defer r.deinit();
    r.read(false);
    for (r.items.items) |*raw| if (raw.pid == s.self_pid) {
        raw.cpu_ticks = std.math.maxInt(u64);
        raw.disk = std.math.maxInt(u64);
        raw.energy = std.math.maxInt(u64);
    };
    s.apply(r.items.items, 0);
    s.apply(r.items.items, 1);
    const me = s.find(s.self_pid).?;
    try std.testing.expect(me.known);
    try std.testing.expect(me.cpu_time_ns > 0);
}

test "with a reader thread, a tick starts a sample and the main queue finishes it" {
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    a.async_sampling = true;
    _ = a.tick(10);
    try std.testing.expectEqual(@as(usize, 0), a.sampler.samples);
    var spins: usize = 0;
    while (a.sampler.samples == 0 and spins < max_spins) : (spins += 1) spin();
    try std.testing.expectEqual(@as(usize, 1), a.sampler.samples);
    try std.testing.expect(a.sampler.find(a.sampler.self_pid) != null);
    try std.testing.expect(a.everyone.groups.items.len > 0);
    _ = a.tick(20);
    spins = 0;
    while (a.sampler.samples == 1 and spins < max_spins) : (spins += 1) spin();
    try std.testing.expectEqual(@as(usize, 2), a.sampler.samples);
}

test "with a reader thread, opening a threads page during a read still shows thread counts at once" {
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    a.async_sampling = true;
    a.page = .overview;
    _ = a.tick(10);
    a.page = .processes;
    _ = a.tick(10.05);
    var spins: usize = 0;
    while (a.sampler.samples == 0 and spins < max_spins) : (spins += 1) spin();
    try std.testing.expectEqual(@as(usize, 1), a.sampler.samples);
    _ = a.tick(10.2);
    spins = 0;
    while (a.sampler.samples == 1 and spins < max_spins) : (spins += 1) spin();
    try std.testing.expect(a.sampler.find(a.sampler.self_pid).?.threads >= 1);
}

test "thread counts are read only on the pages that show them, and at once when one opens" {
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    a.page = .overview;
    _ = a.tick(10);
    const me = a.sampler.self_pid;
    try std.testing.expectEqual(@as(u32, 0), a.sampler.find(me).?.threads);
    try std.testing.expectEqual(@as(u64, 0), a.sampler.system.threads);
    a.page = .processes;
    _ = a.tick(10.5);
    try std.testing.expectEqual(@as(usize, 2), a.sampler.samples);
    try std.testing.expect(a.sampler.find(me).?.threads >= 1);
    a.page = .cpu;
    _ = a.tick(10.6);
    try std.testing.expectEqual(@as(usize, 2), a.sampler.samples);
}

test "processes group under their outermost app" {
    try std.testing.expectEqualStrings("/Applications/Zed.app", procs.outerBundle("/Applications/Zed.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper"));
    try std.testing.expectEqualStrings("", procs.outerBundle("/usr/libexec/logd"));
    const zed = "/Applications/Zed.app";
    const items = [_]procs.Proc{
        .{ .pid = 10, .uid = me_uid, .name = "Zed", .bundle = zed, .memory = 300, .cpu = 2, .threads = 20, .known = true },
        .{ .pid = 11, .uid = me_uid, .name = "Zed Helper", .bundle = zed, .memory = 200, .cpu = 1, .threads = 5, .known = true },
        .{ .pid = 12, .uid = me_uid, .name = "zsh", .memory = 50, .known = true },
        .{ .pid = 1, .uid = 0, .name = "launchd", .memory = 900, .known = true },
    };
    var expanded: std.AutoHashMapUnmanaged(u64, void) = .empty;
    defer expanded.deinit(gpa);
    var t: groups.Table = .{ .gpa = gpa };
    defer t.deinit();
    try t.build(&items, .{ .show = .all, .uid = me_uid }, &expanded);
    try std.testing.expectEqual(@as(usize, 3), t.groups.items.len);
    try std.testing.expectEqualStrings("launchd", t.groups.items[0].name);
    const g = t.groups.items[1];
    try std.testing.expectEqualStrings("Zed", g.name);
    try std.testing.expectEqual(@as(u32, 2), g.count);
    try std.testing.expectEqual(@as(u64, 500), g.memory);
    try std.testing.expectEqual(@as(u32, 25), g.threads);
    try std.testing.expectEqual(@as(i32, 10), g.pid);
    try std.testing.expectEqual(@as(usize, 3), t.rows.items.len);
    try expanded.put(gpa, g.key, {});
    try t.build(&items, .{ .show = .all, .uid = me_uid }, &expanded);
    try std.testing.expectEqual(@as(usize, 5), t.rows.items.len);
    var pids: std.ArrayList(i32) = .empty;
    defer pids.deinit(gpa);
    try t.pidsOf(t.group(g.key).?, &items, &pids);
    std.mem.sort(i32, pids.items, {}, std.sort.asc(i32));
    try std.testing.expectEqualSlices(i32, &.{ 10, 11 }, pids.items);
    try t.build(&items, .{ .show = .apps, .uid = me_uid }, &expanded);
    try std.testing.expectEqual(@as(usize, 1), t.groups.items.len);
    try t.build(&items, .{ .show = .system, .uid = me_uid }, &expanded);
    try std.testing.expectEqualStrings("launchd", t.groups.items[0].name);
    try t.build(&items, .{ .show = .mine, .uid = me_uid, .sort = .name }, &expanded);
    try std.testing.expectEqualStrings("Zed", t.groups.items[0].name);
    try std.testing.expectEqualStrings("zsh", t.groups.items[1].name);
    try t.build(&items, .{ .show = .all, .uid = me_uid, .query = "helper" }, &expanded);
    try std.testing.expectEqual(@as(usize, 1), t.shown);
}

fn expectGroups(t: *const groups.Table, names: []const []const u8) !void {
    errdefer for (t.groups.items) |g| std.debug.print("  group {s}\n", .{g.name});
    try std.testing.expectEqual(names.len, t.groups.items.len);
    for (names, t.groups.items) |n, g| try std.testing.expectEqualStrings(n, g.name);
}

test "searching processes ranks groups by match, and a picked app wins a tie" {
    const tmp = try Tmp.make();
    defer tmp.remove();
    try tmp.sh("mkdir -p 'Twin A.app' 'Twin B.app'", .{});
    var b1: [128]u8 = undefined;
    var b2: [128]u8 = undefined;
    const twin_a = try tmp.sub(&b1, "Twin A.app");
    const twin_b = try tmp.sub(&b2, "Twin B.app");
    const items = [_]procs.Proc{
        .{ .pid = 1, .uid = me_uid, .name = "zsh", .memory = 900 },
        .{ .pid = 2, .uid = me_uid, .name = "lemonaded", .memory = 800 },
        .{ .pid = 3, .uid = me_uid, .name = "Activity Monitor", .bundle = "/Applications/Activity Monitor.app", .memory = 700 },
        .{ .pid = 4, .uid = me_uid, .name = "monitorpro", .bundle = "/Applications/Monitor Pro.app", .memory = 100 },
        .{ .pid = 5, .uid = me_uid, .name = "twin", .bundle = twin_a, .memory = 60 },
        .{ .pid = 6, .uid = me_uid, .name = "twin", .bundle = twin_b, .memory = 50 },
    };
    var expanded: std.AutoHashMapUnmanaged(u64, void) = .empty;
    var t: groups.Table = .{ .gpa = gpa };
    defer t.deinit();
    try t.build(&items, .{ .show = .all, .uid = me_uid, .query = "mon" }, &expanded);
    try expectGroups(&t, &.{ "Monitor Pro", "Activity Monitor", "lemonaded" });

    const now = 10_000;
    var ledger: usage.Ledger = .{ .gpa = gpa, .home = tmp.path() };
    defer ledger.deinit();
    try t.build(&items, .{ .show = .all, .uid = me_uid, .query = "twin", .ledger = &ledger, .now = now }, &expanded);
    try expectGroups(&t, &.{ "Twin A", "Twin B" });
    ledger.pick(twin_b);
    try t.build(&items, .{ .show = .all, .uid = me_uid, .query = "twin", .ledger = &ledger, .now = now }, &expanded);
    try expectGroups(&t, &.{ "Twin B", "Twin A" });
    try t.build(&items, .{ .show = .all, .uid = me_uid, .ledger = &ledger, .now = now }, &expanded);
    try std.testing.expectEqualStrings("zsh", t.groups.items[0].name);
}

test "a table build hashes each shown process once per build" {
    const zed = "/Applications/Zed.app";
    const items = [_]procs.Proc{
        .{ .pid = 10, .uid = me_uid, .name = "Zed", .bundle = zed, .memory = 300 },
        .{ .pid = 11, .uid = me_uid, .name = "Zed Helper", .bundle = zed, .memory = 200 },
        .{ .pid = 12, .uid = me_uid, .name = "zsh", .memory = 100 },
        .{ .pid = 13, .uid = me_uid + 1, .name = "other", .memory = 50 },
    };
    var t: groups.Table = .{ .gpa = gpa };
    defer t.deinit();
    const none: std.AutoHashMapUnmanaged(u64, void) = .empty;
    try t.build(&items, .{ .show = .mine, .uid = me_uid }, &none);
    try std.testing.expectEqual(@as(usize, 3), t.hashes);
    try std.testing.expectEqual(@as(usize, 2), t.groups.items.len);
    try t.build(&items, .{ .show = .mine, .uid = me_uid }, &none);
    try std.testing.expectEqual(@as(usize, 6), t.hashes);
}

fn expectApps(a: *const App, names: []const []const u8) !void {
    errdefer for (a.app_rows.items) |r| std.debug.print("  app {s}\n", .{a.inventory.apps.items[r].name});
    try std.testing.expectEqual(names.len, a.app_rows.items.len);
    for (names, a.app_rows.items) |n, r| try std.testing.expectEqualStrings(n, a.inventory.apps.items[r].name);
}

fn appIndex(a: *const App, name: []const u8) !usize {
    for (a.inventory.apps.items, 0..) |info, i| if (std.mem.eql(u8, info.name, name)) return i;
    return error.NoSuchApp;
}

test "searching apps ranks the best match first, and a picked or recently run app wins a tie" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p 'Apps/Activity Monitor.app' 'Apps/Monitor Pro.app' Apps/Lemonade.app 'Apps/Twin A.app' 'Apps/Twin B.app' 'Apps/Mail One.app' 'Apps/Mail Two.app'", .{});
    var ab: [128]u8 = undefined;
    const dirs = [_][]const u8{try t.sub(&ab, "Apps")};
    var a: App = .init(gpa, t.path(), "", &dirs);
    defer a.deinit();
    a.inventory.sync = true;
    a.inventory.load();
    a.app_query.set("mon");
    a.refresh();
    try expectApps(&a, &.{ "Monitor Pro", "Activity Monitor", "Mail One", "Lemonade" });

    a.app_query.set("twin");
    a.refresh();
    try expectApps(&a, &.{ "Twin A", "Twin B" });
    a.selectApp(try appIndex(&a, "Twin B"));
    a.app_query.set("twi");
    a.refresh();
    try expectApps(&a, &.{ "Twin B", "Twin A" });

    a.app_query.set("mail");
    a.refresh();
    try expectApps(&a, &.{ "Mail One", "Mail Two" });
    a.usage.observe(&.{.{ .pid = 9, .uid = me_uid, .bundle = a.inventory.apps.items[try appIndex(&a, "Mail Two")].path }}, a.now() - std.time.s_per_min);
    a.refresh();
    try expectApps(&a, &.{ "Mail Two", "Mail One" });

    a.app_query.clear();
    a.refresh();
    try expectApps(&a, &.{ "Activity Monitor", "Lemonade", "Mail One", "Mail Two", "Monitor Pro", "Twin A", "Twin B" });
}

fn expectRanked(query: []const u8, best_first: []const []const u8) !void {
    for (best_first, 0..) |text, i| {
        const s = fuzzy.score(query, text) orelse {
            std.debug.print("\"{s}\" does not match \"{s}\"\n", .{ query, text });
            return error.NoMatch;
        };
        if (i == 0) continue;
        const above = fuzzy.score(query, best_first[i - 1]).?;
        if (above <= s) {
            std.debug.print("\"{s}\": \"{s}\" ({d}) should rank above \"{s}\" ({d})\n", .{ query, best_first[i - 1], above, text, s });
            return error.WrongOrder;
        }
    }
}

test "the matcher ranks a prefix, then a word start, then a run inside a word, then scattered letters" {
    try expectRanked("mon", &.{ "Monitor", "Activity Monitor", "Mail One", "Lemonade" });
    try expectRanked("act", &.{ "Activity Monitor", "Contacts", "Raycast" });
    try expectRanked("vsc", &.{ "Visual Studio Code", "Movies Scanner" });
    try expectRanked("chrome", &.{ "Chrome", "Google Chrome", "Google Chrome Helper (Renderer)" });
}

test "the matcher ignores case and matches camel-case word starts" {
    try std.testing.expect(fuzzy.score("SAFARI", "Safari") != null);
    try expectRanked("wk", &.{ "WebKit", "awkward" });
}

test "the matcher tolerates a typo in queries of five letters or more, below an exact match" {
    try std.testing.expect(fuzzy.score("twin", "Activity Monitor") == null);
    try std.testing.expect(fuzzy.score("chorme", "Google Chrome") != null);
    try std.testing.expect(fuzzy.score("sfaari", "Safari") != null);
    try std.testing.expect(fuzzy.score("termnal", "Terminal") != null);
    try std.testing.expect(fuzzy.score("tirminal", "Terminal") != null);
    try expectRanked("notes", &.{ "Notes", "Nodes" });
    try std.testing.expect(fuzzy.score("cx", "Chrome") == null);
    try std.testing.expect(fuzzy.score("xcode", "Calculator") == null);
    try std.testing.expect(fuzzy.score("chorme", "Calendar") == null);
}

test "the matcher matches an empty query to everything and nothing to an empty text" {
    try std.testing.expect(fuzzy.score("", "Finder") != null);
    try std.testing.expect(fuzzy.score("a", "") == null);
}

const MH_MAGIC_64: u32 = 0xfeedfacf;
const FAT_MAGIC: u32 = 0xcafebabe;
const FAT_MAGIC_64: u32 = 0xcafebabf;
const CPU_TYPE_ARM64: u32 = 0x0100000c;
const CPU_TYPE_X86_64: u32 = 0x01000007;
const fat_arch_size = 20;
const fat_arch_64_size = 32;
const fat_header_size = 8;
const mach_header_64_size = 32;

fn header64(cpu: u32) [mach_header_64_size]u8 {
    var h: [mach_header_64_size]u8 = @splat(0);
    std.mem.writeInt(u32, h[0..4], MH_MAGIC_64, .little);
    std.mem.writeInt(u32, h[4..8], cpu, .little);
    return h;
}

fn fatHeader(magic: u32, step: usize, cpus: []const u32) [128]u8 {
    var h: [128]u8 = @splat(0);
    std.mem.writeInt(u32, h[0..4], magic, .big);
    std.mem.writeInt(u32, h[4..8], @intCast(cpus.len), .big);
    for (cpus, 0..) |cpu, i| std.mem.writeInt(u32, h[fat_header_size + i * step ..][0..4], cpu, .big);
    return h;
}

test "an app's kind comes from its Mach-O header" {
    try std.testing.expectEqual(apps.Kind.apple, apps.kindOf(&header64(CPU_TYPE_ARM64)));
    try std.testing.expectEqual(apps.Kind.intel, apps.kindOf(&header64(CPU_TYPE_X86_64)));
    try std.testing.expectEqual(apps.Kind.universal, apps.kindOf(&fatHeader(FAT_MAGIC, fat_arch_size, &.{ CPU_TYPE_X86_64, CPU_TYPE_ARM64 })));
    try std.testing.expectEqual(apps.Kind.apple, apps.kindOf(&fatHeader(FAT_MAGIC_64, fat_arch_64_size, &.{CPU_TYPE_ARM64})));
    try std.testing.expectEqual(apps.Kind.unknown, apps.kindOf("#!/bin/sh\n"));
    const f = std.c.fopen("/usr/bin/true", "rb") orelse return error.Open;
    defer _ = std.c.fclose(f);
    var buf: [512]u8 = undefined;
    const n = std.c.fread(&buf, 1, buf.len, f);
    const archs = try run.capture(gpa, &.{ "/usr/bin/lipo", "-archs", "/usr/bin/true" });
    defer archs.deinit(gpa);
    const arm = std.mem.indexOf(u8, archs.out, "arm64") != null;
    const x86 = std.mem.indexOf(u8, archs.out, "x86_64") != null;
    const want: apps.Kind = if (arm and x86) .universal else if (arm) .apple else .intel;
    try std.testing.expectEqual(want, apps.kindOf(buf[0..n]));
}

test "bytes, durations and dates read as Finder shows them" {
    var b: [32]u8 = undefined;
    try std.testing.expectEqualStrings("999 B", procs.bytes(&b, 999));
    try std.testing.expectEqualStrings("1.5 MB", procs.bytes(&b, 1_500_000));
    try std.testing.expectEqualStrings("120 GB", procs.bytes(&b, 120_000_000_000));
    try std.testing.expectEqualStrings("0:01.50", procs.duration(&b, 1_500_000_000));
    const min = std.time.s_per_min;
    const hour = std.time.s_per_hour;
    const day = std.time.s_per_day;
    try std.testing.expectEqualStrings("1:01:05", procs.duration(&b, (hour + min + 5) * std.time.ns_per_s));
    const now: i64 = 1_800_000_000;
    try std.testing.expectEqualStrings("–", procs.ago(&b, now, 0));
    try std.testing.expectEqualStrings("Just now", procs.ago(&b, now, now - 10));
    try std.testing.expectEqualStrings("5 min ago", procs.ago(&b, now, now - 5 * min));
    try std.testing.expectEqualStrings("3 hours ago", procs.ago(&b, now, now - 3 * hour));
    try std.testing.expectEqualStrings("Yesterday", procs.ago(&b, now, now - 30 * hour));
    try std.testing.expectEqualStrings("4 days ago", procs.ago(&b, now, now - 4 * day));
    try std.testing.expectEqualStrings("3 weeks ago", procs.ago(&b, now, now - 3 * std.time.s_per_week));
    try std.testing.expectEqualStrings("5 months ago", procs.ago(&b, now, now - 5 * 30 * day));
    try std.testing.expectEqualStrings("1 year ago", procs.ago(&b, now, now - 400 * day));
    try std.testing.expectEqualStrings("2 years ago", procs.ago(&b, now, now - 800 * day));
    try std.testing.expectEqualStrings("7m", metrics.uptime(&b, 7 * min + 30));
    try std.testing.expectEqualStrings("5h 7m", metrics.uptime(&b, 5 * hour + 7 * min));
    try std.testing.expectEqualStrings("2d 5h", metrics.uptime(&b, 2 * day + 5 * hour + 7 * min));
}

test "Full Disk Access is read from whether the TCC database opens" {
    const t = try Tmp.make();
    defer t.remove();
    try std.testing.expect(!fda.granted(t.path()));
    try t.sh("mkdir -p 'Library/Application Support/com.apple.TCC' && printf x > 'Library/Application Support/com.apple.TCC/TCC.db'", .{});
    try std.testing.expect(fda.granted(t.path()));
    try t.sh("chmod 000 'Library/Application Support/com.apple.TCC/TCC.db'", .{});
    if (std.c.getuid() != 0) try std.testing.expect(!fda.granted(t.path()));
    const home = std.mem.span(std.c.getenv("HOME").?);
    var p: [1024]u8 = undefined;
    const db = try std.fmt.bufPrint(&p, "{s}/Library/Application Support/com.apple.TCC/TCC.db", .{home});
    const readable = try run.capture(gpa, &.{ "/bin/test", "-r", db });
    defer readable.deinit(gpa);
    try std.testing.expectEqual(readable.code == 0, fda.granted(home));
}

test "the guide sits under System Settings, or low in the middle, inside the screen" {
    const screen: objc.CGRect = .{ .origin = .{ .x = 0, .y = 25 }, .size = .{ .width = 1440, .height = 875 } };
    const settings: objc.CGRect = .{ .origin = .{ .x = 400, .y = 300 }, .size = .{ .width = 700, .height = 500 } };
    const under = fda.anchor(settings, screen);
    try std.testing.expectEqual(midX(settings), midX(under));
    try std.testing.expect(under.origin.y < settings.origin.y);
    try std.testing.expect(under.origin.y + under.size.height > settings.origin.y);
    try expectInside(under, screen);

    const alone = fda.anchor(null, screen);
    try std.testing.expectEqual(midX(screen), midX(alone));
    try std.testing.expect(alone.origin.y - screen.origin.y < screen.size.height / 4);
    try expectInside(alone, screen);

    const off_corner = fda.anchor(.{ .origin = .{ .x = 1300, .y = 0 }, .size = .{ .width = 300, .height = 60 } }, screen);
    try expectInside(off_corner, screen);
}

fn midX(r: objc.CGRect) f64 {
    return r.origin.x + r.size.width / 2;
}

fn expectInside(r: objc.CGRect, screen: objc.CGRect) !void {
    try std.testing.expect(r.origin.x > screen.origin.x and r.origin.y > screen.origin.y);
    try std.testing.expect(r.origin.x + r.size.width < screen.origin.x + screen.size.width);
    try std.testing.expect(r.origin.y + r.size.height < screen.origin.y + screen.size.height);
}

test "the drag card hands over the app's file URL and allows a copy" {
    const pool = objc.Pool.push();
    defer pool.pop();
    _ = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
    const item = fda.draggingItem("/Applications/Safari.app");
    defer objc.release(item);
    const writer = objc.msg(objc.Object, item, "item", .{});
    try std.testing.expect(objc.msg(objc.BOOL, writer, "isKindOfClass:", .{objc.class("NSURL")}));
    try std.testing.expect(objc.msg(objc.BOOL, writer, "isFileURL", .{}));
    try std.testing.expectEqualStrings("/Applications/Safari.app", objc.fromNSString(objc.msg(?objc.Object, writer, "path", .{})));

    var g: fda.Guide = .{ .home = "/nonexistent", .on_granted = undefined };
    g.build();
    defer g.dismiss();
    const panel = g.panel.?;
    try std.testing.expect(!objc.msg(objc.BOOL, panel, "isVisible", .{}));
    try std.testing.expect(!objc.msg(objc.BOOL, panel, "hidesOnDeactivate", .{}));
    try std.testing.expectEqualStrings("Drag nanokeep into the Full Disk Access list", objc.fromNSString(objc.msg(?objc.Object, g.title.?, "stringValue", .{})));
    const card = g.card.?;
    const NSDraggingContextOutsideApplication = 0;
    const NSDragOperationCopy = 1;
    const mask = objc.msg(objc.NSUInteger, card, "draggingSession:sourceOperationMaskForDraggingContext:", .{ @as(?objc.Object, null), @as(objc.NSInteger, NSDraggingContextOutsideApplication) });
    try std.testing.expect(mask & NSDragOperationCopy != 0);
    const f = objc.msg(objc.CGRect, card, "frame", .{});
    const hit = objc.msg(?objc.Object, card, "hitTest:", .{objc.CGPoint{ .x = midX(f), .y = f.origin.y + f.size.height / 2 }});
    try std.testing.expectEqual(@as(?objc.Object, card), hit);
    const miss = objc.msg(?objc.Object, card, "hitTest:", .{objc.CGPoint{ .x = f.origin.x - 1, .y = f.origin.y }});
    try std.testing.expectEqual(@as(?objc.Object, null), miss);
    try std.testing.expect(g.item.len > 0);
    if (std.c.getenv("NANOKEEP_SHOT_GUIDE")) |out| {
        const content = objc.msg(objc.Object, panel, "contentView", .{});
        const bounds = objc.msg(objc.CGRect, content, "bounds", .{});
        const rep = objc.msg(objc.Object, content, "bitmapImageRepForCachingDisplayInRect:", .{bounds});
        objc.msg(void, content, "cacheDisplayInRect:toBitmapImageRep:", .{ bounds, rep });
        const NSBitmapImageFileTypePNG = 4;
        const png = objc.msg(objc.Object, rep, "representationUsingType:properties:", .{ @as(objc.NSUInteger, NSBitmapImageFileTypePNG), objc.msg(objc.Object, objc.class("NSDictionary"), "dictionary", .{}) });
        try std.testing.expect(objc.msg(objc.BOOL, png, "writeToFile:atomically:", .{ objc.nsString(std.mem.span(out)), objc.YES }));
    }
}

var access_asked: usize = 0;

fn recordAccess(_: *App) void {
    access_asked += 1;
}

const fake_name = "Fake Tool";
const fake_version = "2.4.1";
const second_name = "Second Tool";

const plist =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<plist version="1.0"><dict>
    \\<key>CFBundleName</key><string>
++ fake_name ++
    \\</string>
    \\<key>CFBundleExecutable</key><string>fake</string>
    \\<key>CFBundleShortVersionString</key><string>
++ fake_version ++
    \\</string>
    \\<key>CFBundleIdentifier</key><string>dev.nanokeep.fake</string>
    \\</dict></plist>
;

test "the window shows every page, asks before cleaning and before uninstalling" {
    const t = try Tmp.make();
    defer t.remove();
    defer clearTrashed();
    try t.sh("mkdir -p Library/Caches/com.vendor.big Library/Logs Apps/Fake.app/Contents/MacOS && dd if=/dev/urandom of=Library/Caches/com.vendor.big/blob bs=4096 count=40 2>/dev/null && printf x > Library/Logs/app.log && cp /usr/bin/true Apps/Fake.app/Contents/MacOS/fake && printf '%s' '{s}' > Apps/Fake.app/Contents/Info.plist", .{plist});
    var ab: [128]u8 = undefined;
    const dirs = [_][]const u8{try t.sub(&ab, "Apps")};
    var a: App = .init(gpa, t.path(), "", &dirs);
    defer a.deinit();
    a.cleaner.trash_fn = recordTrash;
    a.trash_app = recordTrash;
    a.access_fn = recordAccess;
    try t.sh("mkdir Downloads && chmod 000 Downloads", .{});
    a.cleaner.sync = true;
    a.inventory.sync = true;
    a.cleaner.scan();
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(compact_w, compact_h);
    tester.frame();
    try std.testing.expect(tester.hasText("Overview"));
    try tester.clickText("Processes");
    tester.settle(1);
    try std.testing.expect(tester.hasText("Force Quit"));
    try std.testing.expect(tester.hasText("Threads"));
    try std.testing.expect(tester.hasText("CPU Time"));
    try shot(&tester, "NANOKEEP_SHOT_PROCS");
    try tester.clickText("Apps");
    tester.settle(1);
    try std.testing.expect(tester.hasText(fake_name));
    try std.testing.expect(tester.hasText(fake_version));
    try std.testing.expect(a.inventory.apps.items[0].kind != .unknown);
    try std.testing.expect(tester.hasText(a.inventory.apps.items[0].kind.title()));
    try std.testing.expect(a.inventory.apps.items[0].measured);
    try shot(&tester, "NANOKEEP_SHOT_APPS");
    try tester.clickText(fake_name);
    tester.settle(1);
    try tester.clickText("Uninstall");
    tester.settle(1);
    try std.testing.expect(a.confirm_uninstall);
    try std.testing.expectEqual(@as(usize, 0), trashed.items.len);
    try tester.clickText("Move to Trash");
    tester.settle(1);
    try std.testing.expectEqual(@as(usize, 1), trashed.items.len);
    try std.testing.expect(std.mem.endsWith(u8, trashed.items[0], "Apps/Fake.app"));
    try std.testing.expect(!tester.hasText(fake_name));
    clearTrashed();
    try tester.clickText("Cleanup");
    tester.settle(1);
    try std.testing.expect(tester.hasText("Caches"));
    try std.testing.expect(tester.hasText("Temporary Files"));
    try std.testing.expect(tester.hasText("Modified"));
    try std.testing.expect(tester.hasText("Other files"));
    a.expanded[@backingInt(cleaner.Kind.caches)] = true;
    tester.settle(1);
    try std.testing.expect(tester.hasText("com.vendor.big"));
    try shot(&tester, "NANOKEEP_SHOT");
    try std.testing.expectEqual(@as(usize, 0), access_asked);
    const tall_h = 1400;
    tester.resize(compact_w, tall_h);
    tester.settle(1);
    try tester.clickText("Allow Full Disk Access");
    tester.settle(1);
    try std.testing.expectEqual(@as(usize, 1), access_asked);
    var label: [48]u8 = undefined;
    try tester.clickText(try cleanLabel(&label, &a));
    tester.settle(1);
    try std.testing.expect(a.confirm_clean);
    try std.testing.expectEqual(@as(usize, 0), trashed.items.len);
    try tester.clickText("Clean");
    tester.settle(1);
    try std.testing.expectEqual(@as(usize, 2), trashed.items.len);
}

test "Command-R does not start a scan while the clean dialog asks" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Library/Caches/com.vendor.big && dd if=/dev/urandom of=Library/Caches/com.vendor.big/blob bs=4096 count=8 2>/dev/null", .{});
    var a: App = .init(gpa, t.path(), "", &.{});
    defer a.deinit();
    a.cleaner.sync = true;
    a.inventory.loaded = true;
    a.cleaner.scan();
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(compact_w, compact_h);
    tester.frame();
    try tester.clickText("Cleanup");
    tester.settle(1);
    var label: [48]u8 = undefined;
    try tester.clickText(try cleanLabel(&label, &a));
    tester.settle(1);
    try std.testing.expect(a.confirm_clean);
    const started = a.cleaner.started;
    try std.testing.expect(!tester.shortcut(.{ .key = 'r', .cmd = true }));
    try std.testing.expectEqual(started, a.cleaner.started);
    a.confirm_clean = false;
    tester.settle(1);
    try std.testing.expect(tester.shortcut(.{ .key = 'r', .cmd = true }));
    try std.testing.expect(a.cleaner.started != started);
}

fn shot(tester: *ui.Tester, env: [:0]const u8) !void {
    const path = std.c.getenv(env) orelse return;
    tester.settle(1);
    try tester.screenshot(std.mem.span(path));
}

fn cleanLabel(buf: []u8, a: *App) ![]const u8 {
    var b: [32]u8 = undefined;
    return std.fmt.bufPrint(buf, "Clean {s}", .{procs.bytes(&b, a.cleaner.selectedBytes())});
}

test "history finds the sample at or before a time, and charts columns across a range" {
    var h: metrics.History = .{};
    try std.testing.expectEqual(@as(?metrics.Sample, null), h.at(5, 1));
    for (0..5) |i| h.push(&.{ .t = @floatFromInt(i * 2), .gpu = @floatFromInt(i * 10) });
    try std.testing.expectEqual(@as(f32, 20), h.at(5, 1).?.gpu);
    try std.testing.expectEqual(@as(f32, 40), h.at(100, 1).?.gpu);
    try std.testing.expectEqual(@as(f32, 0), h.at(-0.5, 1).?.gpu);
    try std.testing.expectEqual(@as(?metrics.Sample, null), h.at(-3, 1));
    try std.testing.expectEqual(@as(f32, 40), h.column(8, 8, 4, 3, 1).?.gpu);
    try std.testing.expectEqual(@as(f32, 10), h.column(8, 8, 4, 0, 1).?.gpu);
    try std.testing.expectEqual(@as(f32, 30), h.column(8, 8, 4, 2, 1).?.gpu);
    try std.testing.expectEqual(@as(?metrics.Sample, null), h.column(8, 60, 4, 0, 1));
    try std.testing.expectEqual(@as(f32, 40), h.peak(3, "gpu"));
    try std.testing.expectEqual(@as(f32, 30), h.average(3, "gpu"));
    for (0..metrics.history_len) |i| h.push(&.{ .t = @floatFromInt(100 + i) });
    try std.testing.expectEqual(@as(usize, metrics.history_len), h.len);
    try std.testing.expectEqual(@as(f64, 100), h.get(0).t);
}

test "the disk map gives each found slice a dot and what is left to free space" {
    var dots: [4]usize = undefined;
    view_clean.allocate(&dots, &.{ 1, 0, 500, 0 }, 1000, 100);
    try std.testing.expectEqualSlices(usize, &.{ 1, 0, 50, 49 }, &dots);
    view_clean.allocate(&dots, &.{ 900, 900, 900, 0 }, 1000, 10);
    try std.testing.expectEqual(@as(usize, 10), dots[0] + dots[1] + dots[2] + dots[3]);
    try std.testing.expectEqual(@as(usize, 0), dots[3]);
}

const RTM_IFINFO2 = 0x12;
const IFF_UP = 0x1;
const IFF_LOOPBACK = 0x8;
const if_msghdr2_size = 160;
const ifm_type_at = 3;
const ifm_flags_at = 8;
const ifi_ibytes_at = 96;
const ifi_obytes_at = 104;

fn ifinfo(buf: []u8, flags: i32, in: u64, out: u64) void {
    @memset(buf, 0);
    std.mem.writeInt(u16, buf[0..2], @intCast(buf.len), .little);
    buf[ifm_type_at] = RTM_IFINFO2;
    std.mem.writeInt(i32, buf[ifm_flags_at..][0..4], flags, .little);
    std.mem.writeInt(u64, buf[ifi_ibytes_at..][0..8], in, .little);
    std.mem.writeInt(u64, buf[ifi_obytes_at..][0..8], out, .little);
}

test "network counters add up the interfaces that are up, leaving out loopback" {
    const n = if_msghdr2_size;
    const up_in = 1000;
    const up_out = 10;
    var buf: [3 * n]u8 = undefined;
    ifinfo(buf[0..n], IFF_UP, up_in, up_out);
    ifinfo(buf[n .. 2 * n], IFF_UP | IFF_LOOPBACK, 5000, 50);
    ifinfo(buf[2 * n ..], 0, 7000, 70);
    const got = metrics.sumInterfaces(&buf);
    try std.testing.expectEqual(@as(u64, up_in), got.in);
    try std.testing.expectEqual(@as(u64, up_out), got.out);
    const live = metrics.netBytes(gpa);
    try std.testing.expect(live.in > 0);
}

test "the Mac's name comes from system_profiler, or from its model" {
    const json = "{ \"SPHardwareDataType\" : [ { \"_name\" : \"hardware_overview\", \"machine_model\" : \"Mac16,11\", \"machine_name\" : \"Mac mini\" } ] }";
    try std.testing.expectEqualStrings("Mac mini", machine.jsonField(json, "machine_name").?);
    try std.testing.expectEqualStrings("Mac16,11", machine.jsonField(json, "machine_model").?);
    try std.testing.expectEqual(@as(?[]const u8, null), machine.jsonField(json, "serial_number"));
    try std.testing.expectEqualStrings("MacBook Pro", machine.familyOf("MacBookPro18,3"));
    try std.testing.expectEqualStrings("Mac mini", machine.familyOf("Macmini9,1"));
    try std.testing.expectEqualStrings("Mac", machine.familyOf("Mac16,11"));
    try std.testing.expect(iokit.keepsAwake("PreventUserIdleSystemSleep"));
    try std.testing.expect(!iokit.keepsAwake("UserIsActive"));
    try std.testing.expect(iokit.displayKind("NoDisplaySleepAssertion"));
}

test "the metrics sampler reads this machine" {
    var m: metrics.Metrics = .init();
    defer m.deinit();
    m.sample(0, 0);
    try std.testing.expectEqual(@as(usize, 0), m.history.len);
    m.sample(1, 2.5);
    try std.testing.expectEqual(@as(usize, 1), m.history.len);
    try std.testing.expect(m.cpu.count > 0);
    const rounding = 0.5;
    try std.testing.expect(m.cpu.busy() >= 0 and m.cpu.busy() <= 100 + rounding);
    try std.testing.expect(m.memory.total > m.memory.used());
    try std.testing.expect(m.memory.app > 0 and m.memory.wired > 0);
    try std.testing.expect(m.disk.read_total > 0);
    try std.testing.expectEqual(@as(f32, 2.5), m.history.last().?.power);
    var mc: machine.Machine = .{};
    mc.read();
    try std.testing.expect(mc.chip.len > 0 and mc.os.len > 0 and mc.memory > 0 and mc.boot > 0);
    try std.testing.expect(mc.volume.len > 0);
}

fn pump(cl: *const cleaner.Cleaner) void {
    var spins: usize = 0;
    while (cl.job != null and spins < max_spins) : (spins += 1) spin();
}

fn spin() void {
    _ = CFRunLoopRunInMode(kCFRunLoopDefaultMode, spin_seconds, true);
}

test "the app list loads after the first frame, without blocking it" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Apps/Fake.app/Contents/MacOS && cp /usr/bin/true Apps/Fake.app/Contents/MacOS/fake && printf '%s' '{s}' > Apps/Fake.app/Contents/Info.plist", .{plist});
    var ab: [128]u8 = undefined;
    const dirs = [_][]const u8{try t.sub(&ab, "Apps")};
    var a: App = .init(gpa, t.path(), "", &dirs);
    defer a.deinit();
    a.listen();
    a.inventory.load();
    try std.testing.expect(!a.inventory.loaded);
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(compact_w, compact_h);
    tester.frame();
    try tester.clickText("Apps");
    var spins: usize = 0;
    while (!a.inventory.loaded and spins < max_spins) : (spins += 1) spin();
    while (a.inventory.measuring != null and spins < max_spins) : (spins += 1) spin();
    try std.testing.expect(a.inventory.loaded and a.inventory.measuring == null);
    tester.settle(1);
    try std.testing.expect(tester.hasText(fake_name));
    try std.testing.expect(tester.hasText(fake_version));
    try std.testing.expect(a.inventory.apps.items[0].kind != .unknown);
}

const RemoveFirstWhileMeasuring = struct {
    inv: *apps.Inventory,
    done: bool = false,

    fn changed(ctx: *anyopaque) void {
        const r: *RemoveFirstWhileMeasuring = @ptrCast(@alignCast(ctx));
        if (r.done or r.inv.measuring == null) return;
        r.done = true;
        r.inv.remove(0);
    }
};

test "removing an app while sizes are still being measured keeps the list and the sizes in step" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("for n in One Two Three; do mkdir -p Apps/$n.app/Contents/MacOS && cp /usr/bin/true Apps/$n.app/Contents/MacOS/fake && dd if=/dev/urandom of=Apps/$n.app/Contents/blob bs=4096 count=6 2>/dev/null; done", .{});
    var ab: [128]u8 = undefined;
    const dirs = [_][]const u8{try t.sub(&ab, "Apps")};
    var inv: apps.Inventory = .{ .gpa = gpa, .dirs = &dirs };
    defer inv.deinit();
    var remover: RemoveFirstWhileMeasuring = .{ .inv = &inv };
    inv.on_change = .{ .ctx = &remover, .func = RemoveFirstWhileMeasuring.changed };
    inv.load();
    var spins: usize = 0;
    while ((!inv.loaded or inv.measuring != null) and spins < max_spins) : (spins += 1) spin();
    try std.testing.expect(remover.done);
    try std.testing.expect(inv.loaded and inv.measuring == null);
    try std.testing.expectEqual(@as(usize, 2), inv.apps.items.len);
    for (inv.apps.items) |a| {
        try std.testing.expect(a.measured);
        try std.testing.expectEqual(try duBytes(a.path), a.size.bytes);
    }
}

test "an app picked while the list reloads cannot be uninstalled, and the pick ends when the new list arrives" {
    const t = try Tmp.make();
    defer t.remove();
    defer clearTrashed();
    try t.sh("mkdir -p Apps/Beta.app Apps/Gamma.app", .{});
    var ab: [128]u8 = undefined;
    const dirs = [_][]const u8{try t.sub(&ab, "Apps")};
    var a: App = .init(gpa, t.path(), "", &dirs);
    defer a.deinit();
    a.listen();
    a.trash_app = recordTrash;
    a.inventory.sync = true;
    a.inventory.load();
    const gamma = try appIndex(&a, "Gamma");
    try t.sh("mkdir Apps/Alpha.app", .{});
    a.inventory.sync = false;
    a.inventory.load();
    try std.testing.expect(a.inventory.listing != null);
    a.selectApp(gamma);
    try std.testing.expect(a.selectedApp() == null);
    a.uninstallSelected();
    try std.testing.expectEqual(@as(usize, 0), trashed.items.len);
    var spins: usize = 0;
    while ((a.inventory.listing != null or a.inventory.measuring != null) and spins < max_spins) : (spins += 1) spin();
    try std.testing.expectEqual(@as(usize, 3), a.inventory.apps.items.len);
    try std.testing.expect(a.selectedApp() == null);
    a.selectApp(try appIndex(&a, "Gamma"));
    try std.testing.expectEqualStrings("Gamma", a.selectedApp().?.name);
}

test "app usage comes from process samples, survives a restart, and is unknown with no record" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir Foo.app Bar.app Gone.app", .{});
    var b1: [128]u8 = undefined;
    var b2: [128]u8 = undefined;
    var b3: [128]u8 = undefined;
    var b4: [128]u8 = undefined;
    const foo = try t.sub(&b1, "Foo.app");
    const bar = try t.sub(&b2, "Bar.app");
    const gone = try t.sub(&b3, "Gone.app");
    const never = try t.sub(&b4, "Never.app");
    var first: usage.Ledger = .{ .gpa = gpa, .home = t.path() };
    defer first.deinit();
    first.observe(&.{
        .{ .pid = 10, .uid = 0, .bundle = foo },
        .{ .pid = 11, .uid = 0, .bundle = "" },
        .{ .pid = 12, .uid = 0, .bundle = bar },
        .{ .pid = 13, .uid = 0, .bundle = gone },
    }, 1_000);
    first.observe(&.{.{ .pid = 10, .uid = 0, .bundle = foo }}, 2_000);
    try std.testing.expectEqual(@as(i64, 2_000), first.lastSeen(foo));
    try std.testing.expectEqual(@as(i64, 1_000), first.lastSeen(bar));
    try std.testing.expectEqual(@as(i64, 1_000), first.lastSeen(gone));
    try std.testing.expectEqual(@as(i64, 0), first.lastSeen(never));
    try std.testing.expectEqual(@as(i64, 0), first.lastSeen(""));
    try first.save();
    try t.sh("rmdir Gone.app", .{});

    var second: usage.Ledger = .{ .gpa = gpa, .home = t.path() };
    defer second.deinit();
    second.load();
    try std.testing.expectEqual(@as(i64, 2_000), second.lastSeen(foo));
    try std.testing.expectEqual(@as(i64, 1_000), second.lastSeen(bar));
    try std.testing.expectEqual(@as(i64, 0), second.lastSeen(gone));
    try std.testing.expectEqual(@as(i64, 0), second.lastSeen(never));
    second.observe(&.{.{ .pid = 12, .uid = 0, .bundle = bar }}, 500);
    try std.testing.expectEqual(@as(i64, 1_000), second.lastSeen(bar));
}

test "the usage ledger keeps how often each app was picked across a save and reload" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Foo.app Bar.app Old.app 'Library/Application Support/nanokeep'", .{});
    var b1: [128]u8 = undefined;
    var b2: [128]u8 = undefined;
    var b3: [128]u8 = undefined;
    const foo = try t.sub(&b1, "Foo.app");
    const bar = try t.sub(&b2, "Bar.app");
    const old = try t.sub(&b3, "Old.app");
    var first: usage.Ledger = .{ .gpa = gpa, .home = t.path() };
    defer first.deinit();
    first.observe(&.{.{ .pid = 10, .uid = 0, .bundle = foo }}, 1_000);
    first.pick(foo);
    first.pick(foo);
    first.pick(bar);
    try first.save();

    var second: usage.Ledger = .{ .gpa = gpa, .home = t.path() };
    defer second.deinit();
    second.load();
    const year_later = 1_000 + 365 * std.time.s_per_day;
    try std.testing.expect(second.boost(foo, year_later) > second.boost(bar, year_later));
    try std.testing.expect(second.boost(bar, year_later) > 0);
    try std.testing.expectEqual(@as(i32, 0), second.boost(old, year_later));
    try std.testing.expectEqual(@as(i64, 1_000), second.lastSeen(foo));
    try std.testing.expectEqual(@as(i64, 0), second.lastSeen(bar));

    try t.sh("printf '700\\t%s\\n' '{s}' > 'Library/Application Support/nanokeep/usage.tsv'", .{old});
    var third: usage.Ledger = .{ .gpa = gpa, .home = t.path() };
    defer third.deinit();
    third.load();
    try std.testing.expectEqual(@as(i64, 700), third.lastSeen(old));
    try std.testing.expectEqual(@as(i32, 0), third.boost(old, year_later));
}

test "the Apps page shows when each app last ran, from the saved usage, and unknown otherwise" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Apps/Fake.app/Contents/MacOS Apps/Second.app/Contents/MacOS && cp /usr/bin/true Apps/Fake.app/Contents/MacOS/fake && cp /usr/bin/true Apps/Second.app/Contents/MacOS/fake && printf '%s' '{s}' > Apps/Fake.app/Contents/Info.plist && printf '%s' '{s}' > Apps/Second.app/Contents/Info.plist", .{ plist, second_plist });
    var ab: [128]u8 = undefined;
    const dirs = [_][]const u8{try t.sub(&ab, "Apps")};
    var fb: [160]u8 = undefined;
    const fake = try std.fmt.bufPrint(&fb, "{s}/Apps/Fake.app", .{t.path()});
    {
        var ledger: usage.Ledger = .{ .gpa = gpa, .home = t.path() };
        defer ledger.deinit();
        ledger.observe(&.{.{ .pid = 1, .uid = 0, .bundle = fake }}, time(null) - 3 * std.time.s_per_day);
        try ledger.save();
    }
    var a: App = .init(gpa, t.path(), "", &dirs);
    defer a.deinit();
    a.listen();
    a.usage.load();
    a.inventory.sync = true;
    a.inventory.load();
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(compact_w, compact_h);
    tester.frame();
    try tester.clickText("Apps");
    tester.settle(1);
    try std.testing.expect(tester.hasText(fake_name));
    try std.testing.expect(tester.hasText(second_name));
    try std.testing.expect(tester.hasText("3 days ago"));
    for (a.inventory.apps.items) |info| {
        if (std.mem.eql(u8, info.name, second_name)) try std.testing.expectEqual(@as(i64, 0), info.last_opened);
    }
}

test "a scan fills in one category at a time, and Cancel stops it" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Library/Caches/com.vendor.app Library/Logs .claude/projects/p && dd if=/dev/urandom of=Library/Caches/com.vendor.app/blob bs=4096 count=10 2>/dev/null && printf x > Library/Logs/a.log && printf '{{}}' > .claude/projects/p/old.jsonl && printf '{{}}' > .claude/projects/p/new.jsonl && touch -t 202001010000 .claude/projects/p/old.jsonl", .{});
    var cl: cleaner.Cleaner = .init(gpa, t.path(), "");
    defer cl.deinit();
    var changes: usize = 0;
    const Count = struct {
        fn f(ctx: *anyopaque) void {
            const n: *usize = @ptrCast(@alignCast(ctx));
            n.* += 1;
        }
    };
    cl.on_change = .{ .ctx = &changes, .func = Count.f };
    cl.scan();
    try std.testing.expectEqual(cleaner.Phase.scanning, cl.phase);
    try std.testing.expect(cl.step() != null);
    pump(&cl);
    try std.testing.expect(cl.scanned);
    try std.testing.expect(changes >= cleaner.specs.len);
    for (&cl.cats) |*cat| try std.testing.expect(cat.measured);
    const agents = &cl.cats[@backingInt(cleaner.Kind.agents)];
    try std.testing.expectEqual(@as(usize, 1), agents.items().len);
    try std.testing.expect(std.mem.endsWith(u8, agents.items()[0].path, "old.jsonl"));
    try std.testing.expect(cl.cats[@backingInt(cleaner.Kind.caches)].bytes() >= 10 * 4096);
    try std.testing.expectEqual(cl.total(), cl.found());
    cl.scan();
    try std.testing.expect(!cl.scanned);
    cl.cancel();
    pump(&cl);
    try std.testing.expect(cl.cancelled);
    try std.testing.expect(!cl.scanned);
    try std.testing.expectEqual(cleaner.Phase.idle, cl.phase);
}

const ScanAgainMidScan = struct {
    cl: *cleaner.Cleaner,
    tmp: *const Tmp,
    asked: bool = false,

    fn changed(ctx: *anyopaque) void {
        const r: *ScanAgainMidScan = @ptrCast(@alignCast(ctx));
        if (r.asked or r.cl.job == null or r.cl.applied == 0) return;
        r.asked = true;
        r.tmp.sh("mkdir -p Library/Caches/com.vendor.late && printf x > Library/Caches/com.vendor.late/f", .{}) catch return;
        r.cl.scan();
    }
};

test "a scan asked for while one runs starts again when it ends, so what changed shows" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Library/Caches/com.vendor.app && printf x > Library/Caches/com.vendor.app/f", .{});
    var cl: cleaner.Cleaner = .init(gpa, t.path(), "");
    defer cl.deinit();
    var again: ScanAgainMidScan = .{ .cl = &cl, .tmp = &t };
    cl.on_change = .{ .ctx = &again, .func = ScanAgainMidScan.changed };
    cl.scan();
    pump(&cl);
    try std.testing.expect(again.asked);
    try std.testing.expect(cl.scanned and !cl.cancelled);
    const caches = cl.cats[@backingInt(cleaner.Kind.caches)].items();
    try std.testing.expectEqual(@as(usize, 2), caches.len);
    var late = false;
    for (caches) |it| late = late or std.mem.endsWith(u8, it.path, "com.vendor.late");
    try std.testing.expect(late);
}

test "Cancel also drops a scan that was asked for while one ran" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Library/Caches/com.vendor.app && printf x > Library/Caches/com.vendor.app/f", .{});
    var cl: cleaner.Cleaner = .init(gpa, t.path(), "");
    defer cl.deinit();
    cl.scan();
    cl.scan();
    cl.cancel();
    pump(&cl);
    try std.testing.expect(cl.cancelled and !cl.scanned);
    try std.testing.expectEqual(cleaner.Phase.idle, cl.phase);
}

fn fakeClock() f64 {
    return 0;
}

fn procNamed(s: *const procs.Sampler, name: []const u8) ?*const procs.Proc {
    for (s.procs.items) |*p| if (std.mem.eql(u8, p.name, name)) return p;
    return null;
}

test "a sample looks up names only for processes that are new since the last one" {
    const fewest_procs = 20;
    var s: procs.Sampler = .init(gpa, "/");
    defer s.deinit();
    s.sample(0);
    const everyone = s.procs.items.len;
    try std.testing.expect(everyone > fewest_procs);
    try std.testing.expect(s.lookups >= everyone);
    var sleeper_pid: c_int = 0;
    const argv = [_:null]?[*:0]const u8{ "/bin/sleep", "41.5" };
    const envp = [_:null]?[*:0]const u8{};
    try std.testing.expectEqual(@as(c_int, 0), posix_spawn(&sleeper_pid, "/bin/sleep", null, null, &argv, &envp));
    var reaped = false;
    defer if (!reaped) {
        _ = kill(sleeper_pid, @backingInt(std.c.SIG.KILL));
        var status: c_int = 0;
        _ = waitpid(sleeper_pid, &status, 0);
    };
    const before = s.lookups;
    s.sample(2);
    try std.testing.expect(s.lookups - before < everyone / 4);
    try std.testing.expect(s.lookups - before >= 1);
    const me = s.find(@intCast(std.c.getpid())) orelse return error.NoSelf;
    try std.testing.expectEqualStrings("test", me.name);
    const sleeper = s.find(sleeper_pid) orelse return error.NoSleeper;
    try std.testing.expectEqualStrings("sleep", sleeper.name);
    try std.testing.expect(sleeper.known);
    try std.testing.expectEqual(@as(c_int, 0), kill(sleeper_pid, @backingInt(std.c.SIG.KILL)));
    var status: c_int = 0;
    try std.testing.expectEqual(sleeper_pid, waitpid(sleeper_pid, &status, 0));
    reaped = true;
    s.sample(4);
    try std.testing.expect(s.find(sleeper_pid) == null);
    try std.testing.expectEqual(s.procs.items.len, s.cache.count());
}

test "a process that replaces itself with another program shows the new name" {
    const t = try Tmp.make();
    defer t.remove();
    const sleeper_cmd = "sleep 44.5";
    try t.sh("/bin/sh -c 'exec 1>/dev/null; /bin/sleep 0.8; exec /bin/" ++ sleeper_cmd ++ "' & echo $! > pid", .{});
    defer _ = system("/usr/bin/pkill -f '" ++ sleeper_cmd ++ "'");
    var pb: [128]u8 = undefined;
    const pid: i32 = @intCast(try shellNumber("cat '{s}'", .{try t.sub(&pb, "pid")}));
    var s: procs.Sampler = .init(gpa, "/");
    defer s.deinit();
    s.sample(0);
    const shell = (s.find(pid) orelse return error.NoShell).name;
    try std.testing.expect(!std.mem.eql(u8, shell, "sleep"));
    _ = system("/bin/sleep 1.2");
    s.sample(2);
    try std.testing.expectEqualStrings("sleep", (s.find(pid) orelse return error.NoSleeper).name);
}

test "with no frames, as when the window is hidden, history still records every 10 seconds" {
    const every = 10.0;
    const shown_every = @import("app.zig").interval;
    const start = 100.0;
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    a.heartbeat(start);
    try std.testing.expectEqual(@as(usize, 1), a.sampler.samples);
    a.heartbeat(start + every / 2);
    try std.testing.expectEqual(@as(usize, 1), a.sampler.samples);
    const second = start + every;
    a.heartbeat(second);
    try std.testing.expectEqual(@as(usize, 2), a.sampler.samples);
    const third = second + every;
    a.heartbeat(third);
    try std.testing.expectEqual(@as(usize, 3), a.sampler.samples);
    try std.testing.expectEqual(@as(usize, 2), a.metrics.history.len);
    _ = a.tick(third + shown_every / 2);
    try std.testing.expectEqual(@as(usize, 3), a.sampler.samples);
    _ = a.tick(third + shown_every);
    try std.testing.expectEqual(@as(usize, 4), a.sampler.samples);
    a.heartbeat(third + shown_every + every / 2);
    try std.testing.expectEqual(@as(usize, 4), a.sampler.samples);
}

test "every page draws from this Mac's samples" {
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    a.clock = fakeClock;
    a.cleaner.sync = true;
    a.machine.read();
    a.inventory.loaded = true;
    const samples = 6;
    for (0..samples) |i| {
        const tm: f64 = @floatFromInt(i * 2);
        a.sampler.sample(tm);
        a.metrics.sample(tm, a.sampler.system.power);
    }
    a.last = sampled_far_ahead;
    try a.everyone.build(a.sampler.procs.items, .{ .show = .all, .uid = a.sampler.uid }, &a.expanded_groups);
    try std.testing.expectEqual(@as(usize, samples - 1), a.metrics.history.len);
    var idx: [10]u32 = undefined;
    const n = view_card.top(&a, .memory, &idx);
    try std.testing.expect(n > 0);
    for (idx[1..n], 0..) |gi, k| try std.testing.expect(a.everyone.groups.items[gi].memory <= a.everyone.groups.items[idx[k]].memory);
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{ .dark = std.c.getenv("NANOKEEP_SHOT_DARK") != null });
    defer tester.deinit();
    if (std.c.getenv("NANOKEEP_SHOT_MIN") != null) tester.resize(@import("app.zig").min_window_w, @import("app.zig").min_window_h) else tester.resize(wide_w, wide_h);
    const Want = struct { page: @import("app.zig").Page, text: []const u8 };
    const pages = [_]Want{
        .{ .page = .overview, .text = "Memory by Type" },
        .{ .page = .processes, .text = "Force Quit" },
        .{ .page = .apps, .text = "Apps" },
        .{ .page = .cpu, .text = "Processor Load" },
        .{ .page = .memory, .text = "Swap" },
        .{ .page = .gpu, .text = "Engines" },
        .{ .page = .disk, .text = "Disk Activity" },
        .{ .page = .network, .text = "Network Activity" },
        .{ .page = .energy, .text = "Keeping Awake" },
        .{ .page = .about, .text = "Hardware" },
        .{ .page = .cleanup, .text = "Scan to see what can be cleaned." },
    };
    for (pages) |p| {
        a.page = p.page;
        tester.settle(1);
        if (!tester.hasText(p.text)) {
            std.debug.print("missing {s} on {s}\n", .{ p.text, @tagName(p.page) });
            return error.Missing;
        }
        if (std.c.getenv("NANOKEEP_SHOT_DIR")) |dir| {
            var pb: [512]u8 = undefined;
            try tester.screenshot(try std.fmt.bufPrint(&pb, "{s}/{s}.png", .{ std.mem.span(dir), @tagName(p.page) }));
        }
    }
    a.page = .about;
    tester.settle(1);
    try tester.clickText("Show");
    tester.settle(1);
    try std.testing.expect(a.show_serial);

    var dark_tester: ui.Tester = undefined;
    try dark_tester.init(gpa, .init(&a, view), .{ .dark = true });
    defer dark_tester.deinit();
    dark_tester.resize(wide_w, wide_h);
    for (pages) |p| {
        a.page = p.page;
        dark_tester.settle(1);
        try std.testing.expect(dark_tester.hasText(p.text));
    }
}

test "the cleanup page shows a scan as it runs and what it found" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Library/Caches/com.vendor.big Library/Logs Library/Developer/Xcode/DerivedData/App && dd if=/dev/urandom of=Library/Caches/com.vendor.big/blob bs=4096 count=400 2>/dev/null && dd if=/dev/urandom of=Library/Developer/Xcode/DerivedData/App/o bs=4096 count=200 2>/dev/null && printf x > Library/Logs/app.log", .{});
    var a: App = .init(gpa, t.path(), "", &.{});
    defer a.deinit();
    a.clock = fakeClock;
    a.inventory.loaded = true;
    a.machine.read();
    a.sampler.sample(0);
    a.last = sampled_far_ahead;
    a.page = .cleanup;
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(wide_w, wide_h);
    tester.settle(1);
    try std.testing.expect(tester.hasText("Scan to see what can be cleaned."));
    try shotTo(&tester, "cleanup-idle");
    a.cleaner.scan();
    tester.advance(0.5);
    try std.testing.expect(tester.hasText("Cancel"));
    try std.testing.expect(tester.hasText("Measuring caches…"));
    try shotTo(&tester, "cleanup-scanning");
    pump(&a.cleaner);
    tester.settle(2);
    try std.testing.expect(a.cleaner.scanned);
    try std.testing.expect(tester.containsText("Clean "));
    try shotTo(&tester, "cleanup-found");
}

test "a cleanup row opens when its text is clicked" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Library/Caches/com.vendor.big && dd if=/dev/urandom of=Library/Caches/com.vendor.big/blob bs=4096 count=40 2>/dev/null", .{});
    var a: App = .init(gpa, t.path(), "", &.{});
    defer a.deinit();
    a.clock = fakeClock;
    a.inventory.loaded = true;
    a.cleaner.sync = true;
    a.sampler.sample(0);
    a.last = sampled_far_ahead;
    a.cleaner.scan();
    a.page = .cleanup;
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(wide_w, wide_h);
    tester.settle(1);
    try std.testing.expect(!tester.hasText("com.vendor.big"));
    try std.testing.expect(tester.containsText("1 item"));
    try std.testing.expect(!tester.containsText("1 items"));
    try tester.clickText("Apps make them again as they need them");
    tester.settle(1);
    try std.testing.expect(a.expanded[@backingInt(cleaner.Kind.caches)]);
    try std.testing.expect(tester.hasText("com.vendor.big"));
    try shotTo(&tester, "cleanup-open");
}

test "a process search with no match says so, and Escape drops the selection" {
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    a.clock = fakeClock;
    a.inventory.loaded = true;
    a.sampler.sample(0);
    a.last = sampled_far_ahead;
    a.page = .processes;
    a.query.set("zzqqxx-no-such-process");
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(wide_w, wide_h);
    tester.settle(1);
    try std.testing.expect(tester.hasText("No Processes Found"));
    try shotTo(&tester, "processes-empty");
    a.query.clear();
    tester.settle(1);
    try std.testing.expect(a.table.groups.items.len > 0);
    a.selected = .{ .group = a.table.groups.items[0].key };
    tester.settle(1);
    _ = tester.shortcut(.{ .key = ui.Shortcut.escape });
    tester.settle(1);
    try std.testing.expect(a.selected == null);
}

test "a small window drops the Threads and CPU Time columns to keep names readable" {
    const app = @import("app.zig");
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    a.clock = fakeClock;
    a.inventory.loaded = true;
    a.sampler.sample(0);
    a.last = sampled_far_ahead;
    a.page = .processes;
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(app.window_w, app.window_h);
    tester.settle(1);
    try std.testing.expect(tester.hasText("Threads"));
    try std.testing.expect(tester.hasText("CPU Time"));
    tester.resize(app.min_window_w, app.min_window_h);
    tester.settle(1);
    try std.testing.expect(!tester.hasText("Threads"));
    try std.testing.expect(!tester.hasText("CPU Time"));
    try std.testing.expect(tester.hasText("Memory"));
    try shotTo(&tester, "processes-min");
    a.page = .overview;
    tester.settle(1);
    try shotTo(&tester, "overview-min");
}

test "a row in a top list opens that app in Processes" {
    const items = [_]procs.Proc{
        .{ .pid = 1, .uid = me_uid, .name = "Busy", .cpu = 80 },
        .{ .pid = 2, .uid = me_uid, .name = "Idle", .cpu = 1 },
    };
    var a: App = .init(gpa, "/", "", &.{});
    defer a.deinit();
    a.clock = fakeClock;
    a.inventory.loaded = true;
    a.last = sampled_far_ahead;
    try a.everyone.build(&items, .{ .show = .all, .uid = me_uid }, &a.expanded_groups);
    a.page = .cpu;
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(wide_w, wide_h);
    tester.settle(1);
    try tester.clickText("Busy");
    tester.settle(1);
    try std.testing.expectEqual(@import("app.zig").Page.processes, a.page);
    try std.testing.expectEqual(a.everyone.groups.items[0].key, a.selected.?.group);
}

fn shotTo(tester: *ui.Tester, name: []const u8) !void {
    const dir = std.c.getenv("NANOKEEP_SHOT_DIR") orelse return;
    var pb: [512]u8 = undefined;
    try tester.screenshot(try std.fmt.bufPrint(&pb, "{s}/{s}.png", .{ std.mem.span(dir), name }));
}

const odd_plist =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    \\<plist version="1.0">
    \\<dict>
    \\  <key>CFBundleDocumentTypes</key>
    \\  <array><dict><key>CFBundleName</key><string>Nested Wrong</string></dict></array>
    \\  <key>CFBundleName</key>
    \\  <string>Café &amp; Tööls ✓</string>
    \\  <key>CFBundleVersion</key>
    \\  <integer>7</integer>
    \\  <key>CFBundleIdentifier</key>
    \\  <string/>
    \\  <key>CFBundleShortVersionString</key>
    \\  <string>&lt;13&gt; &#65;&#x42;</string>
    \\</dict>
    \\</plist>
;

const second_plist =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<plist version="1.0"><dict>
    \\<key>CFBundleName</key><string>
++ second_name ++
    \\</string>
    \\<key>CFBundleExecutable</key><string>fake</string>
    \\<key>CFBundleIdentifier</key><string>dev.nanokeep.second</string>
    \\</dict></plist>
;

test "hovering rebuilds no table, and each change to what a table shows rebuilds it" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Apps/Fake.app/Contents/MacOS && cp /usr/bin/true Apps/Fake.app/Contents/MacOS/fake && printf '%s' '{s}' > Apps/Fake.app/Contents/Info.plist", .{plist});
    var ab: [128]u8 = undefined;
    const dirs = [_][]const u8{try t.sub(&ab, "Apps")};
    var a: App = .init(gpa, t.path(), "", &dirs);
    defer a.deinit();
    a.listen();
    a.clock = fakeClock;
    a.inventory.sync = true;
    a.machine.read();
    a.inventory.load();
    a.sampler.sample(0);
    a.last = sampled_far_ahead;
    a.page = .processes;
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(wide_w, wide_h);
    tester.settle(1);

    const still = a.rebuilds;
    const hover_steps = 40;
    const table_top = 150;
    const step = 12;
    for (0..hover_steps) |i| tester.moveTo(wide_w / 2, table_top + @as(f32, @floatFromInt(i)) * step);
    try std.testing.expectEqual(still, a.rebuilds);

    a.query.set("zz-no-such-process");
    tester.frame();
    try std.testing.expectEqual(@as(usize, 0), a.table.rows.items.len);
    a.query.clear();
    tester.frame();
    try std.testing.expect(a.table.rows.items.len > 0);

    const mine = a.table.rows.items.len;
    a.show = @backingInt(groups.Show.all);
    tester.frame();
    const everyone = a.table.rows.items.len;
    try std.testing.expect(everyone > mine);
    a.sortBy(.name);
    tester.frame();
    const first = a.table.groups.items[a.table.rows.items[0].group].name;
    for (a.table.rows.items[1..]) |r| try std.testing.expect(std.ascii.orderIgnoreCase(first, a.table.groups.items[r.group].name) != .gt);
    a.sortBy(.name);
    tester.frame();
    const last = a.table.groups.items[a.table.rows.items[0].group].name;
    for (a.table.rows.items[1..]) |r| try std.testing.expect(std.ascii.orderIgnoreCase(last, a.table.groups.items[r.group].name) != .lt);
    for (a.table.groups.items) |g| if (g.count > 1) {
        a.toggleGroup(g.key);
        break;
    };
    tester.frame();
    try std.testing.expect(a.table.rows.items.len > everyone);

    const before = a.rebuilds;
    a.last = @import("app.zig").never_sampled;
    tester.frame();
    try std.testing.expect(a.sampler.samples == 2 and a.rebuilds > before);

    a.page = .apps;
    tester.settle(1);
    try std.testing.expect(tester.hasText(fake_name));
    a.app_query.set("Second");
    tester.settle(1);
    try std.testing.expectEqual(@as(usize, 0), a.app_rows.items.len);
    try t.sh("rm -rf Apps/Fake.app && mkdir -p Apps/Second.app/Contents/MacOS && cp /usr/bin/true Apps/Second.app/Contents/MacOS/fake && printf '%s' '{s}' > Apps/Second.app/Contents/Info.plist", .{second_plist});
    a.inventory.load();
    tester.settle(1);
    try std.testing.expect(tester.hasText(second_name));
    try std.testing.expect(!tester.hasText(fake_name));
}

test "the bench reads this process's physical footprint and its peak since a reset" {
    const before = measure.footprint();
    try std.testing.expect(before.now > 1 << 20);
    try std.testing.expect(before.peak >= before.now);
    measure.resetPeak();
    const block = try std.heap.page_allocator.alloc(u8, 32 << 20);
    @memset(block, 0xa5);
    std.heap.page_allocator.free(block);
    const after = measure.footprint();
    try std.testing.expect(after.interval_peak >= before.now + (30 << 20));
    try std.testing.expect(after.now < after.interval_peak);
}

test "the bench reports nearest-rank p50 and p95 of its timings" {
    var hundred: [100]f64 = undefined;
    for (&hundred, 0..) |*v, i| v.* = @floatFromInt(100 - i);
    const s = measure.Stats.of(&hundred);
    try std.testing.expectEqual(@as(f64, 50), s.p50);
    try std.testing.expectEqual(@as(f64, 95), s.p95);
    var few = [_]f64{ 9, 1, 5 };
    try std.testing.expectEqual(@as(f64, 5), measure.Stats.of(&few).p50);
    try std.testing.expectEqual(@as(f64, 9), measure.Stats.of(&few).p95);
    var one = [_]f64{7};
    try std.testing.expectEqual(@as(f64, 7), measure.Stats.of(&one).p95);
}

test "a bench value over its budget fails, at its budget passes, and without a budget fails" {
    const table = [_]measure.Budget{
        .{ .name = "idle_mb", .budget = 140, .target = 40 },
        .{ .name = "scan_ms", .budget = 900, .target = 36 },
    };
    try std.testing.expect(!measure.judge(.{ .name = "idle_mb", .value = 140.5 }, &table).ok());
    try std.testing.expect(measure.judge(.{ .name = "idle_mb", .value = 140 }, &table).ok());
    try std.testing.expect(measure.judge(.{ .name = "scan_ms", .value = 12 }, &table).ok());
    const unknown = measure.judge(.{ .name = "hover_p95_ms", .value = 0 }, &table);
    try std.testing.expect(!unknown.ok());
    try std.testing.expectEqual(@as(?measure.Budget, null), unknown.budget);
}

test "the bench reads the leak count from the leaks tool's summary" {
    const found =
        \\Process 18802 is not debuggable. Due to security restrictions, leaks can only show or save contents of readonly memory of restricted processes.
        \\Process:         DockHelper [18802]
        \\Process 18802: 48473 nodes malloced for 15932 KB
        \\Process 18802: 3 leaks for 208 total leaked bytes.
        \\
    ;
    try std.testing.expectEqual(@as(?u64, 3), measure.parseLeaks(found));
    try std.testing.expectEqual(@as(?u64, 0), measure.parseLeaks("Process 7: 0 leaks for 0 total leaked bytes.\n"));
    try std.testing.expectEqual(@as(?u64, 1), measure.parseLeaks("Process 7: 1 leak for 16 total leaked bytes.\n"));
    try std.testing.expectEqual(@as(?u64, null), measure.parseLeaks("leaks[9]: [fatal] unable to read input graph: task_for_pid failed\n"));
}

test "a search that matches nothing says so on the Apps and Processes pages" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Apps/Fake.app/Contents/MacOS && cp /usr/bin/true Apps/Fake.app/Contents/MacOS/fake && printf '%s' '{s}' > Apps/Fake.app/Contents/Info.plist", .{plist});
    var ab: [128]u8 = undefined;
    const dirs = [_][]const u8{try t.sub(&ab, "Apps")};
    var a: App = .init(gpa, t.path(), "", &dirs);
    defer a.deinit();
    a.clock = fakeClock;
    a.inventory.sync = true;
    a.inventory.load();
    a.sampler.sample(0);
    a.last = sampled_far_ahead;
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(wide_w, wide_h);
    a.page = .apps;
    tester.settle(1);
    try std.testing.expect(tester.hasText(fake_name));
    try std.testing.expect(!tester.hasText("No Apps Found"));
    a.app_query.set("qqzzxx");
    tester.settle(1);
    try std.testing.expect(tester.hasText("No Apps Found"));
    try std.testing.expect(tester.hasText("Nothing matches “qqzzxx”."));
    a.page = .processes;
    tester.settle(1);
    try std.testing.expect(!tester.hasText("No Processes Found"));
    a.query.set("qqzzxx");
    tester.settle(1);
    try std.testing.expect(tester.hasText("No Processes Found"));
    try std.testing.expect(tester.hasText("Nothing matches “qqzzxx”."));
}

test "a memory tile shows its app's name only when the name fits the tile" {
    const long_name = "AnExtremelyLongHelperProcessName";
    const items = [_]procs.Proc{
        .{ .pid = 1, .uid = me_uid, .name = "Big", .memory = 850 << 20 },
        .{ .pid = 2, .uid = me_uid, .name = long_name, .memory = 150 << 20 },
    };
    var a: App = .init(gpa, "/", "", &.{});
    defer a.deinit();
    a.clock = fakeClock;
    a.inventory.loaded = true;
    a.last = sampled_far_ahead;
    try a.everyone.build(&items, .{ .show = .all, .uid = me_uid }, &a.expanded_groups);
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(wide_w, wide_h);
    tester.settle(1);
    try std.testing.expect(tester.hasText("Memory by App"));
    try std.testing.expect(tester.hasText("Big"));
    try std.testing.expect(!tester.hasText(long_name));
}

const other_pid = 9001;
const editor_pid = 9002;

fn addProc(a: *App, pid: i32, name: []const u8, bundle: []const u8) !void {
    try a.sampler.procs.append(gpa, .{ .pid = pid, .uid = a.sampler.uid, .name = name, .bundle = bundle, .memory = 100, .known = true });
}

fn newSample(a: *App) void {
    a.sampler.procs.clearRetainingCapacity();
    a.sampler.samples += 1;
}

fn pickChrome(a: *App, tester: *ui.Tester) !void {
    a.live = false;
    a.send = record;
    a.alive = fakeAlive;
    a.terminate_app = notAnApp;
    a.inventory.loaded = true;
    try addProc(a, other_pid, "other", "");
    try addProc(a, editor_pid, "editor", "");
    try addProc(a, chrome_main, "Google Chrome", chrome);
    a.page = .processes;
    try tester.init(gpa, .init(a, view), .{});
    tester.resize(wide_w, wide_h);
    tester.settle(1);
    try tester.clickText("Google Chrome");
    tester.settle(1);
    try std.testing.expect(a.selected != null);
    try std.testing.expect(a.selected.?.pid == null);
}

test "Quit signals the picked app when a new sample lands while another page shows" {
    defer sent.clearAndFree(gpa);
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    var tester: ui.Tester = undefined;
    try pickChrome(&a, &tester);
    defer tester.deinit();
    try tester.clickText("Quit");
    tester.settle(1);
    try std.testing.expect(a.confirm_quit);
    _ = tester.shortcut(.{ .key = '4', .cmd = true });
    try std.testing.expect(a.page == .memory);
    try std.testing.expect(a.confirm_quit);
    newSample(&a);
    try addProc(&a, other_pid, "other", "");
    try addProc(&a, chrome_main, "Google Chrome", chrome);
    try addProc(&a, editor_pid, "editor", "");
    tester.settle(1);
    try tester.clickText("Quit");
    tester.settle(1);
    try std.testing.expect(!a.confirm_quit);
    try std.testing.expectEqual(@as(usize, 1), sent.items.len);
    try std.testing.expectEqual(@as(c_int, chrome_main), sent.items[0][0]);
}

test "a picked app keeps its processes when the sample shrinks while another page shows" {
    defer sent.clearAndFree(gpa);
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    var tester: ui.Tester = undefined;
    try pickChrome(&a, &tester);
    defer tester.deinit();
    _ = tester.shortcut(.{ .key = '4', .cmd = true });
    try std.testing.expect(a.page == .memory);
    newSample(&a);
    try addProc(&a, chrome_main, "Google Chrome", chrome);
    tester.settle(1);
    var pids: std.ArrayList(i32) = .empty;
    defer pids.deinit(gpa);
    a.quitTargets(&pids);
    try std.testing.expectEqualSlices(i32, &.{chrome_main}, pids.items);
}

test "the Processes page draws the current sample when Command-2 opens it" {
    var a: App = .init(gpa, "/nonexistent-home", "", &.{});
    defer a.deinit();
    a.live = false;
    a.inventory.loaded = true;
    try addProc(&a, other_pid, "other", "");
    try addProc(&a, chrome_helper, "Google Chrome Helper", chrome);
    try addProc(&a, chrome_main, "Google Chrome", chrome);
    a.page = .processes;
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(wide_w, wide_h);
    tester.settle(1);
    for (a.table.groups.items) |g| if (g.count > 1) a.toggleGroup(g.key);
    tester.settle(1);
    try std.testing.expect(tester.hasText("Google Chrome Helper"));
    _ = tester.shortcut(.{ .key = '4', .cmd = true });
    try std.testing.expect(a.page == .memory);
    newSample(&a);
    try addProc(&a, editor_pid, "editor", "");
    _ = tester.shortcut(.{ .key = '2', .cmd = true });
    try std.testing.expect(a.page == .processes);
    try std.testing.expect(tester.hasText("editor"));
    try std.testing.expect(!tester.hasText("Google Chrome Helper"));
}

test "a Full Disk Access grant closes the clean dialog before it scans" {
    const t = try Tmp.make();
    defer t.remove();
    try t.sh("mkdir -p Library/Caches/com.vendor.big 'Library/Application Support/com.apple.TCC' && dd if=/dev/urandom of=Library/Caches/com.vendor.big/blob bs=4096 count=8 2>/dev/null && printf x > 'Library/Application Support/com.apple.TCC/TCC.db'", .{});
    var a: App = .init(gpa, t.path(), "", &.{});
    defer a.deinit();
    a.cleaner.sync = true;
    a.inventory.loaded = true;
    a.cleaner.scan();
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&a, view), .{});
    defer tester.deinit();
    tester.resize(compact_w, compact_h);
    tester.frame();
    try tester.clickText("Cleanup");
    tester.settle(1);
    var label: [48]u8 = undefined;
    try tester.clickText(try cleanLabel(&label, &a));
    tester.settle(1);
    try std.testing.expect(a.confirm_clean);
    const started = a.cleaner.started;
    a.requestAccess();
    try std.testing.expect(!a.confirm_clean);
    try std.testing.expect(a.cleaner.started != started);
}

const view_words_not_icons = [_][]const u8{
    "c",   "check", "chevron",  "clean", "gpu",    "item", "items",     "nanoui",
    "now", "power", "pressure", "quit",  "serial", "std",  "uninstall",
};

fn icon_shaped(text: []const u8) bool {
    if (text.len == 0 or !std.ascii.isLower(text[0])) return false;
    if (std.mem.endsWith(u8, text, ".zig")) return false;
    for (text) |ch| {
        if (!std.ascii.isLower(ch) and !std.ascii.isDigit(ch) and ch != '.') return false;
    }
    for (view_words_not_icons) |word| {
        if (std.mem.eql(u8, word, text)) return false;
    }
    return true;
}

fn blank_view(_: *u8, _: *ui.Context) void {}

test "every icon the views name is one nanoui draws" {
    const io = std.testing.io;
    var unused: u8 = 0;
    var tester: ui.Tester = undefined;
    try tester.init(gpa, .init(&unused, blank_view), .{});
    defer tester.deinit();
    var src = try std.Io.Dir.cwd().openDir(io, "src", .{ .iterate = true });
    defer src.close(io);

    var missing: std.ArrayList(u8) = .empty;
    defer missing.deinit(gpa);
    var named: u32 = 0;
    var files = src.iterate();
    while (try files.next(io)) |entry| {
        if (!std.mem.startsWith(u8, entry.name, "view")) continue;
        if (!std.mem.endsWith(u8, entry.name, ".zig")) continue;
        const limit: std.Io.Limit = .limited(1 << 20);
        const source = try src.readFileAllocOptions(io, entry.name, gpa, limit, .of(u8), 0);
        defer gpa.free(source);
        var tokens: std.zig.Tokenizer = .init(source);
        for (0..source.len + 1) |_| {
            const token = tokens.next();
            if (token.tag == .eof) break;
            if (token.tag != .string_literal) continue;
            const text = source[token.loc.start + 1 .. token.loc.end - 1];
            if (!icon_shaped(text)) continue;
            named += 1;
            if (tester.text.atlas.symbol(text, 12, 0) != null) continue;
            try missing.print(gpa, "{s}: \"{s}\"\n", .{ entry.name, text });
        }
    }
    try std.testing.expect(named > 40);
    if (missing.items.len > 0) {
        std.debug.print("\nicons nanoui cannot draw:\n{s}", .{missing.items});
        return error.MissingIcons;
    }
}
