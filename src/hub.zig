//! Orchestrates a tool call: policy gate (and activity log) -> backend ->
//! finish. Safe to call from the stdio loop or HTTP connection threads.
const std = @import("std");
const otp = @import("otpz");
const policy = @import("policy.zig");
const backend = @import("backend.zig");
const tools = @import("tools.zig");
const ju = @import("jsonutil.zig");
const Allocator = std.mem.Allocator;

pub const ToolResult = struct {
    text: []const u8,
    is_error: bool = false,
    image_b64: []const u8 = "",
    image_mime: []const u8 = "image/jpeg",
    denied: bool = false,
};

fn emptyResult(a: Allocator, comptime fmt: []const u8, args: anytype) ToolResult {
    return .{ .text = std.fmt.allocPrint(a, fmt, args) catch "computer-use error", .is_error = true };
}

pub fn callTool(node: *otp.Node, a: Allocator, conn: u64, tool_name: []const u8, args_json: []const u8) ToolResult {
    const tool = tools.Tool.parse(tool_name) orelse return emptyResult(a, "Unknown tool: {s}", .{tool_name});

    var whole_screen = false;
    var summary: []const u8 = "";
    {
        var arena_state = std.heap.ArenaAllocator.init(a);
        defer arena_state.deinit();
        const aa = arena_state.allocator();
        if (std.mem.trim(u8, args_json, " \t\r\n").len > 0) {
            const v = std.json.parseFromSliceLeaky(std.json.Value, aa, args_json, .{}) catch std.json.Value.null;
            const args = tools.Args.of(v);
            whole_screen = args.boolean("whole_screen") orelse false;
            summary = if (std.mem.eql(u8, std.mem.trim(u8, args_json, " \t\r\n"), "{}")) "" else args_json;
        }
    }
    if (tool == .activate) whole_screen = true;

    const policy_pid = node.whereis("cu_policy") orelse return emptyResult(a, "computer-use policy server is not running", .{});
    const backend_pid = node.whereis("cu_backend") orelse return emptyResult(a, "computer-use backend server is not running", .{});

    const begin_req: policy.PolicyServer.Request = .{ .begin = .{ .tool = tool_name, .whole_screen = whole_screen, .summary = summary } };
    const begin_rep = policy.PolicySrv.call(node, policy_pid, begin_req, 5000) catch |e|
        return emptyResult(a, "computer-use policy unavailable: {s}", .{@errorName(e)});
    defer otp.edf.deinit(policy.PolicyServer.Reply, node.alloc, begin_rep);
    const started = switch (begin_rep) {
        .begin_result => |br| blk: {
            if (br.denied.len > 0) {
                return .{ .text = a.dupe(u8, br.denied) catch br.denied, .is_error = true, .denied = true };
            }
            break :blk br.started;
        },
        else => 0,
    };

    const call_req: backend.BackendServer.Request = .{ .call = .{ .conn = conn, .tool = tool_name, .args_json = args_json } };
    const rep = backend.BackendSrv.call(node, backend_pid, call_req, 120_000) catch |e| {
        const msg = std.fmt.allocPrint(a, "computer-use backend failed: {s}", .{@errorName(e)}) catch "computer-use backend failed";
        finish(node, policy_pid, started, false, msg);
        return .{ .text = msg, .is_error = true };
    };
    defer otp.edf.deinit(backend.BackendServer.Reply, node.alloc, rep);
    switch (rep) {
        .result => |r| {
            const text = a.dupe(u8, r.text) catch r.text;
            const img = if (r.image_b64.len > 0) (a.dupe(u8, r.image_b64) catch r.image_b64) else "";
            finish(node, policy_pid, started, !r.is_error, text);
            return .{
                .text = text,
                .is_error = r.is_error,
                .image_b64 = img,
                .image_mime = if (r.image_mime.len > 0) r.image_mime else "image/jpeg",
            };
        },
        else => {
            finish(node, policy_pid, started, false, "backend returned no result");
            return .{ .text = "computer-use backend returned no result", .is_error = true };
        },
    }
}

fn finish(node: *otp.Node, policy_pid: otp.Pid, seq: u64, ok: bool, detail: []const u8) void {
    if (seq == 0) return;
    const req: policy.PolicyServer.Request = .{ .finish = .{ .seq = seq, .ok = ok, .detail = detail } };
    if (policy.PolicySrv.call(node, policy_pid, req, 5000)) |rep| {
        otp.edf.deinit(policy.PolicyServer.Reply, node.alloc, rep);
    } else |_| {}
}
