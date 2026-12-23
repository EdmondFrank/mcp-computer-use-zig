//! The 15 MCP tools: names, descriptions, JSON schemas, argument parsing.
const std = @import("std");

pub const Kind = enum { observe, act };

pub const Tool = enum {
    list_apps,
    get_ui_tree,
    screenshot,
    click,
    type_text,
    press_key,
    scroll,
    move_mouse,
    set_value,
    open_app,
    focus,
    scroll_to,
    get_attribute,
    wait,
    activate,

    pub fn kind(t: Tool) Kind {
        return switch (t) {
            .list_apps, .get_ui_tree, .screenshot, .get_attribute, .wait => .observe,
            else => .act,
        };
    }

    pub fn parse(name: []const u8) ?Tool {
        return std.meta.stringToEnum(Tool, name);
    }

    pub fn description(t: Tool) []const u8 {
        return switch (t) {
            .list_apps => "List running macOS apps with windows (name, bundle id, pid, frontmost).",
            .get_ui_tree => "Read the app's accessibility tree: one line per element with refs [12] (valid until the next get_ui_tree). selector filters returned lines locally; compact=true (default) omits indentation to save tokens.",
            .screenshot => "Capture an app window as JPEG (occlusion-proof) and return it as an image plus saved_to and a pixel→point mapping. selector captures that element's region; ocr=true returns local Vision OCR text instead of an image; auto_ocr=true adds OCR text alongside the image.",
            .click => "Click in the app: target selector (resolved locally), ref (from get_ui_tree), or x,y. count=2 double-clicks. Verify with get_ui_tree or screenshot; coordinate clicks need the app frontmost.",
            .type_text => "Type text: into the focused element, or the element selected by ref/selector. clear=true selects all (cmd+a) and replaces existing text.",
            .press_key => "Press a key combo, e.g. cmd+s, shift+tab, enter, escape. \"cmd\" and \"Command\" are equivalent.",
            .scroll => "Scroll: target selector + direction (up/down/left/right) + amount (lines), or ref, or x,y with dx/dy (positive = down/right).",
            .move_mouse => "Move/hover the mouse: target selector (element center) or x,y. The user's pointer stays put unless whole_screen.",
            .set_value => "Set an element's value via accessibility (e.g. a text field's text), exact and without typing. Requires a ref from get_ui_tree.",
            .open_app => "Open an app by name (behind other windows by default). whole_screen=true (when allowed) brings it forward.",
            .focus => "Focus an element: alias for click with a selector. Verify with get_ui_tree.",
            .scroll_to => "Bring a selector into view: reports whether it is visible in the app's window and, if not, scrolls toward it. check_only=true only checks.",
            .get_attribute => "Read an attribute of the first element matching selector: role, title, desc, value, text, ref, frame, position, x, y, width, height, disabled, focused, selected.",
            .wait => "Wait for a selector to appear (polls the tree, timeout default 10000 ms) or sleep milliseconds.",
            .activate => "Bring an app to the foreground (requires whole-screen permission). Use before coordinate clicks; open_app with whole_screen also activates.",
        };
    }

    pub fn schema(t: Tool) []const u8 {
        return switch (t) {
            .list_apps => "{\"type\":\"object\",\"properties\":{}}",
            .get_ui_tree => "{\"type\":\"object\",\"properties\":{\"app\":{\"type\":\"string\",\"description\":\"Application name\"},\"pid\":{\"type\":\"integer\",\"description\":\"Process ID (alternative to app)\"},\"max_nodes\":{\"type\":\"integer\",\"description\":\"Max AX nodes to read (default 200)\"},\"selector\":{\"type\":\"string\",\"description\":\"Filter returned lines locally with a selector\"},\"compact\":{\"type\":\"boolean\",\"description\":\"Omit indentation to save tokens (default true)\"}}}",
            .screenshot => "{\"type\":\"object\",\"properties\":{\"app\":{\"type\":\"string\",\"description\":\"Application name\"},\"pid\":{\"type\":\"integer\",\"description\":\"Process ID (alternative to app)\"},\"output\":{\"type\":\"string\",\"description\":\"File path to save the image (default: temp file)\"},\"ocr\":{\"type\":\"boolean\",\"description\":\"Run local macOS Vision OCR on the saved image; returns OCR text and saved_to path\"},\"auto_ocr\":{\"type\":\"boolean\",\"description\":\"Also append local Vision OCR text while still returning the image\"},\"selector\":{\"type\":\"string\",\"description\":\"selector resolved locally; captures that element's frame region\"},\"whole_screen\":{\"type\":\"boolean\",\"description\":\"Capture the display\"},\"x\":{\"type\":\"number\",\"description\":\"Region x (screen points)\"},\"y\":{\"type\":\"number\",\"description\":\"Region y (screen points)\"},\"width\":{\"type\":\"number\",\"description\":\"Region width (screen points)\"},\"height\":{\"type\":\"number\",\"description\":\"Region height (screen points)\"},\"max_size\":{\"type\":\"integer\",\"description\":\"Max image dimension in px\"}}}",
            .click => "{\"type\":\"object\",\"properties\":{\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"},\"ref\":{\"type\":\"integer\",\"description\":\"Element ref from get_ui_tree\"},\"selector\":{\"type\":\"string\",\"description\":\"selector resolved locally, e.g. button[title=\\\"Send\\\"]\"},\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"},\"button\":{\"type\":\"string\",\"enum\":[\"left\",\"right\"]},\"count\":{\"type\":\"integer\",\"minimum\":1,\"maximum\":3},\"whole_screen\":{\"type\":\"boolean\"}}}",
            .type_text => "{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"},\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"},\"ref\":{\"type\":\"integer\"},\"selector\":{\"type\":\"string\"},\"clear\":{\"type\":\"boolean\"},\"whole_screen\":{\"type\":\"boolean\"}},\"required\":[\"text\"]}",
            .press_key => "{\"type\":\"object\",\"properties\":{\"keys\":{\"type\":\"string\",\"description\":\"Key combination, e.g. cmd+s\"},\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"},\"whole_screen\":{\"type\":\"boolean\"}},\"required\":[\"keys\"]}",
            .scroll => "{\"type\":\"object\",\"properties\":{\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"},\"ref\":{\"type\":\"integer\"},\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"},\"dx\":{\"type\":\"number\"},\"dy\":{\"type\":\"number\"},\"selector\":{\"type\":\"string\"},\"direction\":{\"type\":\"string\"},\"amount\":{\"type\":\"integer\"},\"whole_screen\":{\"type\":\"boolean\"}}}",
            .move_mouse => "{\"type\":\"object\",\"properties\":{\"x\":{\"type\":\"number\"},\"y\":{\"type\":\"number\"},\"selector\":{\"type\":\"string\"},\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"},\"whole_screen\":{\"type\":\"boolean\"}}}",
            .set_value => "{\"type\":\"object\",\"properties\":{\"ref\":{\"type\":\"integer\"},\"value\":{\"type\":\"string\"}},\"required\":[\"ref\",\"value\"]}",
            .open_app => "{\"type\":\"object\",\"properties\":{\"name\":{\"type\":\"string\"},\"whole_screen\":{\"type\":\"boolean\"}},\"required\":[\"name\"]}",
            .focus => "{\"type\":\"object\",\"properties\":{\"selector\":{\"type\":\"string\"},\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"}},\"required\":[\"selector\"]}",
            .scroll_to => "{\"type\":\"object\",\"properties\":{\"selector\":{\"type\":\"string\"},\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"},\"amount\":{\"type\":\"integer\",\"description\":\"Scroll lines when bringing it into view (default: computed from the distance)\"},\"check_only\":{\"type\":\"boolean\",\"description\":\"Only report whether it is visible; do not scroll\"}},\"required\":[\"selector\"]}",
            .get_attribute => "{\"type\":\"object\",\"properties\":{\"selector\":{\"type\":\"string\"},\"attribute\":{\"type\":\"string\"},\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"}},\"required\":[\"selector\",\"attribute\"]}",
            .wait => "{\"type\":\"object\",\"properties\":{\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"},\"selector\":{\"type\":\"string\"},\"timeout\":{\"type\":\"integer\"},\"milliseconds\":{\"type\":\"integer\"}}}",
            .activate => "{\"type\":\"object\",\"properties\":{\"app\":{\"type\":\"string\"},\"pid\":{\"type\":\"integer\"}}}",
        };
    }
};

pub fn writeList(w: *std.Io.Writer) !void {
    try w.writeAll("{\"tools\":[");
    inline for (comptime std.enums.values(Tool), 0..) |t, i| {
        if (i > 0) try w.writeByte(',');
        try w.print("{{\"name\":\"{s}\",\"description\":", .{@tagName(t)});
        try std.json.Stringify.encodeJsonString(t.description(), .{}, w);
        try w.print(",\"inputSchema\":{s}", .{t.schema()});
        try w.print(",\"annotations\":{{\"readOnlyHint\":{}}}}}", .{t.kind() == .observe});
    }
    try w.writeAll("]}");
}

/// Arguments, read leniently from a JSON object.
pub const Args = struct {
    obj: ?std.json.ObjectMap,

    pub fn of(v: ?std.json.Value) Args {
        if (v) |val| if (val == .object) return .{ .obj = val.object };
        return .{ .obj = null };
    }

    pub fn number(a: Args, key: []const u8) ?f64 {
        const v = (a.obj orelse return null).get(key) orelse return null;
        return switch (v) {
            .integer => |i| @floatFromInt(i),
            .float => |f| f,
            .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
            else => null,
        };
    }

    pub fn int(a: Args, key: []const u8) ?i64 {
        const n = a.number(key) orelse return null;
        if (!std.math.isFinite(n) or @abs(n) > 1e15) return null;
        return @intFromFloat(n);
    }

    pub fn string(a: Args, key: []const u8) ?[]const u8 {
        const v = (a.obj orelse return null).get(key) orelse return null;
        return if (v == .string) v.string else null;
    }

    pub fn boolean(a: Args, key: []const u8) ?bool {
        const v = (a.obj orelse return null).get(key) orelse return null;
        return if (v == .bool) v.bool else null;
    }

    pub fn point(a: Args) ?[2]f64 {
        return .{ a.number("x") orelse return null, a.number("y") orelse return null };
    }
};

test "every schema is JSON, and the list parses" {
    const gpa = std.testing.allocator;
    var aw: std.Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try writeList(&aw.writer);
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, aw.written(), .{});
    defer parsed.deinit();
    const list_tools = parsed.value.object.get("tools").?.array.items;
    try std.testing.expectEqual(std.enums.values(Tool).len, list_tools.len);
    for (list_tools) |t| {
        try std.testing.expect(Tool.parse(t.object.get("name").?.string) != null);
        try std.testing.expectEqualStrings("object", t.object.get("inputSchema").?.object.get("type").?.string);
    }
}

test "arguments read leniently" {
    const gpa = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, "{\"x\":10,\"y\":2.5,\"ref\":\"no\",\"text\":\"hi\"}", .{});
    defer parsed.deinit();
    const a = Args.of(parsed.value);
    try std.testing.expectEqual(@as(?[2]f64, .{ 10, 2.5 }), a.point());
    try std.testing.expectEqual(@as(?i64, null), a.int("ref"));
    try std.testing.expectEqualStrings("hi", a.string("text").?);
    try std.testing.expectEqual(@as(?bool, null), a.boolean("text"));
    try std.testing.expectEqual(@as(?[]const u8, null), Args.of(null).string("text"));
}
