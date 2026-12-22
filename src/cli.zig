//! CLI arguments for the MCP server process.
const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Transport = enum { stdio, http };

pub const Config = struct {
    arena: std.heap.ArenaAllocator,
    transport: Transport = .stdio,
    host: []const u8 = "127.0.0.1",
    port: u16 = 9898,
    allow_input: bool = false,
    allow_whole_screen: bool = false,
    socket_path: ?[]const u8 = null,
    show_help: bool = false,
    show_version: bool = false,

    pub fn deinit(self: *Config) void {
        self.arena.deinit();
    }
    pub fn allocator(self: *Config) Allocator {
        return self.arena.allocator();
    }
};

pub const ParseError = error{ UnknownOption, MissingValue, InvalidPort, InvalidTransport, OutOfMemory };

pub fn helpText() []const u8 {
    return
        \\Usage: mcp-computer-use [OPTIONS]
        \\       mcp-computer-use ctl <status|stop|resume|allow input|off input|allow screen|off screen|log clear>
        \\
        \\Independent macOS computer-use MCP server (Zig on otpz).
        \\
        \\Options:
        \\  --transport stdio|streamable-http   Transport (default stdio)
        \\  --host TEXT                         HTTP bind host (default 127.0.0.1)
        \\  --port INTEGER                      HTTP port (default 9898)
        \\  --socket PATH                       Control socket path [env: MCP_CUA_SOCKET]
        \\  --allow-input                       Start with input allowed (human launch flag)
        \\  --allow-whole-screen                Start with whole screen allowed (human launch flag)
        \\  --version                           Show version
        \\  -h, --help                          Show this help
        \\
    ;
}

pub fn parseArgs(backing: Allocator, raw: []const [:0]const u8, environ_map: *const std.process.Environ.Map) ParseError!Config {
    var arena = std.heap.ArenaAllocator.init(backing);
    errdefer arena.deinit();
    const a = arena.allocator();
    var cfg: Config = .{ .arena = undefined };
    if (environ_map.get("MCP_CUA_SOCKET")) |v| if (v.len > 0) {
        cfg.socket_path = try a.dupe(u8, v);
    };
    var i: usize = 1;
    while (i < raw.len) : (i += 1) {
        const arg: []const u8 = raw[i];
        var name = arg;
        var inline_val: ?[]const u8 = null;
        if (std.mem.startsWith(u8, arg, "--")) {
            if (std.mem.indexOfScalar(u8, arg, '=')) |eq| {
                name = arg[0..eq];
                inline_val = arg[eq + 1 ..];
            }
        }
        const eq = std.mem.eql;
        if (eq(u8, name, "-h") or eq(u8, name, "--help")) {
            cfg.show_help = true;
        } else if (eq(u8, name, "--version")) {
            cfg.show_version = true;
        } else if (eq(u8, name, "--allow-input")) {
            cfg.allow_input = true;
        } else if (eq(u8, name, "--allow-whole-screen")) {
            cfg.allow_whole_screen = true;
        } else if (eq(u8, name, "--transport")) {
            const v = inline_val orelse blk: {
                if (i + 1 >= raw.len) return error.MissingValue;
                i += 1;
                break :blk @as([]const u8, raw[i]);
            };
            if (eq(u8, v, "stdio")) cfg.transport = .stdio else if (eq(u8, v, "streamable-http") or eq(u8, v, "streamable_http") or eq(u8, v, "http")) cfg.transport = .http else return error.InvalidTransport;
        } else if (eq(u8, name, "--host")) {
            const v = inline_val orelse blk: {
                if (i + 1 >= raw.len) return error.MissingValue;
                i += 1;
                break :blk @as([]const u8, raw[i]);
            };
            cfg.host = try a.dupe(u8, v);
        } else if (eq(u8, name, "--port")) {
            const v = inline_val orelse blk: {
                if (i + 1 >= raw.len) return error.MissingValue;
                i += 1;
                break :blk @as([]const u8, raw[i]);
            };
            cfg.port = std.fmt.parseInt(u16, v, 10) catch return error.InvalidPort;
        } else if (eq(u8, name, "--socket")) {
            const v = inline_val orelse blk: {
                if (i + 1 >= raw.len) return error.MissingValue;
                i += 1;
                break :blk @as([]const u8, raw[i]);
            };
            cfg.socket_path = try a.dupe(u8, v);
        } else return error.UnknownOption;
    }
    cfg.arena = arena;
    return cfg;
}

test "parse transport and flags" {
    const raw = [_][:0]const u8{ "mcp-computer-use", "--allow-input", "--port", "9000" };
    var env_map = std.process.Environ.Map.init(std.testing.allocator);
    defer env_map.deinit();
    var cfg = try parseArgs(std.testing.allocator, &raw, &env_map);
    defer cfg.deinit();
    try std.testing.expect(cfg.allow_input);
    try std.testing.expectEqual(@as(u16, 9000), cfg.port);
    try std.testing.expectEqual(Transport.stdio, cfg.transport);
}
