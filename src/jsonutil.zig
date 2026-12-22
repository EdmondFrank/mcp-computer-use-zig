//! Small JSON helpers shared by the MCP front end and backend.
const std = @import("std");
const Allocator = std.mem.Allocator;
pub const Value = std.json.Value;
pub const ObjectMap = std.json.ObjectMap;

pub fn stringifyAlloc(a: Allocator, v: anytype) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var s: std.json.Stringify = .{ .writer = &out.writer };
    try s.write(v);
    return a.dupe(u8, out.written());
}

pub fn quoteAlloc(a: Allocator, s: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try std.json.Stringify.encodeJsonString(s, .{}, &out.writer);
    return a.dupe(u8, out.written());
}

pub fn parseLeaky(a: Allocator, body: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, body, .{});
}

pub fn newArray(a: Allocator) std.json.Array {
    return std.json.Array.init(a);
}

pub fn putStr(a: Allocator, obj: *ObjectMap, key: []const u8, val: []const u8) !void {
    try obj.put(a, key, .{ .string = val });
}

pub fn putValue(a: Allocator, obj: *ObjectMap, key: []const u8, val: Value) !void {
    try obj.put(a, key, val);
}

pub fn putBool(a: Allocator, obj: *ObjectMap, key: []const u8, val: bool) !void {
    try obj.put(a, key, .{ .bool = val });
}

pub fn putInt(a: Allocator, obj: *ObjectMap, key: []const u8, val: i64) !void {
    try obj.put(a, key, .{ .integer = val });
}

pub fn getString(v: Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const f = v.object.get(key) orelse return null;
    return if (f == .string) f.string else null;
}

pub fn getValue(v: Value, key: []const u8) ?Value {
    if (v != .object) return null;
    return v.object.get(key);
}

pub fn asInt(v: Value) ?i64 {
    return switch (v) {
        .integer => |i| i,
        .float => |f| @intFromFloat(f),
        .number_string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        .string => |s| std.fmt.parseInt(i64, s, 10) catch null,
        else => null,
    };
}

pub fn asNumber(v: Value) ?f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

pub fn getInt(v: Value, key: []const u8) ?i64 {
    if (v != .object) return null;
    const f = v.object.get(key) orelse return null;
    return asInt(f);
}

pub fn getNumber(v: Value, key: []const u8) ?f64 {
    if (v != .object) return null;
    const f = v.object.get(key) orelse return null;
    return asNumber(f);
}

pub fn getBool(v: Value, key: []const u8) ?bool {
    if (v != .object) return null;
    const f = v.object.get(key) orelse return null;
    return if (f == .bool) f.bool else null;
}
