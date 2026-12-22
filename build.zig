const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const otpz_dep = b.dependency("otpz", .{
        .target = target,
        .optimize = optimize,
    });
    const otpz_mod = otpz_dep.module("otpz");

    const mod = b.addModule("mcp_computer_use_zig", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    mod.addImport("otpz", otpz_mod);
    linkMacFrameworks(mod);

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    exe_mod.addImport("mcp_computer_use_zig", mod);
    exe_mod.addImport("otpz", otpz_mod);
    linkMacFrameworks(exe_mod);

    const exe = b.addExecutable(.{
        .name = "mcp-computer-use",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Run mcp-computer-use");
    run_step.dependOn(&run_cmd.step);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    test_mod.addImport("mcp_computer_use_zig", mod);
    test_mod.addImport("otpz", otpz_mod);
    linkMacFrameworks(test_mod);
    const tests = b.addTest(.{ .root_module = test_mod });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);
}

fn linkMacFrameworks(m: *std.Build.Module) void {
    if (m.resolved_target.?.result.os.tag != .macos) return;
    for ([_][]const u8{
        "ApplicationServices",
        "CoreFoundation",
        "CoreGraphics",
        "Foundation",
        "AppKit",
        "ImageIO",
        "Vision",
    }) |f| m.linkFramework(f, .{});
    m.linkSystemLibrary("objc", .{});
}
