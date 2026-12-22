const std = @import("std");
const otp = @import("otpz");
const pkg = @import("mcp_computer_use_zig");

const VERSION_TEXT = "mcp-computer-use 0.1.0 (zig on otpz)\n";

fn errPrint(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, fmt, args) catch return;
    std.Io.File.stderr().writeStreamingAll(io, msg) catch {};
}

fn outPrint(io: std.Io, bytes: []const u8) void {
    std.Io.File.stdout().writeStreamingAll(io, bytes) catch {};
}

pub fn main(init: std.process.Init) !void {
    var gpa_state: std.heap.SafeAllocator = .init(init.gpa, .{});
    defer _ = gpa_state.deinit();
    const alloc = gpa_state.allocator();
    const io = init.io;
    const prog_arena = init.arena.allocator();
    const argv = try init.minimal.args.toSlice(prog_arena);

    const skip_reexec = argv.len >= 2 and (std.mem.eql(u8, argv[1], "ctl") or
        std.mem.eql(u8, argv[1], "--help") or std.mem.eql(u8, argv[1], "-h") or
        std.mem.eql(u8, argv[1], "--version"));
    if (!skip_reexec) pkg.reexec.run(alloc, init.environ_map, argv);

    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "permissions")) {
        const ax = pkg.mac.cf.trusted(true);
        const scr = pkg.mac.capture.request();
        errPrint(io, "accessibility: {s}\nscreen_recording: {s}\n", .{
            if (ax) "granted" else "not granted (prompted - enable in System Settings)",
            if (scr) "granted" else "not granted (prompted - enable in System Settings)",
        });
        return;
    }

    if (argv.len >= 2 and std.mem.eql(u8, argv[1], "ctl")) {
        const code = pkg.ctl.run(alloc, io, init.environ_map, argv[2..]) catch |err| {
            errPrint(io, "mcp-computer-use ctl: {s}\n", .{@errorName(err)});
            std.process.exit(1);
        };
        if (code != 0) std.process.exit(code);
        return;
    }

    var cfg = pkg.cli.parseArgs(alloc, argv, init.environ_map) catch |err| {
        errPrint(io, "mcp-computer-use: invalid arguments: {s}\n\n", .{@errorName(err)});
        outPrint(io, pkg.cli.helpText());
        std.process.exit(1);
    };
    defer cfg.deinit();
    if (cfg.show_help) {
        outPrint(io, pkg.cli.helpText());
        return;
    }
    if (cfg.show_version) {
        outPrint(io, VERSION_TEXT);
        return;
    }
    if (cfg.transport == .http) {
        errPrint(io, "mcp-computer-use: streamable-http transport is not enabled in this build; use stdio\n", .{});
        std.process.exit(2);
    }

    const a = cfg.allocator();
    const socket_path = cfg.socket_path orelse pkg.sockpath.resolve(a, init.environ_map);

    const node = otp.Node.init(alloc, io, "mcp-computer-use@127.0.0.1:0", .{
        .log_level = .info,
        .log_sink = .stderr,
        .max_procs = 64,
        .stack_bytes = 1024 * 1024,
    }) catch |err| {
        errPrint(io, "mcp-computer-use: failed to start otpz node: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    defer node.deinit();

    const app = pkg.app.buildApp(a, &cfg, socket_path) catch |err| {
        errPrint(io, "mcp-computer-use: failed to build application: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
    otp.application.ensureAllStarted(node, &.{app}) catch |err| {
        errPrint(io, "mcp-computer-use: failed to start application: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };

    pkg.stdio.run(alloc, io, node) catch |err| {
        errPrint(io, "mcp-computer-use: stdio error: {s}\n", .{@errorName(err)});
    };
    otp.application.stop(node, "computer_use", 3000) catch {};
}
