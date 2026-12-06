const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");

const css_size_max = 64 << 10;
const channel_tolerance = 0.5 / 255.0;

fn parse_color(value: []const u8) ![4]f32 {
    if (std.mem.startsWith(u8, value, "#")) {
        const rgb = try std.fmt.parseInt(u24, value[1..], 16);
        return .{
            @as(f32, @floatFromInt((rgb >> 16) & 0xff)) / 255,
            @as(f32, @floatFromInt((rgb >> 8) & 0xff)) / 255,
            @as(f32, @floatFromInt(rgb & 0xff)) / 255,
            1,
        };
    }
    const prefix = "rgb(";
    if (!std.mem.startsWith(u8, value, prefix) or !std.mem.endsWith(u8, value, ")")) {
        return error.DesignColorFormat;
    }
    var parts = std.mem.tokenizeAny(u8, value[prefix.len .. value.len - 1], " /");
    var color: [4]f32 = undefined;
    for (&color, 0..) |*channel, index| {
        const part = parts.next() orelse return error.DesignColorFormat;
        const number = try std.fmt.parseFloat(f32, part);
        channel.* = if (index < 3) number / 255 else number;
    }
    if (parts.next() != null) return error.DesignColorFormat;
    return color;
}

test "design colors parse from hex and from rgb with alpha" {
    try std.testing.expectEqual([4]f32{ 1, 0, 0, 1 }, try parse_color("#FF0000"));
    try std.testing.expectEqual([4]f32{ 1, 1, 1, 0.5 }, try parse_color("rgb(255 255 255 / 0.5)"));
    try std.testing.expectError(error.DesignColorFormat, parse_color("rgb(1 2 3)"));
    try std.testing.expectError(error.DesignColorFormat, parse_color("blue"));
}

test "site/tokens.css shared palette and radii match theme.zig" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    const limit: std.Io.Limit = .limited(css_size_max);
    const css = try std.Io.Dir.cwd().readFileAlloc(io, "site/tokens.css", gpa, limit);
    defer gpa.free(css);

    try expect_css_color(css, "--color-paper", theme.light.win);
    try expect_css_color(css, "--color-paper-2", theme.light.win_2);
    try expect_css_color(css, "--color-accent", theme.light.accent);
    try expect_css_color(css, "--color-accent-2", theme.light.accent_hover);
    try expect_css_color(css, "--color-night", theme.dark.win);
    try expect_css_px(css, "--radius-card", theme.radius.card);
    try expect_css_px(css, "--radius-control", theme.radius.control);
    try expect_css_px(css, "--radius-row", theme.radius.row);
}

fn css_var(css: []const u8, name: []const u8) ![]const u8 {
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, css, pos, name)) |at| {
        const after = at + name.len;
        if (after < css.len and css[after] == ':') {
            const semi = std.mem.indexOfScalarPos(u8, css, after + 1, ';') orelse {
                return error.MissingSemicolon;
            };
            return std.mem.trim(u8, css[after + 1 .. semi], " \t\r\n");
        }
        pos = after;
    }
    return error.CssTokenMissing;
}

fn expect_css_color(css: []const u8, name: []const u8, got: ui.Color) !void {
    const want = try parse_color(try css_var(css, name));
    const channels = [4]f32{ got.r, got.g, got.b, got.a };
    for (channels, want) |a, b| try std.testing.expect(@abs(a - b) <= channel_tolerance);
}

fn expect_css_px(css: []const u8, name: []const u8, want: u32) !void {
    const val = try css_var(css, name);
    try std.testing.expect(std.mem.endsWith(u8, val, "px"));
    const got = try std.fmt.parseInt(u32, val[0 .. val.len - 2], 10);
    try std.testing.expectEqual(want, got);
}

test "theme.inner floors nested radii at radius.chip" {
    try std.testing.expectEqual(@as(f32, theme.radius.chip), theme.inner(18, 16));
    try std.testing.expectEqual(@as(f32, 6), theme.inner(12, 6));
    try std.testing.expectEqual(@as(f32, theme.radius.chip), theme.inner(22, 22));
    try std.testing.expectEqual(@as(f32, 12), theme.inner(22, 10));
}

test "theme.apply and theme.surface enforce light shadow and shadowless dark ring" {
    const Probe = struct {
        fn draw(_: *@This(), c: *ui.Context) void {
            theme.apply(c);
            theme.surface(c, ui.div(c), theme.radius.card).end();
        }
    };
    var probe: Probe = .{};
    var light_t: ui.Tester = undefined;
    try light_t.init(std.testing.allocator, .init(&probe, Probe.draw), .{ .dark = false });
    defer light_t.deinit();
    try std.testing.expectEqual(theme.light.accent, light_t.ctx.theme.accent);
    try std.testing.expectEqual(theme.light.win_2, light_t.ctx.theme.background);
    try std.testing.expect(light_t.ctx.nodes.items[1].style.shadow != null);

    var dark_t: ui.Tester = undefined;
    try dark_t.init(std.testing.allocator, .init(&probe, Probe.draw), .{ .dark = true });
    defer dark_t.deinit();
    try std.testing.expectEqual(theme.dark.accent, dark_t.ctx.theme.accent);
    try std.testing.expectEqual(theme.dark.win_2, dark_t.ctx.theme.background);
    try std.testing.expect(dark_t.ctx.nodes.items[1].style.shadow == null);
    try std.testing.expect(dark_t.ctx.nodes.items[1].style.border != null);
}
