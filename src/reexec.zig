//! Re-exec this binary as its own TCC responsible process via
//! `responsibility_spawnattrs_setdisclaim`. Without this, macOS attributes
//! Accessibility / Screen Recording checks to the spawning daemon (e.g. the
//! ExHub BEAM release) instead of mcp-computer-use, even after the user
//! granted permissions to this binary in System Settings.
const std = @import("std");

const DisclaimFn = *const fn (attr: *std.c.posix_spawnattr_t, disclaim: c_int) callconv(.c) void;

fn dupZ(alloc: std.mem.Allocator, s: []const u8) ![:0]u8 {
    const buf = try alloc.allocSentinel(u8, s.len, 0);
    @memcpy(buf, s);
    return buf;
}

fn envZ(alloc: std.mem.Allocator, key: []const u8, value: []const u8) ![:0]u8 {
    const buf = try alloc.allocSentinel(u8, key.len + 1 + value.len, 0);
    @memcpy(buf[0..key.len], key);
    buf[key.len] = '=';
    @memcpy(buf[key.len + 1 ..], value);
    return buf;
}

pub fn run(backing: std.mem.Allocator, environ_map: *const std.process.Environ.Map, argv: []const [:0]const u8) void {
    if (environ_map.get("MCP_CUA_DISCLAIMED") != null) return;

    var arena = std.heap.ArenaAllocator.init(backing);
    defer arena.deinit();
    const alloc = arena.allocator();

    const dbg = environ_map.get("MCP_CUA_DEBUG_REEXEC") != null;
    var path_buf: [4096]u8 = undefined;
    var size: u32 = path_buf.len;
    if (std.c._NSGetExecutablePath(path_buf[0..].ptr, &size) != 0) {
        if (dbg) std.debug.print("reexec: _NSGetExecutablePath failed\n", .{});
        return;
    }
    const exe = std.mem.sliceTo(path_buf[0..], 0);
    if (exe.len == 0) return;
    if (dbg) std.debug.print("reexec: exe={s}\n", .{exe});
    const exe_z = dupZ(alloc, exe) catch return;

    var argv_list: std.ArrayList(?[*:0]const u8) = .empty;
    for (argv) |arg| argv_list.append(alloc, arg.ptr) catch return;
    argv_list.append(alloc, null) catch return;

    var env_list: std.ArrayList(?[*:0]const u8) = .empty;
    var it = environ_map.iterator();
    while (it.next()) |e| {
        if (std.mem.eql(u8, e.key_ptr.*, "MCP_CUA_DISCLAIMED")) continue;
        const kv = envZ(alloc, e.key_ptr.*, e.value_ptr.*) catch return;
        env_list.append(alloc, kv.ptr) catch return;
    }
    const marker = dupZ(alloc, "MCP_CUA_DISCLAIMED=1") catch return;
    env_list.append(alloc, marker.ptr) catch return;
    env_list.append(alloc, null) catch return;

    var attr: std.c.posix_spawnattr_t = undefined;
    if (std.c.posix_spawnattr_init(&attr) != 0) return;
    defer _ = std.c.posix_spawnattr_destroy(&attr);

    const rtld_default: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));
    if (std.c.dlsym(rtld_default, "responsibility_spawnattrs_setdisclaim")) |sym| {
        const f: DisclaimFn = @ptrCast(@alignCast(sym));
        f(&attr, 1);
        if (dbg) std.debug.print("reexec: disclaim set\n", .{});
    } else if (dbg) std.debug.print("reexec: disclaim symbol MISSING\n", .{});

    const sf = std.c.posix_spawnattr_setflags(&attr, .{ .SETEXEC = true });
    if (sf != 0) {
        if (dbg) std.debug.print("reexec: setflags rc={d}\n", .{sf});
        return;
    }

    var pid: std.c.pid_t = undefined;
    const rc = std.c.posix_spawn(
        &pid,
        exe_z.ptr,
        null,
        &attr,
        @ptrCast(argv_list.items.ptr),
        @ptrCast(env_list.items.ptr),
    );
    if (dbg) std.debug.print("reexec: posix_spawn rc={d}\n", .{rc});
}
