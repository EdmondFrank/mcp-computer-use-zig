//! Control socket path: MCP_CUA_SOCKET, else under Application Support.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn resolve(a: Allocator, environ_map: *const std.process.Environ.Map) []const u8 {
    if (environ_map.get("MCP_CUA_SOCKET")) |p| {
        if (p.len > 0) return a.dupe(u8, p) catch p;
    }
    const home = environ_map.get("HOME") orelse "/tmp";
    return std.fmt.allocPrint(a, "{s}/Library/Application Support/mcp-computer-use/ctl.sock", .{home}) catch "/tmp/mcp-computer-use/ctl.sock";
}
