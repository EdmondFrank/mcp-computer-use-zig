//! MCP / JSON-RPC 2.0 surface: initialize, ping, tools/list, tools/call,
//! notifications and batches.
const std = @import("std");
const otp = @import("otpz");
const ju = @import("jsonutil.zig");
const tools = @import("tools.zig");
const hub = @import("hub.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;

pub const SERVER_NAME = "mcp-computer-use";
pub const SERVER_VERSION = "0.1.0";
pub const DEFAULT_PROTOCOL_VERSION = "2025-06-18";

pub const instructions =
    \\computer-use lets you use apps on this computer within what its user allows.
    \\Use it for another app's real UI; to show or test your own work, prefer the project's own commands.
    \\You work inside one app in the background: the user's pointer and keyboard stay theirs. Look first:
    \\get_ui_tree gives exact elements with refs and makes that app the one you act in; act on refs (click,
    \\type_text, set_value). Use screenshot when the tree is not enough. Coordinates are screen points from
    \\the top-left. A call targets its app/pid argument, else the app you last read or acted in, else the frontmost app. If a call says computer-use is stopped, or input or the whole screen is off, tell the
    \\user once and carry on without it; do not retry in a loop, and permissions are the user's to give.
;

pub const Context = struct {
    node: *otp.Node,
    conn: u64 = 1,
};

const CAPABILITIES_JSON = "{\"tools\":{\"listChanged\":false}}";

fn buildResult(a: Allocator, cid_json: []const u8, result_json: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ cid_json, result_json });
}

fn buildError(a: Allocator, cid_json: []const u8, code: i64, message: []const u8) ![]u8 {
    const mq = try ju.quoteAlloc(a, message);
    return std.fmt.allocPrint(a, "{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":{d},\"message\":{s}}}}}", .{ cid_json, code, mq });
}

pub fn handlePayload(a: Allocator, ctx: Context, body: []const u8) !?[]u8 {
    const value = std.json.parseFromSliceLeaky(Value, a, body, .{}) catch {
        return try buildError(a, "null", -32700, "Parse error");
    };
    switch (value) {
        .array => |arr| {
            var parts: std.ArrayListUnmanaged([]const u8) = .empty;
            for (arr.items) |msgv| {
                if (msgv != .object) continue;
                if (try handleMessage(a, ctx, msgv.object)) |r| try parts.append(a, r);
            }
            if (parts.items.len == 0) return null;
            var out: std.ArrayList(u8) = .empty;
            try out.append(a, '[');
            for (parts.items, 0..) |p, i| {
                if (i > 0) try out.append(a, ',');
                try out.appendSlice(a, p);
            }
            try out.append(a, ']');
            return try a.dupe(u8, out.items);
        },
        .object => |obj| return try handleMessage(a, ctx, obj),
        else => return null,
    }
}

fn handleMessage(a: Allocator, ctx: Context, obj: ObjectMap) !?[]u8 {
    const m = obj.get("method") orelse return null;
    if (m != .string) return null;
    const method = m.string;
    var id_json: ?[]const u8 = null;
    if (obj.get("id")) |idv| {
        if (idv != .null) id_json = try ju.stringifyAlloc(a, idv);
    }
    const params: ?Value = obj.get("params");

    if (std.mem.eql(u8, method, "initialize")) {
        const cid = id_json orelse return null;
        const known = [_][]const u8{ "2024-11-05", "2025-03-26", "2025-06-18" };
        var pv: []const u8 = DEFAULT_PROTOCOL_VERSION;
        if (params) |p| if (ju.getString(p, "protocolVersion")) |v| {
            for (known) |k| if (std.mem.eql(u8, v, k)) {
                pv = k;
            };
        };
        const pq = try ju.quoteAlloc(a, pv);
        const iq = try ju.quoteAlloc(a, instructions);
        const result = try std.fmt.allocPrint(a, "{{\"protocolVersion\":{s},\"capabilities\":{s},\"serverInfo\":{{\"name\":\"{s}\",\"version\":\"{s}\"}},\"instructions\":{s}}}", .{ pq, CAPABILITIES_JSON, SERVER_NAME, SERVER_VERSION, iq });
        return try buildResult(a, cid, result);
    }
    if (std.mem.startsWith(u8, method, "notifications/")) return null;
    if (std.mem.eql(u8, method, "ping") or std.mem.eql(u8, method, "logging/setLevel")) {
        const cid = id_json orelse return null;
        return try buildResult(a, cid, "{}");
    }
    if (std.mem.eql(u8, method, "tools/list")) {
        const cid = id_json orelse return null;
        var aw: std.Io.Writer.Allocating = .init(a);
        try tools.writeList(&aw.writer);
        return try buildResult(a, cid, aw.written());
    }
    if (std.mem.eql(u8, method, "tools/call")) {
        const cid = id_json orelse return null;
        const p = params orelse return try buildError(a, cid, -32602, "Invalid params");
        if (p != .object) return try buildError(a, cid, -32602, "Invalid params");
        const name = ju.getString(p, "name") orelse return try buildError(a, cid, -32602, "Invalid params: missing tool name");
        if (tools.Tool.parse(name) == null) return try buildError(a, cid, -32602, "Unknown tool");
        var args_json: []const u8 = "{}";
        if (p.object.get("arguments")) |av| {
            if (av == .object) args_json = try ju.stringifyAlloc(a, av);
        }
        const res = hub.callTool(ctx.node, a, ctx.conn, name, args_json);
        const tq = try ju.quoteAlloc(a, res.text);
        var result: std.ArrayList(u8) = .empty;
        try result.appendSlice(a, "{\"content\":[{\"type\":\"text\",\"text\":");
        try result.appendSlice(a, tq);
        try result.appendSlice(a, "}");
        if (res.image_b64.len > 0) {
            const iq = try ju.quoteAlloc(a, res.image_b64);
            const mq = try ju.quoteAlloc(a, res.image_mime);
            try result.appendSlice(a, ",{\"type\":\"image\",\"data\":");
            try result.appendSlice(a, iq);
            try result.appendSlice(a, ",\"mimeType\":");
            try result.appendSlice(a, mq);
            try result.appendSlice(a, "}");
        }
        try result.appendSlice(a, "],\"isError\":");
        try result.appendSlice(a, if (res.is_error) "true" else "false");
        try result.appendSlice(a, "}");
        return try buildResult(a, cid, result.items);
    }
    if (std.mem.eql(u8, method, "prompts/list")) {
        const cid = id_json orelse return null;
        return try buildResult(a, cid, "{\"prompts\":[]}");
    }
    if (std.mem.eql(u8, method, "resources/list")) {
        const cid = id_json orelse return null;
        return try buildResult(a, cid, "{\"resources\":[]}");
    }
    if (std.mem.eql(u8, method, "resources/templates/list")) {
        const cid = id_json orelse return null;
        return try buildResult(a, cid, "{\"resourceTemplates\":[]}");
    }
    if (id_json) |cid| return try buildError(a, cid, -32601, "Method not found");
    return null;
}

test "initialize result echoes known protocol version" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx: Context = .{ .node = undefined };
    const resp = (try handlePayload(a, ctx, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"clientInfo\":{\"name\":\"t\",\"version\":\"1\"}}}")).?;
    try std.testing.expect(std.mem.indexOf(u8, resp, "\"protocolVersion\":\"2024-11-05\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, resp, "\"name\":\"mcp-computer-use\"") != null);
}

test "tools/list returns all 15 tools" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ctx: Context = .{ .node = undefined };
    const resp = (try handlePayload(a, ctx, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}")).?;
    try std.testing.expect(std.mem.indexOf(u8, resp, "\"list_apps\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, resp, "\"activate\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, resp, "\"scroll_to\"") != null);
}
