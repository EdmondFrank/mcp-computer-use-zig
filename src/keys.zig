//! Key combos as agents write them ("cmd+shift+t", "enter") and the Mac
//! virtual key codes / CGEvent flags they map to.
const std = @import("std");

pub const Mods = packed struct(u8) {
    cmd: bool = false,
    shift: bool = false,
    alt: bool = false,
    ctrl: bool = false,
    @"fn": bool = false,
    _: u3 = 0,
};

pub const Combo = struct {
    mods: Mods = .{},
    key_buf: [32]u8 = undefined,
    key_len: u8 = 0,

    pub fn key(c: *const Combo) []const u8 {
        return c.key_buf[0..c.key_len];
    }
};

pub const ParseError = error{ Empty, UnknownKey, UnknownModifier };

/// Splits "cmd+shift+t" into modifiers and a key. "+" alone, or last after a
/// modifier as in "cmd++", is the plus key.
pub fn parse(s_in: []const u8) ParseError!Combo {
    const s = std.mem.trim(u8, s_in, " ");
    if (s.len == 0) return error.Empty;
    var mods: Mods = .{};
    var rest = s;
    while (std.mem.indexOfScalar(u8, rest, '+')) |i| {
        if (i == rest.len - 1 and i == 0) break;
        if (i == 0) return error.UnknownKey;
        if (!setMod(&mods, rest[0..i])) return error.UnknownModifier;
        rest = rest[i + 1 ..];
        if (rest.len == 0) return error.Empty;
    }
    if (rest.len > 32) return error.UnknownKey;
    var buf: [32]u8 = undefined;
    const lowered = std.ascii.lowerString(buf[0..rest.len], rest);
    const named = alias(lowered);
    if (macCode(named) == null) return error.UnknownKey;
    var c: Combo = .{ .mods = mods };
    c.key_len = @intCast(named.len);
    @memcpy(c.key_buf[0..named.len], named);
    return c;
}

/// Normalize a combo the way ExHub's Helpers.keys_to_nanocua did.
pub fn normalize(buf: []u8, keys_in: []const u8) []const u8 {
    var out: usize = 0;
    var it = std.mem.splitScalar(u8, keys_in, '+');
    var first = true;
    while (it.next()) |part_raw| {
        const part = std.mem.trim(u8, part_raw, " ");
        if (part.len == 0) continue;
        if (!first and out < buf.len) buf[out] = '+';
        if (!first) out += 1;
        first = false;
        var lb: [32]u8 = undefined;
        if (part.len <= lb.len) {
            const low = std.ascii.lowerString(lb[0..part.len], part);
            const mapped = modAlias(low) orelse keyAlias(low);
            const src = mapped orelse low;
            const n = @min(src.len, buf.len - out);
            @memcpy(buf[out..][0..n], src[0..n]);
            out += n;
        }
    }
    return buf[0..out];
}

fn modAlias(k: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, k, "cmd") or std.mem.eql(u8, k, "command")) return "cmd";
    if (std.mem.eql(u8, k, "ctrl") or std.mem.eql(u8, k, "control")) return "ctrl";
    if (std.mem.eql(u8, k, "opt") or std.mem.eql(u8, k, "option")) return "alt";
    if (std.mem.eql(u8, k, "shift")) return "shift";
    return null;
}

fn keyAlias(k: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, k, "return")) return "enter";
    if (std.mem.eql(u8, k, "esc")) return "escape";
    if (std.mem.eql(u8, k, "backspace")) return "delete";
    if (std.mem.eql(u8, k, "pgup")) return "pageup";
    if (std.mem.eql(u8, k, "pgdn")) return "pagedown";
    return null;
}

fn setMod(m: *Mods, name_in: []const u8) bool {
    var b: [16]u8 = undefined;
    if (name_in.len > b.len) return false;
    const name = std.ascii.lowerString(&b, name_in);
    if (eqAny(name, &.{ "cmd", "command", "meta", "super", "win", "⌘" })) m.cmd = true else if (eqAny(name, &.{ "shift", "⇧" })) m.shift = true else if (eqAny(name, &.{ "alt", "opt", "option", "⌥" })) m.alt = true else if (eqAny(name, &.{ "ctrl", "control", "⌃" })) m.ctrl = true else if (std.mem.eql(u8, name, "fn")) m.@"fn" = true else return false;
    return true;
}

fn eqAny(s: []const u8, list: []const []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, s, x)) return true;
    return false;
}

fn alias(k: []const u8) []const u8 {
    const pairs = [_][2][]const u8{
        .{ "return", "enter" },      .{ "esc", "escape" },     .{ "backspace", "delete" },
        .{ "del", "forwarddelete" }, .{ "pgup", "pageup" },    .{ "pgdn", "pagedown" },
        .{ "arrowup", "up" },        .{ "arrowdown", "down" }, .{ "arrowleft", "left" },
        .{ "arrowright", "right" },  .{ "spacebar", "space" }, .{ " ", "space" },
    };
    for (pairs) |p| if (std.mem.eql(u8, k, p[0])) return p[1];
    return k;
}

/// The Mac's virtual key code for a key name (Carbon's kVK_*).
pub fn macCode(k: []const u8) ?u16 {
    if (k.len == 1) {
        const chars = "asdfhgzxcv\x00bqweryt123465=97-80]ou[ip\x00lj'k;\\,/nm.";
        if (std.mem.indexOfScalar(u8, chars, k[0])) |i| {
            if (k[0] != 0) return @intCast(i);
        }
        if (k[0] == '`') return 50;
        if (k[0] == '+') return 24;
        return null;
    }
    const named = [_]struct { []const u8, u16 }{
        .{ "enter", 36 },   .{ "tab", 48 },            .{ "space", 49 }, .{ "delete", 51 },
        .{ "escape", 53 },  .{ "forwarddelete", 117 }, .{ "home", 115 }, .{ "end", 119 },
        .{ "pageup", 116 }, .{ "pagedown", 121 },      .{ "left", 123 }, .{ "right", 124 },
        .{ "down", 125 },   .{ "up", 126 },            .{ "f1", 122 },   .{ "f2", 120 },
        .{ "f3", 99 },      .{ "f4", 118 },            .{ "f5", 96 },    .{ "f6", 97 },
        .{ "f7", 98 },      .{ "f8", 100 },            .{ "f9", 101 },   .{ "f10", 109 },
        .{ "f11", 103 },    .{ "f12", 111 },
    };
    for (named) |n| if (std.mem.eql(u8, k, n[0])) return n[1];
    return null;
}

pub fn macFlags(m: Mods) u64 {
    var f: u64 = 0;
    if (m.shift) f |= 0x20000;
    if (m.ctrl) f |= 0x40000;
    if (m.alt) f |= 0x80000;
    if (m.cmd) f |= 0x100000;
    if (m.@"fn") f |= 0x800000;
    return f;
}

test "combos parse: modifiers, aliases, the plus key" {
    const c = try parse("Cmd+Shift+T");
    try std.testing.expect(c.mods.cmd and c.mods.shift and !c.mods.alt);
    try std.testing.expectEqualStrings("t", c.key());
    try std.testing.expectEqual(@as(?u16, 17), macCode(c.key()));
    try std.testing.expectEqualStrings("enter", (try parse("return")).key());
    try std.testing.expectEqualStrings("escape", (try parse("ctrl+esc")).key());
    try std.testing.expectEqualStrings("+", (try parse("cmd++")).key());
    try std.testing.expectEqualStrings("+", (try parse("+")).key());
    try std.testing.expectError(error.UnknownModifier, parse("hyper+a"));
    try std.testing.expectError(error.UnknownKey, parse("cmd+banana"));
    try std.testing.expectError(error.Empty, parse(" "));
    try std.testing.expectEqual(@as(u64, 0x120000), macFlags((try parse("shift+cmd+left")).mods));
}

test "normalizes key names" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("cmd+s", normalize(&buf, "Command+s"));
    try std.testing.expectEqualStrings("alt+enter", normalize(&buf, "Option+return"));
}
