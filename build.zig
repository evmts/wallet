const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const mac = target.result.os.tag == .macos;
    // The terminal command needs no window, Keychain or node, so it also builds on Linux.
    const terminal = b.createModule(.{ .root_source_file = b.path("src/cli.zig"), .target = target, .optimize = optimize, .link_libc = true });
    terminal.linkSystemLibrary("curl", .{});
    const explain = b.addInstallArtifact(b.addExecutable(.{ .name = "field-explain", .root_module = terminal }), .{});
    b.step("explain", "Build the request explainer for the terminal").dependOn(&explain.step);
    if (!mac) b.getInstallStep().dependOn(&explain.step);
    const nano = b.dependency("nanoui", .{ .target = target, .optimize = optimize });
    const m = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize, .link_libc = true });
    m.addImport("nanoui", nano.module("nanoui"));
    m.linkSystemLibrary("sqlite3", .{});
    m.linkSystemLibrary("curl", .{});
    if (mac) m.linkFramework("Security", .{});
    const exe = b.addExecutable(.{ .name = "field", .root_module = m });
    if (mac) b.installArtifact(exe);
    const bundle = b.step("bundle", "Build a macOS app including the ZEVM executable");
    const dir = "Field.app/Contents/";
    bundle.dependOn(&b.addInstallFile(exe.getEmittedBin(), dir ++ "MacOS/field").step);
    bundle.dependOn(&b.addInstallFile(b.path("Info.plist"), dir ++ "Info.plist").step);
    const zevm = b.option([]const u8, "zevm", "Absolute path to a built ZEVM executable");
    if (zevm) |path| {
        const src: std.Build.LazyPath = .{ .cwd_relative = path };
        bundle.dependOn(&b.addInstallFile(src, dir ++ "MacOS/zevm").step);
        b.getInstallStep().dependOn(&b.addInstallFile(src, "bin/zevm").step);
    } else bundle.dependOn(&b.addFail("Pass -Dzevm=/path/to/zevm (see README)").step);
    const run = b.addRunArtifact(exe);
    if (zevm) |path| run.setEnvironmentVariable("FIELD_ZEVM", path);
    run.addPassthruArgs();
    b.step("run", "Open Field").dependOn(&run.step);
    const factory = b.option(bool, "factory-tests", "Run generated contract tests") orelse false;
    const suite = if (factory) b.createModule(.{ .root_source_file = b.path("src/factory_tests.zig"), .target = target, .optimize = optimize, .link_libc = true }) else m;
    if (factory) {
        suite.addImport("nanoui", nano.module("nanoui"));
        suite.linkSystemLibrary("sqlite3", .{});
        suite.linkSystemLibrary("curl", .{});
        if (mac) suite.linkFramework("Security", .{});
    }
    const tests = b.addTest(.{ .root_module = suite });
    b.step("test", "Run wallet tests").dependOn(&b.addRunArtifact(tests).step);
}
