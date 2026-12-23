//! The accessibility tree as text for a model: one line per element worth
//! naming, indented by depth, with a ref to act on it.
const std = @import("std");

pub const Node = struct {
    role: []const u8,
    subrole: []const u8 = "",
    title: []const u8 = "",
    description: []const u8 = "",
    value: []const u8 = "",
    help: []const u8 = "",
    identifier: []const u8 = "",
    frame: ?[4]f64 = null,
    enabled: bool = true,
    focused: bool = false,
    selected: bool = false,
};

const actionable = [_][]const u8{
    "Button",      "CheckBox",           "RadioButton", "TextField", "TextArea", "SecureTextField", "ComboBox", "PopUpButton",
    "MenuItem",    "MenuButton",         "MenuBarItem", "Slider",    "Link",     "Tab",             "Cell",     "Row",
    "Incrementor", "DisclosureTriangle", "SearchField", "Window",    "Sheet",    "Dialog",          "Image",    "ColorWell",
};

const plumbing = [_][]const u8{ "Group", "Unknown", "SplitGroup", "ScrollArea", "LayoutArea", "LayoutItem", "Splitter", "Matte", "Column" };

fn bare(role: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, role, "AX")) role[2..] else role;
}

pub const bareRole = bare;

const pressed = [_][]const u8{ "Button", "CheckBox", "RadioButton", "PopUpButton", "MenuButton", "MenuItem", "MenuBarItem", "Link", "DisclosureTriangle", "Incrementor" };

pub fn pressable(role: []const u8) bool {
    return in(bare(role), &pressed);
}

pub fn insideControl(role: []const u8) bool {
    return in(bare(role), &.{ "StaticText", "Image" });
}

fn in(s: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, s, x)) return true;
    return false;
}

pub fn shown(n: Node) bool {
    const r = bare(n.role);
    if (in(r, &actionable)) return true;
    if (n.title.len > 0 or n.description.len > 0) return true;
    if (n.value.len > 0 and !in(r, &plumbing)) return true;
    if (in(r, &plumbing)) return false;
    return !std.mem.eql(u8, r, "StaticText") and !std.mem.eql(u8, r, "Splitter");
}

pub fn writeLine(w: *std.Io.Writer, n: Node, ref: u32, depth: usize) !void {
    return writeLineMode(w, n, ref, depth, false);
}

/// `compact` drops the indentation: selectors and refs still parse the same
/// lines, but a deep tree no longer pays for leading whitespace.
pub fn writeLineMode(w: *std.Io.Writer, n: Node, ref: u32, depth: usize, compact: bool) !void {
    if (!compact) {
        // `@min(depth, 40)` narrows to u6 (Zig 0.17 bounds the result by the
        // comptime operand), so widen back to usize before multiplying.
        const indent: usize = @min(depth, 40);
        try w.splatByteAll(' ', indent * 2);
    }
    try w.print("[{d}] {s}", .{ ref, bare(n.role) });
    if (n.subrole.len > 0 and !std.mem.eql(u8, bare(n.subrole), bare(n.role))) try w.print("/{s}", .{bare(n.subrole)});
    if (n.title.len > 0) try quoted(w, " ", n.title, 120);
    // Unlabeled elements: fall back to AXHelp, then AXIdentifier, so a model
    // can tell one anonymous button from another.
    const label = if (n.description.len > 0)
        n.description
    else if (n.title.len == 0 and n.help.len > 0)
        n.help
    else if (n.title.len == 0)
        n.identifier
    else
        "";
    if (label.len > 0 and !std.mem.eql(u8, label, n.title)) try quoted(w, " desc=", label, 120);
    if (n.value.len > 0 and !std.mem.eql(u8, n.value, n.title)) try quoted(w, " value=", n.value, 200);
    if (n.frame) |f| try w.print(" @{d:.0},{d:.0} {d:.0}x{d:.0}", .{ f[0], f[1], f[2], f[3] });
    if (!n.enabled) try w.writeAll(" disabled");
    if (n.focused) try w.writeAll(" focused");
    if (n.selected) try w.writeAll(" selected");
    try w.writeByte('\n');
}

fn quoted(w: *std.Io.Writer, prefix: []const u8, s: []const u8, max: usize) !void {
    var end = @min(s.len, max);
    while (end < s.len and end > 0 and (s[end] & 0xc0) == 0x80) end -= 1;
    try w.writeAll(prefix);
    try w.writeByte('"');
    for (s[0..end]) |ch| switch (ch) {
        '\n' => try w.writeAll("\\n"),
        '"' => try w.writeAll("\\\""),
        '\r', '\t' => try w.writeByte(' '),
        else => try w.writeByte(ch),
    };
    if (end < s.len) try w.writeAll("…");
    try w.writeByte('"');
}

test "what a press reaches" {
    try std.testing.expect(pressable("AXButton") and pressable("AXLink"));
    try std.testing.expect(!pressable("AXTextArea") and !pressable("AXGroup"));
    try std.testing.expect(insideControl("AXStaticText") and !insideControl("AXTextArea"));
    try std.testing.expectEqualStrings("Button", bareRole("AXButton"));
}

test "compact lines drop indentation and use help as the label" {
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeLineMode(&w, .{ .role = "AXButton", .help = "Close window" }, 7, 3, true);
    try std.testing.expectEqualStrings("[7] Button desc=\"Close window\"\n", w.buffered());
}

test "lines name what can be acted on and skip plumbing" {
    var buf: [512]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try std.testing.expect(!shown(.{ .role = "AXGroup" }));
    try std.testing.expect(shown(.{ .role = "AXGroup", .title = "Sidebar" }));
    try std.testing.expect(shown(.{ .role = "AXButton" }));
    try std.testing.expect(!shown(.{ .role = "AXStaticText" }));
    try std.testing.expect(shown(.{ .role = "AXStaticText", .value = "Hello" }));
    try writeLine(&w, .{ .role = "AXButton", .title = "Save", .description = "Save", .frame = .{ 10, 20.4, 80, 24 }, .enabled = false }, 3, 1);
    try writeLine(&w, .{ .role = "AXTextField", .subrole = "AXSearchField", .value = "a \"b\"\nc", .focused = true }, 4, 0);
    try std.testing.expectEqualStrings(
        \\  [3] Button "Save" @10,20 80x24 disabled
        \\[4] TextField/SearchField value="a \"b\"\nc" focused
        \\
    , w.buffered());
}
