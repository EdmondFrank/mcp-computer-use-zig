//! Where a call goes: one app by default (never this tool itself), or the
//! whole screen only when the call asks and the user allows it.
const std = @import("std");

pub const Ask = struct {
    whole_screen: bool = false,
    allowed: bool = false,
    pid: ?i32 = null,
    last: ?i32 = null,
    self: i32,
};

pub const Route = union(enum) {
    whole_screen,
    app: i32,
    refused: []const u8,
};

pub fn route(a: Ask) Route {
    if (a.whole_screen) {
        if (!a.allowed) return .{ .refused = "The whole screen is off in computer-use: work inside one app (leave out whole_screen), or ask the user to turn it on." };
        return .whole_screen;
    }
    const pid = a.pid orelse a.last orelse return .{ .refused = "Which app? Pass app or pid, or read one first with get_ui_tree (see list_apps)." };
    if (pid == a.self) return .{ .refused = "That is computer-use itself: agents can't act on it." };
    return .{ .app = pid };
}

pub fn visiblePoint(el: [4]f64, window: [4]f64) ?[2]f64 {
    const left = @max(el[0], window[0]);
    const top = @max(el[1], window[1]);
    const right = @min(el[0] + el[2], window[0] + window[2]);
    const bottom = @min(el[1] + el[3], window[1] + window[3]);
    if (right <= left or bottom <= top) return null;
    return .{ (left + right) / 2, (top + bottom) / 2 };
}

test "a long element's point stays inside its window" {
    const window = [4]f64{ 128, 61, 586, 488 };
    try std.testing.expectEqual(@as(?[2]f64, .{ 421, 305 }), visiblePoint(.{ 128, 61, 586, 3000 }, window));
    try std.testing.expectEqual(@as(?[2]f64, .{ 150, 80 }), visiblePoint(.{ 140, 70, 20, 20 }, window));
    try std.testing.expectEqual(@as(?[2]f64, null), visiblePoint(.{ 128, 900, 586, 40 }, window));
}

test "a call goes into the app it names, else the last one read" {
    try std.testing.expectEqual(Route{ .app = 7 }, route(.{ .pid = 7, .last = 9, .self = 1 }));
    try std.testing.expectEqual(Route{ .app = 9 }, route(.{ .last = 9, .self = 1 }));
    try std.testing.expect(route(.{ .self = 1 }) == .refused);
    try std.testing.expect(route(.{ .pid = 1, .self = 1 }) == .refused);
    try std.testing.expect(route(.{ .whole_screen = true, .pid = 7, .self = 1 }) == .refused);
    try std.testing.expect(route(.{ .whole_screen = true, .allowed = true, .self = 1 }) == .whole_screen);
    try std.testing.expectEqual(Route{ .app = 7 }, route(.{ .allowed = true, .pid = 7, .self = 1 }));
}
