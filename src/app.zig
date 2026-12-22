//! otpz application `computer_use`: policy server, macOS backend server and
//! the control socket server under a one_for_one supervisor.
const std = @import("std");
const otp = @import("otpz");
const supervisor = otp.supervisor;
const application = otp.application;
const cli = @import("cli.zig");
const policy = @import("policy.zig");
const backend = @import("backend.zig");
const control = @import("control.zig");
const Allocator = std.mem.Allocator;

pub fn buildApp(a: Allocator, cfg: *const cli.Config, socket_path: []const u8) !application.App {
    var children: std.ArrayListUnmanaged(supervisor.ChildSpec) = .empty;

    const pargs = try a.create(policy.PolicyServer.Args);
    pargs.* = .{ .allow_input = cfg.allow_input, .allow_whole_screen = cfg.allow_whole_screen };
    var pc = supervisor.ChildSpec.worker(policy.PolicyServer, pargs);
    pc.id = "policy";
    pc.restart = .permanent;
    try children.append(a, pc);

    const bargs = try a.create(backend.BackendServer.Args);
    bargs.* = .{};
    var bc = supervisor.ChildSpec.worker(backend.BackendServer, bargs);
    bc.id = "backend";
    bc.restart = .permanent;
    try children.append(a, bc);

    const cargs = try a.create(control.ControlServer.Args);
    cargs.* = .{ .path = socket_path };
    var cc = supervisor.ChildSpec.worker(control.ControlServer, cargs);
    cc.id = "control";
    cc.restart = .permanent;
    try children.append(a, cc);

    return .{
        .name = "computer_use",
        .description = "Independent macOS computer-use MCP tool (Zig on otpz)",
        .version = "0.1.0",
        .start_type = .permanent,
        .spec = .{
            .strategy = .one_for_one,
            .max_restarts = 5,
            .max_seconds = 5,
            .children = try children.toOwnedSlice(a),
        },
    };
}
