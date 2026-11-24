const std = @import("std");
const procs = @import("procs.zig");
const fuzzy = @import("fuzzy.zig");
const usage = @import("usage.zig");
const appName = @import("apps.zig").appName;
const Proc = procs.Proc;
const assert = std.debug.assert;

pub const Show = enum { all, apps, mine, system };

pub const Sort = enum { name, cpu, memory, threads, disk, time, pid, user };

pub const Group = struct {
    key: u64,
    name: []const u8,
    bundle: []const u8,
    user: []const u8,
    pid: i32,
    first: u32,
    count: u32 = 0,
    cpu: f32 = 0,
    memory: u64 = 0,
    threads: u32 = 0,
    disk: f32 = 0,
    time_ns: u64 = 0,
    energy: f32 = 0,
    known: bool = false,
    rank: i32 = 0,
};

pub const Row = struct { group: u32, member: ?u32 = null };

pub const Options = struct {
    show: Show = .mine,
    sort: Sort = .memory,
    reversed: bool = false,
    query: []const u8 = "",
    uid: u32 = 0,
    ledger: ?*const usage.Ledger = null,
    now: i64 = 0,
};

pub fn keyOf(p: *const Proc) u64 {
    return std.hash.Wyhash.hash(0, if (p.bundle.len > 0) p.bundle else p.name);
}

fn shown(p: *const Proc, o: *const Options) bool {
    return switch (o.show) {
        .all => true,
        .apps => p.bundle.len > 0,
        .mine => p.uid == o.uid,
        .system => p.uid != o.uid,
    };
}

fn match(p: *const Proc, query: []const u8) ?i32 {
    assert(query.len > 0);
    const by_name = fuzzy.score(query, p.name);
    const by_app = if (p.bundle.len > 0) fuzzy.score(query, appName(p.bundle)) else null;
    if (by_name == null) return by_app;
    return @max(by_name.?, by_app orelse by_name.?);
}

pub const Table = struct {
    gpa: std.mem.Allocator,
    groups: std.ArrayList(Group) = .empty,
    members: std.ArrayList(u32) = .empty,
    rows: std.ArrayList(Row) = .empty,
    ranks: std.ArrayList(i32) = .empty,
    keys: std.ArrayList(u64) = .empty,
    hashes: usize = 0,
    shown: usize = 0,

    pub fn deinit(t: *Table) void {
        t.keys.deinit(t.gpa);
        t.ranks.deinit(t.gpa);
        t.groups.deinit(t.gpa);
        t.members.deinit(t.gpa);
        t.rows.deinit(t.gpa);
    }

    pub fn build(t: *Table, items: []const Proc, o: Options, expanded: *const std.AutoHashMapUnmanaged(u64, void)) !void {
        t.groups.clearRetainingCapacity();
        t.members.clearRetainingCapacity();
        t.rows.clearRetainingCapacity();
        t.shown = 0;

        var picked: std.ArrayList(u32) = .empty;
        defer picked.deinit(t.gpa);

        try t.ranks.resize(t.gpa, items.len);
        try t.keys.resize(t.gpa, items.len);
        for (items, 0..) |*p, i| {
            if (!shown(p, &o)) continue;
            t.ranks.items[i] = 0;
            if (o.query.len > 0) t.ranks.items[i] = match(p, o.query) orelse continue;
            t.keys.items[i] = keyOf(p);
            t.hashes += 1;
            try picked.append(t.gpa, @intCast(i));
        }
        t.shown = picked.items.len;
        assert(t.shown <= items.len);
        const Ctx = struct {
            items: []const Proc,
            keys: []const u64,
            sort: Sort,
            fn lt(c: @This(), a: u32, b: u32) bool {
                const ka = c.keys[a];
                const kb = c.keys[b];
                if (ka != kb) return ka < kb;
                return before(c.items[a].cpu, c.items[a].memory, c.items[b].cpu, c.items[b].memory, c.sort);
            }
        };
        std.mem.sort(u32, picked.items, Ctx{ .items = items, .keys = t.keys.items, .sort = o.sort }, Ctx.lt);
        for (picked.items) |i| {
            const p = &items[i];
            const k = t.keys.items[i];
            if (t.groups.items.len == 0 or t.groups.items[t.groups.items.len - 1].key != k) {
                try t.groups.append(t.gpa, .{
                    .key = k,
                    .name = if (p.bundle.len > 0) appName(p.bundle) else p.name,
                    .bundle = p.bundle,
                    .user = p.user,
                    .pid = p.pid,
                    .first = @intCast(t.members.items.len),
                    .rank = t.ranks.items[i],
                });
            }
            const g = &t.groups.items[t.groups.items.len - 1];
            try t.members.append(t.gpa, i);
            g.count += 1;
            g.cpu += p.cpu;
            g.memory += p.memory;
            g.threads += p.threads;
            g.disk += p.disk_rate;
            g.time_ns += p.cpu_time_ns;
            g.energy += p.energy;
            g.known = g.known or p.known;
            if (p.pid < g.pid) g.pid = p.pid;
            g.rank = @max(g.rank, t.ranks.items[i]);
        }
        if (o.query.len > 0) if (o.ledger) |l| {
            for (t.groups.items) |*g| if (g.bundle.len > 0) {
                g.rank += l.boost(g.bundle, o.now);
            };
        };
        std.mem.sort(Group, t.groups.items, o, groupLess);
        try t.buildRows(expanded);
        assert(t.rows.items.len >= t.groups.items.len);
    }

    fn buildRows(t: *Table, expanded: *const std.AutoHashMapUnmanaged(u64, void)) !void {
        for (t.groups.items, 0..) |*g, gi| {
            try t.rows.append(t.gpa, .{ .group = @intCast(gi) });
            if (g.count < 2 or !expanded.contains(g.key)) continue;
            for (t.members.items[g.first .. g.first + g.count]) |m| try t.rows.append(t.gpa, .{ .group = @intCast(gi), .member = m });
        }
    }

    pub fn group(t: *const Table, key: u64) ?*const Group {
        for (t.groups.items) |*g| if (g.key == key) return g;
        return null;
    }

    pub fn pidsOf(t: *const Table, g: *const Group, items: []const Proc, out: *std.ArrayList(i32)) !void {
        assert(g.first + g.count <= t.members.items.len);
        for (t.members.items[g.first .. g.first + g.count]) |m| {
            assert(m < items.len);
            try out.append(t.gpa, items[m].pid);
        }
    }
};

fn before(cpu_a: f32, mem_a: u64, cpu_b: f32, mem_b: u64, sort: Sort) bool {
    if (sort == .cpu and cpu_a != cpu_b) return cpu_a > cpu_b;
    return mem_a > mem_b;
}

fn groupLess(o: Options, a: Group, b: Group) bool {
    if (a.rank != b.rank) return a.rank > b.rank;
    const ord: std.math.Order = switch (o.sort) {
        .name => std.ascii.orderIgnoreCase(a.name, b.name),
        .user => std.ascii.orderIgnoreCase(a.user, b.user),
        .cpu => std.math.order(a.cpu, b.cpu),
        .memory => std.math.order(a.memory, b.memory),
        .threads => std.math.order(a.threads, b.threads),
        .disk => std.math.order(a.disk, b.disk),
        .time => std.math.order(a.time_ns, b.time_ns),
        .pid => std.math.order(a.pid, b.pid),
    };
    if (ord == .eq) return std.ascii.orderIgnoreCase(a.name, b.name) == .lt;
    const text = o.sort == .name or o.sort == .user or o.sort == .pid;
    const descending = if (text) o.reversed else !o.reversed;
    return if (descending) ord == .gt else ord == .lt;
}
