//! stdio transport: newline-delimited JSON-RPC on stdin/stdout.
const std = @import("std");
const otp = @import("otpz");
const mcp = @import("mcp.zig");
const Allocator = std.mem.Allocator;

pub fn run(alloc: Allocator, io: std.Io, node: *otp.Node) !void {
    const stdin = std.Io.File.stdin();
    const stdout = std.Io.File.stdout();
    var arena_state = std.heap.ArenaAllocator.init(alloc);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const ctx: mcp.Context = .{ .node = node, .conn = 1 };

    var buf: [8192]u8 = undefined;
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(alloc);
    while (true) {
        const n = stdin.readStreaming(io, &[_][]u8{buf[0..]}) catch break;
        if (n == 0) break;
        for (buf[0..n]) |ch| {
            if (ch == '\n') {
                const trimmed = std.mem.trim(u8, line.items, " \r\t");
                if (trimmed.len > 0) {
                    _ = arena_state.reset(.retain_capacity);
                    const resp = mcp.handlePayload(a, ctx, trimmed) catch |err| blk: {
                        node.log.debug("mcp payload error: {s}", .{@errorName(err)});
                        break :blk null;
                    };
                    if (resp) |r| {
                        stdout.writeStreamingAll(io, r) catch {};
                        stdout.writeStreamingAll(io, "\n") catch {};
                    }
                }
                line.clearRetainingCapacity();
            } else {
                if (line.items.len > 32 * 1024 * 1024) {
                    line.clearRetainingCapacity();
                    continue;
                }
                line.append(alloc, ch) catch return error.OutOfMemory;
            }
        }
    }
}
