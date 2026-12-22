//! Control socket server: Unix domain socket (0600) for `mcp-computer-use ctl`.
//! Listen socket is owned by an otpz gen_server; accept loop runs on its own
//! OS thread.
const std = @import("std");
const otp = @import("otpz");
const gen_server = otp.gen_server;
const policy = @import("policy.zig");
const Allocator = std.mem.Allocator;

extern "c" fn chmod(path: [*:0]const u8, mode: c_uint) c_int;

pub const ControlServer = struct {
    pub const State = struct {
        alloc: Allocator,
        io: std.Io,
        node: *otp.Node,
        path: []const u8,
        srv: *std.Io.net.Server,
        running: *std.atomic.Value(bool),
        thread: ?std.Thread = null,
    };

    pub const Args = struct { path: []const u8 };

    pub fn init_ctx(alloc: Allocator, ctx: *gen_server.Context, args: Args) !State {
        const io = ctx.io();
        if (std.fs.path.dirname(args.path)) |parent| {
            if (parent.len > 0) std.Io.Dir.cwd().createDirPath(io, parent) catch {};
        }
        std.Io.Dir.cwd().deleteFile(io, args.path) catch {};
        const ua = try std.Io.net.UnixAddress.init(args.path);
        const srv = try alloc.create(std.Io.net.Server);
        errdefer alloc.destroy(srv);
        srv.* = try ua.listen(io, .{});
        const running = try alloc.create(std.atomic.Value(bool));
        errdefer alloc.destroy(running);
        running.* = std.atomic.Value(bool).init(true);
        if (alloc.alloc(u8, args.path.len + 1)) |zbuf| {
            defer alloc.free(zbuf);
            @memcpy(zbuf[0..args.path.len], args.path);
            zbuf[args.path.len] = 0;
            _ = chmod(@ptrCast(zbuf.ptr), 0o600);
        } else |_| {}
        const path_copy = try alloc.dupe(u8, args.path);
        try ctx.node.registerName(ctx.selfPid(), "cu_control");
        var st: State = .{
            .alloc = alloc,
            .io = io,
            .node = ctx.node,
            .path = path_copy,
            .srv = srv,
            .running = running,
        };
        st.thread = try std.Thread.spawn(.{ .stack_size = 512 * 1024 }, acceptLoop, .{ io, ctx.node, srv, running });
        return st;
    }

    pub const Request = void;
    pub const Reply = void;

    pub fn handle_call(state: *State, ctx: *gen_server.Context, from: otp.Pid, ref: otp.Ref, req: Request) !gen_server.CallAction(Reply) {
        _ = state;
        _ = ctx;
        _ = from;
        _ = ref;
        _ = req;
        return .{ .reply = {} };
    }

    pub fn terminate(state: *State, reason: otp.ExitReason) void {
        _ = reason;
        state.running.store(false, .release);
        state.srv.deinit(state.io);
        std.Io.Dir.cwd().deleteFile(state.io, state.path) catch {};
    }

    pub fn deinit(state: *State, alloc: Allocator) void {
        alloc.free(state.path);
        alloc.destroy(state.srv);
        alloc.destroy(state.running);
    }
};

pub const ControlSrv = gen_server.Server(ControlServer);

fn readSome(io: std.Io, stream: std.Io.net.Stream, buf: []u8) !usize {
    var iov = [_][]u8{buf};
    const op = try io.operate(.{ .net_read = .{ .socket_handle = stream.socket.handle, .data = iov[0..] } });
    const res = try op.net_read;
    return res.data_len;
}

fn writeAll(io: std.Io, stream: std.Io.net.Stream, data: []const u8) !void {
    var wbuf: [4096]u8 = undefined;
    var w = stream.writer(io, &wbuf);
    try w.interface.writeAll(data);
    try w.interface.flush();
}

fn acceptLoop(io: std.Io, node: *otp.Node, srv: *std.Io.net.Server, running: *std.atomic.Value(bool)) void {
    while (running.load(.acquire)) {
        const stream = srv.accept(io) catch |err| switch (err) {
            error.SocketNotListening, error.Canceled => break,
            else => continue,
        };
        handleConn(io, node, stream) catch {};
        stream.close(io);
    }
}

const reply_help =
    \\commands: status | stop | resume | allow input | off input | allow screen | off screen | allow all | off all | log clear
    \\
;

fn handleConn(io: std.Io, node: *otp.Node, stream: std.Io.net.Stream) !void {
    var buf: [2048]u8 = undefined;
    const n = readSome(io, stream, buf[0..]) catch return;
    if (n == 0) return;
    const line = std.mem.trim(u8, buf[0..n], " \t\r\n");
    if (line.len == 0) return;
    const policy_pid = node.whereis("cu_policy") orelse {
        try writeAll(io, stream, "{\"error\":\"policy server not running\"}\n");
        return;
    };
    const eq = std.mem.eql;
    var out: []const u8 = reply_help;
    var owned = false;
    if (eq(u8, line, "status")) {
        out = try statusCall(node, policy_pid, .{ .status_json = {} });
        owned = true;
    } else if (eq(u8, line, "stop")) {
        out = try statusCall(node, policy_pid, .{ .stop = {} });
        owned = true;
    } else if (eq(u8, line, "resume")) {
        out = try statusCall(node, policy_pid, .{ .@"resume" = {} });
        owned = true;
    } else if (eq(u8, line, "allow input") or eq(u8, line, "on input")) {
        out = try statusCall(node, policy_pid, .{ .input = true });
        owned = true;
    } else if (eq(u8, line, "off input")) {
        out = try statusCall(node, policy_pid, .{ .input = false });
        owned = true;
    } else if (eq(u8, line, "allow screen") or eq(u8, line, "on screen")) {
        out = try statusCall(node, policy_pid, .{ .screen = true });
        owned = true;
    } else if (eq(u8, line, "off screen")) {
        out = try statusCall(node, policy_pid, .{ .screen = false });
        owned = true;
    } else if (eq(u8, line, "allow all")) {
        _ = try statusCall(node, policy_pid, .{ .input = true });
        out = try statusCall(node, policy_pid, .{ .screen = true });
        owned = true;
    } else if (eq(u8, line, "off all")) {
        _ = try statusCall(node, policy_pid, .{ .input = false });
        out = try statusCall(node, policy_pid, .{ .screen = false });
        owned = true;
    } else if (eq(u8, line, "log clear")) {
        out = try statusCall(node, policy_pid, .{ .log_clear = {} });
        owned = true;
    } else {
        out = try std.fmt.allocPrint(node.alloc, "{{\"error\":\"unknown command\"}}\n", .{});
        owned = true;
    }
    defer if (owned) node.alloc.free(out);
    try writeAll(io, stream, out);
    try writeAll(io, stream, "\n");
}

fn statusCall(node: *otp.Node, pid: otp.Pid, req: policy.PolicyServer.Request) ![]const u8 {
    const rep = try policy.PolicySrv.call(node, pid, req, 2000);
    defer otp.edf.deinit(policy.PolicyServer.Reply, node.alloc, rep);
    return switch (rep) {
        .status => |s| try node.alloc.dupe(u8, s),
        else => try node.alloc.dupe(u8, "{}"),
    };
}
