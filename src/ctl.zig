//! `mcp-computer-use ctl <command>`: talk to the control socket.
const std = @import("std");
const sockpath = @import("sockpath.zig");
const Allocator = std.mem.Allocator;

fn readSome(io: std.Io, stream: std.Io.net.Stream, buf: []u8) !usize {
    var iov = [_][]u8{buf};
    const op = try io.operate(.{ .net_read = .{ .socket_handle = stream.socket.handle, .data = iov[0..] } });
    const res = try op.net_read;
    return res.data_len;
}

pub fn run(alloc: Allocator, io: std.Io, environ_map: *const std.process.Environ.Map, args: []const [:0]const u8) !u8 {
    const out_file = std.Io.File.stdout();
    const err_file = std.Io.File.stderr();
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const a = arena.allocator();
    var cmd: std.ArrayList(u8) = .empty;
    if (args.len == 0) {
        try cmd.appendSlice(a, "status");
    } else {
        for (args, 0..) |arg, i| {
            if (i > 0) try cmd.append(a, ' ');
            try cmd.appendSlice(a, std.mem.trim(u8, arg, " \t"));
        }
    }
    const path = sockpath.resolve(a, environ_map);
    const ua = std.Io.net.UnixAddress.init(path) catch {
        try err_file.writeStreamingAll(io, "mcp-computer-use ctl: control socket path is too long\n");
        return 1;
    };
    const stream = ua.connect(io) catch {
        const msg = try std.fmt.allocPrint(a, "mcp-computer-use ctl: no control socket at {s} (is mcp-computer-use running?)\n", .{path});
        try err_file.writeStreamingAll(io, msg);
        return 1;
    };
    defer stream.close(io);
    var wbuf: [1024]u8 = undefined;
    var w = stream.writer(io, &wbuf);
    try w.interface.writeAll(cmd.items);
    try w.interface.writeAll("\n");
    try w.interface.flush();
    var buf: [8192]u8 = undefined;
    while (true) {
        const n = readSome(io, stream, buf[0..]) catch break;
        if (n == 0) break;
        try out_file.writeStreamingAll(io, buf[0..n]);
    }
    return 0;
}
