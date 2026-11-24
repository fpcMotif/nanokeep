const std = @import("std");
const iokit = @import("iokit.zig");
const assert = std.debug.assert;

extern "c" fn mach_host_self() c_uint;
extern "c" fn host_processor_info(host: c_uint, flavor: c_int, count: *c_uint, info: *?[*]c_int, info_count: *c_uint) c_int;
extern "c" fn host_statistics64(host: c_uint, flavor: c_int, info: *anyopaque, count: *c_uint) c_int;
extern "c" fn vm_deallocate(task: c_uint, addr: usize, size: usize) c_int;
extern "c" var mach_task_self_: c_uint;
extern "c" var vm_kernel_page_size: usize;
extern "c" fn sysctlbyname(name: [*:0]const u8, old: ?*anyopaque, oldlen: ?*usize, new: ?*const anyopaque, newlen: usize) c_int;
extern "c" fn getloadavg(load: *[3]f64, n: c_int) c_int;
extern "c" fn statfs(path: [*:0]const u8, buf: *StatFs) c_int;

pub const StatFs = extern struct {
    bsize: u32,
    iosize: i32,
    blocks: u64,
    bfree: u64,
    bavail: u64,
    files: u64,
    ffree: u64,
    fsid: [2]i32,
    owner: u32,
    fstype: u32,
    flags: u32,
    fssubtype: u32,
    fstypename: [16]u8,
    mntonname: [1024]u8,
    mntfromname: [1024]u8,
    flags_ext: u32,
    reserved: [7]u32,
};

comptime {
    assert(@sizeOf(StatFs) == 2168);
}

const PROCESSOR_CPU_LOAD_INFO = 2;
const HOST_VM_INFO64 = 4;

pub const max_cores = 64;
pub const history_len = 1800;

const VmStats = extern struct {
    free_count: u32,
    active_count: u32,
    inactive_count: u32,
    wire_count: u32,
    zero_fill_count: u64,
    reactivations: u64,
    pageins: u64,
    pageouts: u64,
    faults: u64,
    cow_faults: u64,
    lookups: u64,
    hits: u64,
    purges: u64,
    purgeable_count: u32,
    speculative_count: u32,
    decompressions: u64,
    compressions: u64,
    swapins: u64,
    swapouts: u64,
    compressor_page_count: u32,
    throttled_count: u32,
    external_page_count: u32,
    internal_page_count: u32,
    total_uncompressed_pages_in_compressor: u64,
};

const SwapUsage = extern struct { total: u64, avail: u64, used: u64, pagesize: u32, encrypted: bool };

comptime {
    assert(@sizeOf(VmStats) == 152);
    assert(@sizeOf(SwapUsage) == 32);
}

pub const Pressure = enum {
    normal,
    elevated,
    critical,

    pub fn title(p: Pressure) []const u8 {
        return switch (p) {
            .normal => "Normal",
            .elevated => "Elevated",
            .critical => "Critical",
        };
    }
};

pub const Cpu = struct {
    user: f32 = 0,
    system: f32 = 0,
    cores: [max_cores]f32 = @splat(0),
    count: usize = 0,
    efficiency: usize = 0,
    load: [3]f64 = @splat(0),

    pub fn busy(c: *const Cpu) f32 {
        return c.user + c.system;
    }
};

pub const Memory = struct {
    total: u64 = 0,
    app: u64 = 0,
    wired: u64 = 0,
    compressed: u64 = 0,
    cached: u64 = 0,
    swap_used: u64 = 0,
    swap_total: u64 = 0,
    pressure: f32 = 0,
    level: Pressure = .normal,
    pageins: f32 = 0,
    swapouts: f32 = 0,

    pub fn used(m: *const Memory) u64 {
        return m.app + m.wired + m.compressed;
    }

    pub fn free(m: *const Memory) u64 {
        return m.total -| m.used() -| m.cached;
    }
};

pub const Disk = struct {
    read: f32 = 0,
    write: f32 = 0,
    read_total: u64 = 0,
    written_total: u64 = 0,
};

pub const Net = struct {
    in: f32 = 0,
    out: f32 = 0,
    received: u64 = 0,
    sent: u64 = 0,
};

pub const NetBytes = struct { in: u64 = 0, out: u64 = 0 };

extern "c" fn sysctl(name: [*]const c_int, len: c_uint, old: ?*anyopaque, oldlen: *usize, new: ?*const anyopaque, newlen: usize) c_int;

pub fn netBytes(gpa: std.mem.Allocator) NetBytes {
    const CTL_NET = 4;
    const PF_ROUTE = 17;
    const NET_RT_IFLIST2 = 6;
    const growth_room = 4096;
    const mib = [_]c_int{ CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
    var len: usize = 0;
    if (sysctl(&mib, mib.len, null, &len, null, 0) != 0 or len == 0) return .{};
    const buf = gpa.alloc(u8, len + growth_room) catch return .{};
    defer gpa.free(buf);
    var got = buf.len;
    if (sysctl(&mib, mib.len, buf.ptr, &got, null, 0) != 0) return .{};
    return sumInterfaces(buf[0..got]);
}

pub fn sumInterfaces(buf: []const u8) NetBytes {
    const RTM_IFINFO2 = 0x12;
    const IFF_UP = 0x1;
    const IFF_LOOPBACK = 0x8;
    const type_at = 3;
    const flags_at = 8;
    const ibytes_at = 96;
    const obytes_at = 104;
    const min_len = obytes_at + @sizeOf(u64);
    var out: NetBytes = .{};
    var off: usize = 0;
    for (0..buf.len / 2 + 1) |_| {
        if (off + min_len > buf.len) break;
        const msglen = std.mem.readInt(u16, buf[off..][0..2], .little);
        if (msglen == 0) break;
        if (buf[off + type_at] == RTM_IFINFO2 and off + msglen <= buf.len) {
            const flags = std.mem.readInt(i32, buf[off + flags_at ..][0..4], .little);
            if (flags & IFF_UP != 0 and flags & IFF_LOOPBACK == 0) {
                out.in += std.mem.readInt(u64, buf[off + ibytes_at ..][0..8], .little);
                out.out += std.mem.readInt(u64, buf[off + obytes_at ..][0..8], .little);
            }
        }
        off += msglen;
    }
    return out;
}

fn readNetBytes(buf: []u8) ?NetBytes {
    const CTL_NET = 4;
    const PF_ROUTE = 17;
    const NET_RT_IFLIST2 = 6;
    const mib = [_]c_int{ CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
    var len: usize = 0;
    if (sysctl(&mib, mib.len, null, &len, null, 0) != 0 or len == 0 or len > buf.len) return null;
    var got = buf.len;
    if (sysctl(&mib, mib.len, buf.ptr, &got, null, 0) != 0) return null;
    assert(got <= buf.len);
    return sumInterfaces(buf[0..got]);
}

pub const Sample = struct {
    t: f64 = 0,
    cpu_user: f32 = 0,
    cpu_system: f32 = 0,
    mem_app: f32 = 0,
    mem_wired: f32 = 0,
    mem_compressed: f32 = 0,
    mem_cached: f32 = 0,
    gpu: f32 = 0,
    disk_read: f32 = 0,
    disk_write: f32 = 0,
    net_in: f32 = 0,
    net_out: f32 = 0,
    power: f32 = 0,
};

pub const History = struct {
    items: [history_len]Sample = undefined,
    head: usize = 0,
    len: usize = 0,

    pub fn push(h: *History, s: *const Sample) void {
        assert(h.head < history_len);
        assert(h.len <= history_len);
        h.items[(h.head + h.len) % history_len] = s.*;
        if (h.len < history_len) h.len += 1 else h.head = (h.head + 1) % history_len;
        assert(h.len <= history_len);
    }

    pub fn get(h: *const History, i: usize) Sample {
        assert(i < h.len);
        assert(h.head < history_len);
        return h.items[(h.head + i) % history_len];
    }

    pub fn last(h: *const History) ?Sample {
        return if (h.len == 0) null else h.get(h.len - 1);
    }

    pub fn at(h: *const History, t: f64, slack: f64) ?Sample {
        if (h.len == 0) return null;
        if (t < h.get(0).t - slack) return null;
        var lo: usize = 0;
        var hi: usize = h.len;
        for (0..16) |_| {
            if (hi - lo <= 1) break;
            const mid = (lo + hi) / 2;
            if (h.get(mid).t <= t) lo = mid else hi = mid;
        }
        assert(hi - lo <= 1);
        return h.get(lo);
    }

    pub fn column(h: *const History, now: f64, span: f64, cols: usize, i: usize, slack: f64) ?Sample {
        const step = span / @as(f64, @floatFromInt(@max(1, cols)));
        const t = now - step * @as(f64, @floatFromInt(cols - 1 - i));
        return h.at(t, slack);
    }

    pub fn peak(h: *const History, since: f64, comptime field: []const u8) f32 {
        var m: f32 = 0;
        var i = h.len;
        while (i > 0) : (i -= 1) {
            const s = h.get(i - 1);
            if (s.t < since) break;
            m = @max(m, @field(s, field));
        }
        return m;
    }

    pub fn average(h: *const History, since: f64, comptime field: []const u8) f32 {
        var sum: f64 = 0;
        var n: usize = 0;
        var i = h.len;
        while (i > 0) : (i -= 1) {
            const s = h.get(i - 1);
            if (s.t < since) break;
            sum += @field(s, field);
            n += 1;
        }
        return if (n == 0) 0 else @floatCast(sum / @as(f64, @floatFromInt(n)));
    }
};

pub const SysSnapshot = struct {
    cpu_ticks: [max_cores][3]u64 = @splat(@splat(0)),
    cpu_count: usize = 0,
    cpu_busy: u64 = 0,
    cpu_all: u64 = 0,
    load: [3]f64 = @splat(0),
    vm_valid: bool = false,
    app: u64 = 0,
    wired: u64 = 0,
    compressed: u64 = 0,
    cached: u64 = 0,
    pageins: u64 = 0,
    swapouts: u64 = 0,
    swap_used: u64 = 0,
    swap_total: u64 = 0,
    pressure: f32 = 0,
    level: Pressure = .normal,
    gpu: iokit.Gpu = .{},
    disk: iokit.DiskBytes = .{},
    net: NetBytes = .{},
    temps: iokit.Temps = .{},
    power: iokit.Power = .{},
    thermal: iokit.Thermal = .nominal,
    disk_free: u64 = 0,
    disk_total: u64 = 0,
    awake: [32]iokit.Assertion = undefined,
    awake_count: usize = 0,
};

pub fn readSnapshot(home: ?[*:0]const u8, thermo: *iokit.Thermometer) SysSnapshot {
    var snap: SysSnapshot = .{};
    var cpus: c_uint = 0;
    var info: ?[*]c_int = null;
    var count: c_uint = 0;
    if (host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &cpus, &info, &count) == 0) if (info) |data| {
        defer _ = vm_deallocate(mach_task_self_, @intFromPtr(data), count * @sizeOf(c_int));
        const n: usize = @min(cpus, max_cores);
        snap.cpu_count = n;
        for (0..n) |i| {
            const t = data[i * 4 ..][0..4];
            const u = @as(u64, @as(u32, @bitCast(t[0]))) + @as(u32, @bitCast(t[3]));
            const sy: u64 = @as(u32, @bitCast(t[1]));
            const id: u64 = @as(u32, @bitCast(t[2]));
            snap.cpu_ticks[i] = .{ u, sy, id };
            snap.cpu_busy += u + sy;
            snap.cpu_all += u + sy + id;
        }
    };
    _ = getloadavg(&snap.load, 3);
    var vm: VmStats = undefined;
    var vcount: c_uint = @sizeOf(VmStats) / @sizeOf(c_int);
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, &vm, &vcount) == 0) {
        snap.vm_valid = true;
        const page: u64 = vm_kernel_page_size;
        snap.app = (@as(u64, vm.internal_page_count) -| vm.purgeable_count) * page;
        snap.wired = @as(u64, vm.wire_count) * page;
        snap.compressed = @as(u64, vm.compressor_page_count) * page;
        snap.cached = (@as(u64, vm.external_page_count) + vm.purgeable_count) * page;
        snap.pageins = vm.pageins;
        snap.swapouts = vm.swapouts;
    }
    var swap: SwapUsage = undefined;
    var slen: usize = @sizeOf(SwapUsage);
    if (sysctlbyname("vm.swapusage", &swap, &slen, null, 0) == 0) {
        snap.swap_used = swap.used;
        snap.swap_total = swap.total;
    }
    if (sysctlInt("kern.memorystatus_level")) |free| snap.pressure = @floatFromInt(100 - std.math.clamp(free, 0, 100));
    snap.level = switch (sysctlInt("kern.memorystatus_vm_pressure_level") orelse 1) {
        4 => .critical,
        2 => .elevated,
        else => .normal,
    };
    snap.gpu = iokit.gpu();
    snap.disk = iokit.diskBytes();
    var net_buf: [64 * 1024]u8 = undefined;
    snap.net = readNetBytes(&net_buf) orelse netBytes(std.heap.page_allocator);
    snap.temps = thermo.read();
    snap.power = iokit.power();
    snap.thermal = iokit.thermal();
    snap.awake_count = iokit.assertions(&snap.awake);
    if (home) |h| {
        var fs: StatFs = undefined;
        if (statfs(h, &fs) == 0) {
            snap.disk_free = fs.bavail * fs.bsize;
            snap.disk_total = fs.blocks * fs.bsize;
        }
    }
    return snap;
}

pub const Metrics = struct {
    cpu: Cpu = .{},
    memory: Memory = .{},
    gpu: iokit.Gpu = .{},
    disk: Disk = .{},
    net: Net = .{},
    temps: iokit.Temps = .{},
    power: iokit.Power = .{},
    thermal: iokit.Thermal = .nominal,
    history: History = .{},
    thermometer: iokit.Thermometer = .{},
    prev_ticks: [max_cores][3]u64 = @splat(@splat(0)),
    prev_pageins: u64 = 0,
    prev_swapouts: u64 = 0,
    prev_disk: iokit.DiskBytes = .{},
    prev_net: NetBytes = .{},
    prev_t: f64 = 0,
    samples: usize = 0,

    pub fn init() Metrics {
        var m: Metrics = .{};
        m.cpu.efficiency = @intCast(sysctlInt("hw.perflevel1.logicalcpu") orelse 0);
        m.memory.total = @intCast(sysctlInt("hw.memsize") orelse 0);
        return m;
    }

    pub fn deinit(m: *Metrics) void {
        m.thermometer.deinit();
    }

    pub fn sample(m: *Metrics, now: f64, power_watts: f32) void {
        const s = readSnapshot(null, &m.thermometer);
        m.applySnapshot(&s, now, power_watts);
    }

    pub fn applySnapshot(m: *Metrics, s: *const SysSnapshot, now: f64, power_watts: f32) void {
        const wall = now - m.prev_t;
        const first = m.samples == 0;
        var user: u64 = 0;
        var sys: u64 = 0;
        var all: u64 = 0;
        for (0..s.cpu_count) |i| {
            const cur = s.cpu_ticks[i];
            const before = m.prev_ticks[i];
            const du = cur[0] -| before[0];
            const ds = cur[1] -| before[1];
            const di = cur[2] -| before[2];
            const sum = du + ds + di;
            if (!first and sum > 0) m.cpu.cores[i] = @floatCast(@as(f64, @floatFromInt(du + ds)) / @as(f64, @floatFromInt(sum)) * 100);
            user += du;
            sys += ds;
            all += sum;
            m.prev_ticks[i] = cur;
        }
        m.cpu.count = s.cpu_count;
        if (!first and all > 0) {
            m.cpu.user = @floatCast(@as(f64, @floatFromInt(user)) / @as(f64, @floatFromInt(all)) * 100);
            m.cpu.system = @floatCast(@as(f64, @floatFromInt(sys)) / @as(f64, @floatFromInt(all)) * 100);
        }
        m.cpu.load = s.load;
        if (s.vm_valid) {
            m.memory.app = s.app;
            m.memory.wired = s.wired;
            m.memory.compressed = s.compressed;
            m.memory.cached = s.cached;
            if (!first and wall > 0) {
                m.memory.pageins = @floatCast(@as(f64, @floatFromInt(s.pageins -| m.prev_pageins)) / wall);
                m.memory.swapouts = @floatCast(@as(f64, @floatFromInt(s.swapouts -| m.prev_swapouts)) / wall);
            }
            m.prev_pageins = s.pageins;
            m.prev_swapouts = s.swapouts;
        }
        m.memory.swap_used = s.swap_used;
        m.memory.swap_total = s.swap_total;
        m.memory.pressure = s.pressure;
        m.memory.level = s.level;
        m.gpu = s.gpu;
        if (!first and wall > 0) {
            m.disk.read = @floatCast(@as(f64, @floatFromInt(s.disk.read -| m.prev_disk.read)) / wall);
            m.disk.write = @floatCast(@as(f64, @floatFromInt(s.disk.written -| m.prev_disk.written)) / wall);
        }
        m.disk.read_total = s.disk.read;
        m.disk.written_total = s.disk.written;
        m.prev_disk = s.disk;
        if (!first and wall > 0) {
            m.net.in = @floatCast(@as(f64, @floatFromInt(s.net.in -| m.prev_net.in)) / wall);
            m.net.out = @floatCast(@as(f64, @floatFromInt(s.net.out -| m.prev_net.out)) / wall);
        }
        m.net.received = s.net.in;
        m.net.sent = s.net.out;
        m.prev_net = s.net;
        m.temps = s.temps;
        m.power = s.power;
        m.thermal = s.thermal;
        m.prev_t = now;
        m.samples += 1;
        if (first) return;
        const total: f32 = @floatFromInt(@max(1, m.memory.total));
        m.history.push(&.{
            .t = now,
            .cpu_user = m.cpu.user,
            .cpu_system = m.cpu.system,
            .mem_app = @as(f32, @floatFromInt(m.memory.app)) / total,
            .mem_wired = @as(f32, @floatFromInt(m.memory.wired)) / total,
            .mem_compressed = @as(f32, @floatFromInt(m.memory.compressed)) / total,
            .mem_cached = @as(f32, @floatFromInt(m.memory.cached)) / total,
            .gpu = m.gpu.device,
            .disk_read = m.disk.read,
            .disk_write = m.disk.write,
            .net_in = m.net.in,
            .net_out = m.net.out,
            .power = power_watts,
        });
    }
};

pub fn sysctlInt(name: [*:0]const u8) ?i64 {
    var buf: [8]u8 = @splat(0);
    var len: usize = buf.len;
    if (sysctlbyname(name, &buf, &len, null, 0) != 0) return null;
    return switch (len) {
        4 => std.mem.readInt(i32, buf[0..4], .little),
        8 => std.mem.readInt(i64, &buf, .little),
        else => null,
    };
}

pub fn sysctlText(name: [*:0]const u8, buf: []u8) []const u8 {
    var len: usize = buf.len;
    if (sysctlbyname(name, buf.ptr, &len, null, 0) != 0) return "";
    return std.mem.sliceTo(buf[0..len], 0);
}

pub fn rate(buf: []u8, bytes_per_s: f32) []const u8 {
    const units = [_][]const u8{ "B/s", "KB/s", "MB/s", "GB/s" };
    var v: f64 = @max(0, bytes_per_s);
    var u: usize = 0;
    while (v >= 1000 and u + 1 < units.len) : (u += 1) v /= 1000;
    if (v >= 100 or u == 0) return std.fmt.bufPrint(buf, "{d:.0} {s}", .{ v, units[u] }) catch "?";
    return std.fmt.bufPrint(buf, "{d:.1} {s}", .{ v, units[u] }) catch "?";
}

pub fn watts(buf: []u8, w: f32) []const u8 {
    if (w < 1) return std.fmt.bufPrint(buf, "{d:.0} mW", .{w * 1000}) catch "?";
    if (w >= 100) return std.fmt.bufPrint(buf, "{d:.0} W", .{w}) catch "?";
    return std.fmt.bufPrint(buf, "{d:.1} W", .{w}) catch "?";
}

pub fn uptime(buf: []u8, seconds: i64) []const u8 {
    const s: u64 = @intCast(@max(0, seconds));
    const d = s / std.time.s_per_day;
    const h = (s % std.time.s_per_day) / std.time.s_per_hour;
    const m = (s % std.time.s_per_hour) / std.time.s_per_min;
    if (d > 0) return std.fmt.bufPrint(buf, "{d}d {d}h", .{ d, h }) catch "?";
    if (h > 0) return std.fmt.bufPrint(buf, "{d}h {d}m", .{ h, m }) catch "?";
    return std.fmt.bufPrint(buf, "{d}m", .{m}) catch "?";
}
