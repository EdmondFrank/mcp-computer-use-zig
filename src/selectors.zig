//! Minimal selector matching over get_ui_tree output.
//! Supported: role token, [title="..."], [desc="..."], [value="..."],
//! [title*="..."], [text*="..."], and bare text.
const std = @import("std");

pub const Element = struct {
    ref: i64,
    role_buf: [64]u8 = undefined,
    role_len: u8 = 0,
    role_leaf_buf: [64]u8 = undefined,
    role_leaf_len: u8 = 0,
    title_buf: [256]u8 = undefined,
    title_len: u8 = 0,
    desc_buf: [256]u8 = undefined,
    desc_len: u8 = 0,
    value_buf: [512]u8 = undefined,
    value_len: u16 = 0,
    frame: ?[4]i64 = null,
    disabled: bool = false,
    focused: bool = false,
    selected: bool = false,
    raw: []const u8 = "",

    pub fn role(self: *const Element) []const u8 {
        return self.role_buf[0..self.role_len];
    }
    pub fn roleLeaf(self: *const Element) []const u8 {
        return self.role_leaf_buf[0..self.role_leaf_len];
    }
    pub fn title(self: *const Element) ?[]const u8 {
        return if (self.title_len > 0) self.title_buf[0..self.title_len] else null;
    }
    pub fn desc(self: *const Element) ?[]const u8 {
        return if (self.desc_len > 0) self.desc_buf[0..self.desc_len] else null;
    }
    pub fn value(self: *const Element) ?[]const u8 {
        return if (self.value_len > 0) self.value_buf[0..self.value_len] else null;
    }
};

const known_roles = [_][]const u8{
    "button",      "statictext", "textfield",    "textarea",     "link",       "image",
    "group",       "heading",    "window",       "standardwindow", "list",     "contentlist",
    "radiobutton", "radiobuttongroup", "tabbutton", "checkbox",  "webarea",    "menuitem",
    "dialog",      "applicationdialog", "cell",   "row",          "table",      "scrollarea",
    "toolbar",     "popupbutton", "combobox",    "slider",       "switch",     "tabgroup",
    "document",    "menu",       "application",
};

fn eqIgnoreCase(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

fn containsIgnoreCase(hay: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > hay.len) return false;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (eqIgnoreCase(hay[i .. i + needle.len], needle)) return true;
    }
    return false;
}

fn inKnownRole(leaf: []const u8) bool {
    for (known_roles) |r| if (std.mem.eql(u8, r, leaf)) return true;
    return false;
}

pub const Filter = struct {
    key_buf: [32]u8 = undefined,
    key_len: u8 = 0,
    star: bool = false,
    val_buf: [256]u8 = undefined,
    val_len: u16 = 0,

    fn key(f: *const Filter) []const u8 {
        return f.key_buf[0..f.key_len];
    }
    fn val(f: *const Filter) []const u8 {
        return f.val_buf[0..f.val_len];
    }
};

pub const Parsed = struct {
    role_buf: [96]u8 = undefined,
    role_len: u8 = 0,
    filters: [8]Filter = undefined,
    filter_count: usize = 0,
    text_buf: [256]u8 = undefined,
    text_len: u16 = 0,

    pub fn role(p: *const Parsed) ?[]const u8 {
        return if (p.role_len > 0) p.role_buf[0..p.role_len] else null;
    }
    pub fn text(p: *const Parsed) ?[]const u8 {
        return if (p.text_len > 0) p.text_buf[0..p.text_len] else null;
    }
};

pub fn parseSelector(selector: []const u8) Parsed {
    var p: Parsed = .{};
    const sel = std.mem.trim(u8, selector, " \t\r\n");
    var rest: []const u8 = sel;
    // Role token
    if (sel.len > 0 and std.ascii.isAlphabetic(sel[0])) {
        var i: usize = 0;
        while (i < sel.len and (std.ascii.isAlphanumeric(sel[i]) or sel[i] == '_' or sel[i] == '/')) : (i += 1) {}
        const token = sel[0..i];
        rest = sel[i..];
        const slash = std.mem.lastIndexOfScalar(u8, token, '/');
        const leaf_raw = if (slash) |s| token[s + 1 ..] else token;
        var leaf_buf: [64]u8 = undefined;
        const leaf_len = @min(leaf_raw.len, leaf_buf.len);
        const leaf = std.ascii.lowerString(leaf_buf[0..leaf_len], leaf_raw[0..leaf_len]);
        const is_role = (rest.len > 0 and rest[0] == '[') or std.mem.indexOfScalar(u8, token, '/') != null or inKnownRole(leaf);
        if (is_role and token.len <= p.role_buf.len) {
            @memcpy(p.role_buf[0..token.len], token);
            p.role_len = @intCast(token.len);
        } else {
            rest = sel;
        }
    }
    // Filters
    var pos: usize = 0;
    while (std.mem.indexOfScalarPos(u8, rest, pos, '[')) |open| {
        const close = std.mem.indexOfScalarPos(u8, rest, open + 1, ']') orelse break;
        const body = std.mem.trim(u8, rest[open + 1 .. close], " \t");
        if (parseFilter(body)) |f| {
            if (p.filter_count < p.filters.len) {
                p.filters[p.filter_count] = f;
                p.filter_count += 1;
            }
        }
        pos = close + 1;
    }
    if (p.role_len == 0 and p.filter_count == 0 and sel.len > 0) {
        const n = @min(sel.len, p.text_buf.len);
        @memcpy(p.text_buf[0..n], sel[0..n]);
        p.text_len = @intCast(n);
    }
    return p;
}

fn parseFilter(body: []const u8) ?Filter {
    const eq = std.mem.indexOfScalar(u8, body, '=') orelse return null;
    var key_end = eq;
    var star = false;
    if (key_end > 0 and body[key_end - 1] == '*') {
        star = true;
        key_end -= 1;
    }
    const key_raw = std.mem.trim(u8, body[0..key_end], " \t");
    if (key_raw.len == 0 or key_raw.len > 32) return null;
    var f: Filter = .{ .star = star };
    var lower: [32]u8 = undefined;
    const k = std.ascii.lowerString(lower[0..key_raw.len], key_raw);
    @memcpy(f.key_buf[0..k.len], k);
    f.key_len = @intCast(k.len);
    var v = std.mem.trim(u8, body[eq + 1 ..], " \t");
    if (v.len >= 2 and v[0] == '"' and v[v.len - 1] == '"') v = v[1 .. v.len - 1];
    const n = @min(v.len, f.val_buf.len);
    @memcpy(f.val_buf[0..n], v[0..n]);
    f.val_len = @intCast(n);
    return f;
}

pub fn parseLine(line: []const u8) ?Element {
    const trimmed = std.mem.trimStart(u8, line, " \t");
    if (trimmed.len == 0 or trimmed[0] != '[') return null;
    const close = std.mem.indexOfScalar(u8, trimmed, ']') orelse return null;
    const ref = std.fmt.parseInt(i64, trimmed[1..close], 10) catch return null;
    var rest = std.mem.trimStart(u8, trimmed[close + 1 ..], " \t");
    if (rest.len == 0) return null;
    var role_end: usize = 0;
    while (role_end < rest.len and rest[role_end] != ' ' and rest[role_end] != '\t') : (role_end += 1) {}
    const role_tok = rest[0..role_end];
    const body = std.mem.trimStart(u8, rest[role_end..], " \t");

    var el: Element = .{ .ref = ref, .raw = line };
    const rn = @min(role_tok.len, el.role_buf.len);
    @memcpy(el.role_buf[0..rn], role_tok[0..rn]);
    el.role_len = @intCast(rn);
    const slash = std.mem.lastIndexOfScalar(u8, role_tok, '/');
    const leaf = if (slash) |s| role_tok[s + 1 ..] else role_tok;
    const ln = @min(leaf.len, el.role_leaf_buf.len);
    @memcpy(el.role_leaf_buf[0..ln], leaf[0..ln]);
    el.role_leaf_len = @intCast(ln);

    // title: first quoted token if present before desc=/value=
    if (body.len > 0 and body[0] == '"') {
        if (parseQuoted(body, 0)) |q| {
            copyInto(&el.title_buf, &el.title_len, q.val);
        }
    }
    if (findKV(body, "desc")) |q| copyInto(&el.desc_buf, &el.desc_len, q);
    if (findKV(body, "value")) |q| copyInto(&el.value_buf, &el.value_len, q);
    if (findFrame(body)) |f| el.frame = f;
    el.disabled = std.mem.indexOf(u8, body, "disabled") != null;
    el.focused = std.mem.indexOf(u8, body, "focused") != null;
    el.selected = std.mem.indexOf(u8, body, "selected") != null;
    return el;
}

fn copyInto(buf: []u8, len: anytype, s: []const u8) void {
    const n = @min(s.len, buf.len);
    @memcpy(buf[0..n], s[0..n]);
    len.* = @intCast(n);
}

const Quoted = struct { val: []const u8 };

fn parseQuoted(s: []const u8, start: usize) ?Quoted {
    if (start >= s.len or s[start] != '"') return null;
    var i = start + 1;
    var out_buf: [256]u8 = undefined;
    var out_len: usize = 0;
    while (i < s.len) : (i += 1) {
        const ch = s[i];
        if (ch == '\\' and i + 1 < s.len) {
            i += 1;
            if (out_len < out_buf.len) {
                out_buf[out_len] = s[i];
                out_len += 1;
            }
            continue;
        }
        if (ch == '"') return .{ .val = s[start + 1 .. i] };
        if (out_len < out_buf.len) {
            out_buf[out_len] = ch;
            out_len += 1;
        }
    }
    return null;
}

fn findKV(body: []const u8, key: []const u8) ?[]const u8 {
    var keybuf: [16]u8 = undefined;
    const pat = std.fmt.bufPrint(&keybuf, "{s}=\"", .{key}) catch return null;
    var pos: usize = 0;
    while (std.mem.indexOfPos(u8, body, pos, pat)) |idx| {
        if (idx == 0 or body[idx - 1] == ' ' or body[idx - 1] == '\t') {
            const start = idx + pat.len - 1; // at opening quote
            if (parseQuoted(body, start)) |q| return q.val;
        }
        pos = idx + 1;
    }
    return null;
}

fn findFrame(body: []const u8) ?[4]i64 {
    const at = std.mem.indexOfScalar(u8, body, '@') orelse return null;
    const s = body[at + 1 ..];
    const comma = std.mem.indexOfScalar(u8, s, ',') orelse return null;
    const x = std.fmt.parseInt(i64, s[0..comma], 10) catch return null;
    const after_comma = s[comma + 1 ..];
    const space = std.mem.indexOfScalar(u8, after_comma, ' ') orelse return null;
    const y = std.fmt.parseInt(i64, after_comma[0..space], 10) catch return null;
    const dims = std.mem.trimStart(u8, after_comma[space..], " ");
    const xpos = std.mem.indexOfScalar(u8, dims, 'x') orelse return null;
    const w = std.fmt.parseInt(i64, dims[0..xpos], 10) catch return null;
    var end: usize = xpos + 1;
    while (end < dims.len and std.ascii.isDigit(dims[end])) : (end += 1) {}
    const h = std.fmt.parseInt(i64, dims[xpos + 1 .. end], 10) catch return null;
    return .{ x, y, w, h };
}

pub fn parseTree(a: std.mem.Allocator, tree_text: []const u8) ![]Element {
    var list: std.ArrayList(Element) = .empty;
    var it = std.mem.splitScalar(u8, tree_text, '\n');
    while (it.next()) |line| {
        if (parseLine(line)) |el| try list.append(a, el);
    }
    return list.toOwnedSlice(a);
}

pub fn attribute(el: *const Element, key: []const u8, out: *[64]u8) ?[]const u8 {
    var kb: [32]u8 = undefined;
    const n = @min(key.len, kb.len);
    const k = std.ascii.lowerString(kb[0..n], key[0..n]);
    if (std.mem.eql(u8, k, "role")) return el.role();
    if (std.mem.eql(u8, k, "title")) return el.title();
    if (std.mem.eql(u8, k, "desc") or std.mem.eql(u8, k, "description")) return el.desc();
    if (std.mem.eql(u8, k, "value")) return el.value();
    if (std.mem.eql(u8, k, "text")) return el.title() orelse el.desc() orelse el.value();
    if (std.mem.eql(u8, k, "ref") or std.mem.eql(u8, k, "reference")) return std.fmt.bufPrint(out, "{d}", .{el.ref}) catch null;
    if (std.mem.eql(u8, k, "disabled")) return if (el.disabled) "true" else "false";
    if (std.mem.eql(u8, k, "focused")) return if (el.focused) "true" else "false";
    if (std.mem.eql(u8, k, "selected")) return if (el.selected) "true" else "false";
    if (el.frame) |f| {
        if (std.mem.eql(u8, k, "frame")) return std.fmt.bufPrint(out, "{d},{d} {d}x{d}", .{ f[0], f[1], f[2], f[3] }) catch null;
        if (std.mem.eql(u8, k, "position")) return std.fmt.bufPrint(out, "{d},{d}", .{ f[0], f[1] }) catch null;
        if (std.mem.eql(u8, k, "x")) return std.fmt.bufPrint(out, "{d}", .{f[0]}) catch null;
        if (std.mem.eql(u8, k, "y")) return std.fmt.bufPrint(out, "{d}", .{f[1]}) catch null;
        if (std.mem.eql(u8, k, "width")) return std.fmt.bufPrint(out, "{d}", .{f[2]}) catch null;
        if (std.mem.eql(u8, k, "height")) return std.fmt.bufPrint(out, "{d}", .{f[3]}) catch null;
    }
    return null;
}

fn filterOk(el: *const Element, f: *const Filter) bool {
    var abuf: [64]u8 = undefined;
    const actual = attribute(el, f.key(), &abuf) orelse return false;
    if (f.star) return containsIgnoreCase(actual, f.val());
    return std.mem.eql(u8, actual, f.val());
}

fn textOk(el: *const Element, p: *const Parsed) bool {
    const needle = p.text() orelse return true;
    if (el.title()) |t| if (containsIgnoreCase(t, needle)) return true;
    if (el.desc()) |d| if (containsIgnoreCase(d, needle)) return true;
    if (el.value()) |v| if (containsIgnoreCase(v, needle)) return true;
    return false;
}

pub fn find(a: std.mem.Allocator, tree_text: []const u8, selector: []const u8) ![]Element {
    const p = parseSelector(selector);
    const all = try parseTree(a, tree_text);
    var out: std.ArrayList(Element) = .empty;
    for (all) |el| {
        var ok = true;
        if (p.role()) |role_sel| {
            const slash = std.mem.lastIndexOfScalar(u8, role_sel, '/');
            const leaf = if (slash) |s| role_sel[s + 1 ..] else role_sel;
            if (!eqIgnoreCase(el.role(), role_sel) and !eqIgnoreCase(el.roleLeaf(), leaf)) ok = false;
        }
        if (ok) for (p.filters[0..p.filter_count]) |*f| {
            if (!filterOk(&el, f)) {
                ok = false;
                break;
            }
        };
        if (ok and !textOk(&el, &p)) ok = false;
        if (ok) try out.append(a, el);
    }
    return out.toOwnedSlice(a);
}

pub fn describe(el: *const Element, buf: []u8) []const u8 {
    const label = el.title() orelse el.desc() orelse el.value() orelse el.role();
    return std.fmt.bufPrint(buf, "ref={d} role={s} text=\"{s}\"", .{ el.ref, el.role(), label }) catch "element";
}

test "parses tree lines and selectors" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tree_text =
        \\app "Notes" pid 42
        \\[1] Window "Notes" @10,20 800x600
        \\  [2] Button "Save" desc="Save note" @30,40 60x24
        \\  [3] TextField value="hello" @30,70 200x24 focused
        \\  [4] StaticText value="周报-51" @30,100 100x20
    ;
    const el = try find(a, tree_text, "button[title=\"Save\"]");
    try std.testing.expectEqual(@as(usize, 1), el.len);
    try std.testing.expectEqual(@as(i64, 2), el[0].ref);
    try std.testing.expect(el[0].frame != null);
    const t = try find(a, tree_text, "周报-51");
    try std.testing.expectEqual(@as(i64, 4), t[0].ref);
    const sub = try find(a, tree_text, "[desc*=\"note\"]");
    try std.testing.expectEqual(@as(i64, 2), sub[0].ref);
    const txt = try find(a, tree_text, "textfield");
    try std.testing.expectEqual(@as(i64, 3), txt[0].ref);
    var ab: [64]u8 = undefined;
    try std.testing.expectEqualStrings("30,40 60x24", attribute(&el[0], "frame", &ab) orelse "");
}
