const std = @import("std");
const Ast = std.zig.Ast;

const line_length_max = 100;
const function_lines_max = 70;
const source_size_max = 4 << 20;
const unbounded_loop = "while " ++ "(true)";

const long_functions_allowed = [_][]const u8{
    "metrics.zig:applySnapshot",
    "surface.zig:computeDirty",
    "surface.zig:drawGlass",
    "surface.zig:drawGlyph",
    "surface.zig:rasterDirty",
};

const LongLines = struct { file: []const u8, count_max: u32 };
const long_lines_allowed = [_]LongLines{
    .{ .file = "app.zig", .count_max = 27 },
    .{ .file = "apps.zig", .count_max = 7 },
    .{ .file = "bench.zig", .count_max = 20 },
    .{ .file = "cleaner.zig", .count_max = 16 },
    .{ .file = "fda.zig", .count_max = 35 },
    .{ .file = "groups.zig", .count_max = 5 },
    .{ .file = "iokit.zig", .count_max = 12 },
    .{ .file = "machine.zig", .count_max = 3 },
    .{ .file = "main.zig", .count_max = 1 },
    .{ .file = "measure.zig", .count_max = 3 },
    .{ .file = "metrics.zig", .count_max = 15 },
    .{ .file = "plist.zig", .count_max = 6 },
    .{ .file = "procs.zig", .count_max = 21 },
    .{ .file = "run.zig", .count_max = 3 },
    .{ .file = "surface.zig", .count_max = 145 },
    .{ .file = "tests.zig", .count_max = 121 },
    .{ .file = "usage.zig", .count_max = 2 },
    .{ .file = "view.zig", .count_max = 27 },
    .{ .file = "view_about.zig", .count_max = 7 },
    .{ .file = "view_apps.zig", .count_max = 9 },
    .{ .file = "view_card.zig", .count_max = 25 },
    .{ .file = "view_clean.zig", .count_max = 26 },
    .{ .file = "view_hw.zig", .count_max = 35 },
    .{ .file = "view_net.zig", .count_max = 4 },
    .{ .file = "view_procs.zig", .count_max = 20 },
    .{ .file = "view_table.zig", .count_max = 9 },
    .{ .file = "walk.zig", .count_max = 15 },
    .{ .file = "worktree.zig", .count_max = 7 },
};

const non_mono_print_allowed = [_]LongLines{
    .{ .file = "view.zig", .count_max = 3 },
    .{ .file = "view_about.zig", .count_max = 1 },
    .{ .file = "view_card.zig", .count_max = 1 },
    .{ .file = "view_clean.zig", .count_max = 1 },
    .{ .file = "view_hw.zig", .count_max = 9 },
    .{ .file = "view_procs.zig", .count_max = 1 },
};

test "source files keep the TigerStyle limits" {
    const io = std.testing.io;
    const gpa = std.testing.allocator;
    var src = try std.Io.Dir.cwd().openDir(io, "src", .{ .iterate = true });
    defer src.close(io);

    var report: std.ArrayList(u8) = .empty;
    defer report.deinit(gpa);
    var long_functions_seen: [long_functions_allowed.len]bool = @splat(false);
    var files = src.iterate();
    while (try files.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".zig")) continue;
        const limit: std.Io.Limit = .limited(source_size_max);
        const source = try src.readFileAllocOptions(io, entry.name, gpa, limit, .of(u8), 0);
        defer gpa.free(source);
        try tidy_file(gpa, &report, entry.name, source, &long_functions_seen);
    }
    for (long_functions_allowed, long_functions_seen) |name, seen| {
        if (seen) continue;
        const message = "{s}: fits in {d} lines now, drop it from long_functions_allowed\n";
        try report.print(gpa, message, .{
            name,
            function_lines_max,
        });
    }
    if (report.items.len > 0) {
        std.debug.print("\n{s}", .{report.items});
        return error.TidyViolations;
    }
}

fn tidy_file(
    gpa: std.mem.Allocator,
    report: *std.ArrayList(u8),
    file: []const u8,
    source: [:0]const u8,
    long_functions_seen: []bool,
) !void {
    std.debug.assert(std.mem.endsWith(u8, file, ".zig"));
    std.debug.assert(long_functions_seen.len == long_functions_allowed.len);

    if (!snake_case(file[0 .. file.len - ".zig".len])) {
        try report.print(gpa, "{s}: name the file in snake_case\n", .{file});
    }
    if (std.mem.indexOf(u8, source, unbounded_loop) != null) {
        const message = "{s}: has `{s}`, give the loop a fixed bound\n";
        try report.print(gpa, message, .{ file, unbounded_loop });
    }
    try tidy_asserts(gpa, report, file, source);
    try tidy_view_rules(gpa, report, file, source);
    const long_lines = long_line_count(source);
    const long_lines_max = long_lines_allowed_for(file);
    if (long_lines != long_lines_max) {
        try report.print(gpa, "{s}: {d} lines over {d} columns, long_lines_allowed says {d}\n", .{
            file,
            long_lines,
            line_length_max,
            long_lines_max,
        });
    }
    try tidy_functions(gpa, report, file, source, long_functions_seen);
}

fn tidy_functions(
    gpa: std.mem.Allocator,
    report: *std.ArrayList(u8),
    file: []const u8,
    source: [:0]const u8,
    long_functions_seen: []bool,
) !void {
    var tree = try Ast.parse(gpa, source, .{ .recover = false, .mode = .zig });
    defer tree.deinit(gpa);
    std.debug.assert(tree.errors.len == 0);

    for (0..tree.nodes.len) |index| {
        const node: Ast.Node.Index = @fromBackingInt(@intCast(index));
        if (tree.nodeTag(node) != .fn_decl) continue;
        const line_first = tree.tokenLocation(0, tree.firstToken(node)).line;
        const line_last = tree.tokenLocation(0, tree.lastToken(node)).line;
        std.debug.assert(line_last >= line_first);
        const lines = line_last - line_first + 1;
        if (lines <= function_lines_max) continue;
        var buffer: [1]Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, node).?;
        var key_buffer: [128]u8 = undefined;
        const key = try std.fmt.bufPrint(&key_buffer, "{s}:{s}", .{
            file,
            tree.tokenSlice(proto.name_token.?),
        });
        if (long_function_index(key)) |allowed| {
            long_functions_seen[allowed] = true;
        } else {
            try report.print(gpa, "{s}: {d} lines, split it to at most {d}\n", .{
                key,
                lines,
                function_lines_max,
            });
        }
    }
}

fn snake_case(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |c| {
        const allowed = std.ascii.isLower(c) or std.ascii.isDigit(c) or c == '_';
        if (!allowed) return false;
    }
    return true;
}

fn long_line_count(source: []const u8) u32 {
    var count: u32 = 0;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const columns = std.unicode.utf8CountCodepoints(line) catch line.len;
        if (columns > line_length_max) count += 1;
    }
    return count;
}

fn long_lines_allowed_for(file: []const u8) u32 {
    for (long_lines_allowed) |allowed| {
        if (std.mem.eql(u8, allowed.file, file)) return allowed.count_max;
    }
    return 0;
}

fn long_function_index(key: []const u8) ?usize {
    for (long_functions_allowed, 0..) |allowed, index| {
        if (std.mem.eql(u8, allowed, key)) return index;
    }
    return null;
}

test "tidy counts columns in code points and flags only lines past the limit" {
    const at_limit: [line_length_max]u8 = @splat('a');
    try std.testing.expectEqual(@as(u32, 0), long_line_count(&(at_limit ++ "\n".*)));
    try std.testing.expectEqual(@as(u32, 1), long_line_count(&(at_limit ++ "b\n".* ++ at_limit)));
    const e_acute = "é".*;
    const wide = comptime wide: {
        var bytes: [line_length_max * e_acute.len]u8 = undefined;
        for (0..line_length_max) |index| {
            @memcpy(bytes[index * e_acute.len ..][0..e_acute.len], &e_acute);
        }
        break :wide bytes;
    };
    try std.testing.expectEqual(@as(u32, 0), long_line_count(&wide));
}

test "tidy accepts snake_case file names only" {
    try std.testing.expect(snake_case("view_about"));
    try std.testing.expect(snake_case("x86"));
    try std.testing.expect(!snake_case("ViewAbout"));
    try std.testing.expect(!snake_case("view-about"));
    try std.testing.expect(!snake_case(""));
}

test "tidy reports a function over the limit that the allow list does not name" {
    const gpa = std.testing.allocator;
    var source: std.ArrayList(u8) = .empty;
    defer source.deinit(gpa);
    try source.appendSlice(gpa, "fn long() void {\n");
    for (0..function_lines_max) |_| try source.appendSlice(gpa, "    _ = 0;\n");
    try source.appendSlice(gpa, "}\nfn short() void {}\n");
    try source.append(gpa, 0);
    const text = source.items[0 .. source.items.len - 1 :0];

    var report: std.ArrayList(u8) = .empty;
    defer report.deinit(gpa);
    var seen: [long_functions_allowed.len]bool = @splat(false);
    try tidy_functions(gpa, &report, "fixture.zig", text, &seen);
    const expected = "fixture.zig:long: 72 lines, split it to at most 70\n";
    try std.testing.expectEqualStrings(expected, report.items);
}

fn tidy_view_rules(
    gpa: std.mem.Allocator,
    report: *std.ArrayList(u8),
    file: []const u8,
    source: []const u8,
) !void {
    if (!std.mem.startsWith(u8, file, "view")) return;
    if (has_raw_color(source)) {
        const msg = "{s}: take colors from theme.of(c) or theme.hue(c, ...), not raw colors\n";
        try report.print(gpa, msg, .{file});
    }
    if (!std.mem.eql(u8, file, "view_card.zig") and has_shadow_call(source)) {
        const msg = "{s}: draw cards with theme.surface instead of raw .shadow()\n";
        try report.print(gpa, msg, .{file});
    }
    const non_mono = non_mono_print_count(source);
    const non_mono_max = allowed_count_for(&non_mono_print_allowed, file);
    if (non_mono != non_mono_max) {
        const msg = "{s}: {d} non-mono ui.text(c.print), allowed {d}; use card.figure or .mono\n";
        try report.print(gpa, msg, .{ file, non_mono, non_mono_max });
    }
}

fn tidy_asserts(
    gpa: std.mem.Allocator,
    report: *std.ArrayList(u8),
    file: []const u8,
    source: []const u8,
) !void {
    if (std.mem.eql(u8, file, "tidy.zig")) return;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "assert(") == null) continue;
        const bad = std.mem.indexOf(u8, line, ".len >= 0") != null or
            std.mem.indexOf(u8, line, "c.theme.") != null or
            std.mem.indexOf(u8, line, "c.size.") != null;
        if (bad) {
            try report.print(gpa, "{s}: remove tautological assert\n", .{file});
            return;
        }
    }
}

fn allowed_count_for(table: []const LongLines, file: []const u8) u32 {
    for (table) |allowed| {
        if (std.mem.eql(u8, allowed.file, file)) return allowed.count_max;
    }
    return 0;
}

fn non_mono_print_count(source: []const u8) u32 {
    var count: u32 = 0;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "ui.text(") == null) continue;
        if (std.mem.indexOf(u8, line, "c.print(") == null) continue;
        if (std.mem.indexOf(u8, line, ".mono = true") != null) continue;
        count += 1;
    }
    return count;
}

fn has_raw_color(source: []const u8) bool {
    const needles = [_][]const u8{ ".hex(", "Color{" };
    for (needles) |needle| {
        if (std.mem.indexOf(u8, source, needle) != null) return true;
    }
    return false;
}

fn has_shadow_call(source: []const u8) bool {
    const needles = [_][]const u8{ ".shadow(", ".shadowSm(", ".shadowMd(", ".shadowLg(" };
    for (needles) |needle| {
        if (std.mem.indexOf(u8, source, needle) != null) return true;
    }
    return false;
}

test "tidy rejects raw colors and raw shadows in view files" {
    const gpa = std.testing.allocator;
    var report: std.ArrayList(u8) = .empty;
    defer report.deinit(gpa);
    const bad = "const c = Color.hex(0xffffff);\nconst d = box.shadowSm();\n";
    try tidy_view_rules(gpa, &report, "view_fake.zig", bad);
    try std.testing.expect(std.mem.indexOf(u8, report.items, "not raw colors") != null);
    try std.testing.expect(std.mem.indexOf(u8, report.items, "theme.surface") != null);

    report.clearRetainingCapacity();
    try tidy_view_rules(gpa, &report, "theme.zig", bad);
    try std.testing.expectEqual(@as(usize, 0), report.items.len);
}

test "tidy rejects non-mono ui.text(c.print) and tautological asserts" {
    const gpa = std.testing.allocator;
    var report: std.ArrayList(u8) = .empty;
    defer report.deinit(gpa);

    const var_width = "ui.text(c, c.print(\"{d} of {d}\", .{ a, b }), .{ .size = 12 });\n";
    try tidy_view_rules(gpa, &report, "view_fake.zig", var_width);
    try std.testing.expect(std.mem.indexOf(u8, report.items, "non-mono") != null);

    report.clearRetainingCapacity();
    const mono_ok = "ui.text(c, c.print(\"{d}\", .{n}), .{ .size = 12, .mono = true });\n";
    try tidy_view_rules(gpa, &report, "view_fake.zig", mono_ok);
    try std.testing.expectEqual(@as(usize, 0), report.items.len);

    const taut = "assert(items.len >= 0);\n";
    try tidy_asserts(gpa, &report, "view_fake.zig", taut);
    try std.testing.expect(std.mem.indexOf(u8, report.items, "tautological") != null);
}
