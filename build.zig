const std = @import("std");
const builtin = @import("builtin");

comptime {
    if (builtin.zig_version.major != 0 or builtin.zig_version.minor != 18) @compileError("nanokeep builds with Zig 0.18.x. Run `mise exec -- zig build`; mise.toml pins the version.");
}

const macos_version_min: std.SemanticVersion = .{ .major = 14, .minor = 0, .patch = 0 };

const info_plist = std.fmt.comptimePrint(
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
    \\<key>LSMinimumSystemVersion</key><string>{d}.{d}</string>
    \\<key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    \\<key>NSHighResolutionCapable</key><true/>
    \\</dict></plist>
    \\
, .{ macos_version_min.major, macos_version_min.minor });

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = .{
        .cpu_model = .native,
        .os_tag = .macos,
        .os_version_min = .{ .semver = macos_version_min },
    } });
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

    const Journey = struct { name: []const u8, script: []const u8, dark: bool = false };
    const journeys = [_]Journey{
        .{ .name = "overview", .script = "click:Overview;live:2.5;move:Memory by Type" },
        .{ .name = "processes", .script = "click:Processes;live:2.5;move:Force Quit" },
        .{ .name = "cpu", .script = "click:CPU;live:2.5;move:Processor Load" },
        .{ .name = "memory", .script = "click:Memory;live:2.5;move:Swap" },
        .{ .name = "gpu", .script = "click:GPU;live:2.5;move:Engines" },
        .{ .name = "disk", .script = "click:Disk;live:2.5;move:Disk Activity" },
        .{ .name = "network", .script = "click:Network;live:2.5;move:Network Activity" },
        .{ .name = "energy", .script = "click:Energy;live:2.5;move:Keeping Awake" },
        .{ .name = "apps", .script = "click:Apps;live:2.5;move:Uninstall" },
        .{ .name = "cleanup", .script = "click:Cleanup;live:2.5;move:Scan" },
        .{ .name = "about", .script = "click:About This Mac;live:2.5;move:Hardware" },
        .{ .name = "cpu-show-all", .script = "click:CPU;live:2.5;click:Show All;move:Force Quit" },
        .{ .name = "cleanup-cancel", .script = "click:Cleanup;click:Scan;move:Cancel;click:Cancel;live:2;move:Scan stopped" },
        .{ .name = "memory-dark", .script = "click:Memory;live:2.5;move:Swap", .dark = true },
    };
    const e2e_step = b.step("e2e", "Drive the built macOS app through every page and fail on missing text or leaks");
    const leak_check = b.addSystemCommand(&.{ "/bin/sh", "-c", "status=0; for f; do if /usr/bin/grep -q leaked \"$f\"; then cat \"$f\"; status=1; fi; done; exit $status", "leak-check" });
    leak_check.has_side_effects = true;
    for (journeys) |j| {
        const drive = b.addSystemCommand(&.{ "/bin/sh", "-c", "err=$1; shift; \"$@\" 2>\"$err\"; code=$?; [ $code = 0 ] || cat \"$err\" >&2; exit $code", j.name });
        drive.has_side_effects = true;
        leak_check.addFileArg(drive.addOutputFileArg("stderr.txt"));
        drive.addArtifactArg(exe);
        drive.addArg(b.fmt("--nanoui-script={s}", .{j.script}));
        if (j.dark) drive.addArg("--nanoui-dark");
        const shot = drive.addPrefixedOutputFileArg("--nanoui-snapshot=", "page.png");
        drive.expectExitCode(0);
        e2e_step.dependOn(&b.addInstallFile(shot, b.fmt("e2e/{s}.png", .{j.name})).step);
    }
    e2e_step.dependOn(&leak_check.step);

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
    const test_step = b.step("test", "Run nanokeep tests");
    const tests_run = b.addRunArtifact(tests);
    tests_run.setCwd(b.path("."));
    test_step.dependOn(&tests_run.step);
    test_step.dependOn(&exe.step);
    test_step.dependOn(&bench.step);

    const tidy = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/tidy.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    const tidy_run = b.addRunArtifact(tidy);
    tidy_run.setCwd(b.path("."));
    const fmt = b.addFmt(.{ .paths = &.{ b.path("src"), b.path("build.zig") }, .check = true });
    const tidy_step = b.step("tidy", "Check formatting and the TigerStyle limits");
    tidy_step.dependOn(&tidy_run.step);
    tidy_step.dependOn(&fmt.step);
    test_step.dependOn(tidy_step);
}
