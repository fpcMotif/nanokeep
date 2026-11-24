const std = @import("std");
const builtin = @import("builtin");

comptime {
    if (builtin.zig_version.major != 0 or builtin.zig_version.minor != 17) @compileError("nanokeep builds with Zig 0.17.x. Run `mise exec -- zig build`; mise.toml pins the version.");
}

const info_plist =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    \\<plist version="1.0"><dict>
    \\<key>CFBundleIdentifier</key><string>dev.fpcmotif.nanokeep</string>
    \\<key>CFBundleName</key><string>nanokeep</string>
    \\<key>CFBundleDisplayName</key><string>nanokeep</string>
    \\<key>CFBundleExecutable</key><string>nanokeep</string>
    \\<key>CFBundlePackageType</key><string>APPL</string>
    \\<key>CFBundleShortVersionString</key><string>0.1.0</string>
    \\<key>CFBundleVersion</key><string>1</string>
    \\<key>LSMinimumSystemVersion</key><string>14.0</string>
    \\<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    \\<key>NSHighResolutionCapable</key><true/>
    \\</dict></plist>
    \\
;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const nanoui = b.dependency("nanoui", .{ .target = target, .optimize = optimize, .portable = true }).module("nanoui");
    const imports: []const std.Build.Module.Import = &.{.{ .name = "nanoui", .module = nanoui }};

    const exe = b.addExecutable(.{ .name = "nanokeep", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = imports,
    }) });
    exe.root_module.linkFramework("CoreGraphics", .{});
    exe.root_module.linkFramework("IOKit", .{});
    exe.root_module.linkFramework("IOSurface", .{});
    exe.root_module.linkFramework("QuartzCore", .{});
    b.installArtifact(exe);

    const plist = b.addWriteFiles().add("Info.plist", info_plist);
    const bundle = b.addSystemCommand(&.{ "/bin/sh", "-c", "set -e; mkdir -p \"$1/Contents/MacOS\"; cp \"$2\" \"$1/Contents/MacOS/nanokeep\"; cp \"$3\" \"$1/Contents/Info.plist\"; /usr/bin/codesign --force --sign - \"$1\" 2>/dev/null; /usr/bin/codesign --verify --strict \"$1\"", "bundle" });
    const app_dir = bundle.addOutputDirectoryArg("nanokeep.app");
    bundle.addFileArg(exe.getEmittedBin());
    bundle.addFileArg(plist);
    b.installDirectory(.{ .source_dir = app_dir, .install_dir = .prefix, .install_subdir = "nanokeep.app" });
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run nanokeep").dependOn(&run.step);

    const bench_nanoui = b.dependency("nanoui", .{ .target = target, .optimize = .ReleaseFast, .portable = true }).module("nanoui");
    const bench = b.addExecutable(.{ .name = "nanokeep-bench", .root_module = b.createModule(.{
        .root_source_file = b.path("src/bench.zig"),
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
        .imports = &.{.{ .name = "nanoui", .module = bench_nanoui }},
    }) });
    bench.root_module.linkFramework("CoreGraphics", .{});
    bench.root_module.linkFramework("IOKit", .{});
    bench.root_module.linkFramework("IOSurface", .{});
    bench.root_module.linkFramework("QuartzCore", .{});
    const bench_run = b.addRunArtifact(bench);
    bench_run.addPassthruArgs();
    bench_run.has_side_effects = true;
    b.step("bench", "Measure memory and latency against budgets").dependOn(&bench_run.step);

    const filters = b.option([]const []const u8, "test-filter", "Run only tests whose names contain this text") orelse &.{};
    const tests = b.addTest(.{ .filters = filters, .root_module = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = imports,
    }) });
    tests.root_module.linkFramework("CoreGraphics", .{});
    tests.root_module.linkFramework("IOKit", .{});
    tests.root_module.linkFramework("IOSurface", .{});
    tests.root_module.linkFramework("QuartzCore", .{});
    b.step("test", "Run nanokeep tests").dependOn(&b.addRunArtifact(tests).step);
}
