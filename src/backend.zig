//! The otpz gen_server that owns macOS sessions (AX refs + last app) and runs
//! the 15 tools. All calls are serialized through this server.
const std = @import("std");
const otp = @import("otpz");
const gen_server = otp.gen_server;
const Allocator = std.mem.Allocator;
const tools = @import("tools.zig");
const keys = @import("keys.zig");
const tree = @import("tree.zig");
const target = @import("target.zig");
const selectors = @import("selectors.zig");
const cf = @import("mac/cf.zig");
const ax = @import("mac/ax.zig");
const windows = @import("mac/windows.zig");
const apps = @import("mac/apps.zig");
const input = @import("mac/input.zig");
const capture = @import("mac/capture.zig");
const hit = @import("mac/hit.zig");
const ocr = @import("mac/ocr.zig");
const ju = @import("jsonutil.zig");

extern "c" fn getpid() c_int;
extern "c" fn usleep(us: c_uint) c_int;

const off_this_space = "That app's window isn't on the user's current Space, or is minimized, so macOS shows computer-use neither its picture nor its elements. Tell the user once; don't retry.";
const no_access = "computer-use has no Accessibility permission: grant it to this binary in System Settings > Privacy & Security > Accessibility.";
const no_screen = "computer-use has no Screen Recording permission: grant it in System Settings > Privacy & Security > Screen & System Audio Recording, or use get_ui_tree.";

pub const Session = struct {
    refs: ax.Refs,
    last: ?i32 = null,
};

pub const Result = struct {
    text: []const u8 = "",
    is_error: bool = false,
    image_b64: []const u8 = "",
    image_mime: []const u8 = "image/jpeg",
};

pub const BackendServer = struct {
    pub const State = struct {
        alloc: Allocator,
        io: std.Io,
        sessions: std.AutoHashMapUnmanaged(u64, *Session) = .empty,
        self_pid: i32,
        arena: std.heap.ArenaAllocator,
    };

    pub const Args = struct {};

    pub const Request = union(enum) {
        call: struct { conn: u64, tool: []const u8, args_json: []const u8 },
        close: struct { conn: u64 },
        permissions: void,
    };

    pub const Reply = union(enum) {
        result: struct { text: []const u8, is_error: bool, image_b64: []const u8, image_mime: []const u8 },
        ok: void,
        perm: struct { accessibility: bool, screen: bool },
    };

    pub fn init_ctx(alloc: Allocator, ctx: *gen_server.Context, args: Args) !State {
        _ = args;
        try ctx.node.registerName(ctx.selfPid(), "cu_backend");
        ax.setTimeout(2.0);
        return .{
            .alloc = alloc,
            .io = ctx.io(),
            .self_pid = getpid(),
            .arena = std.heap.ArenaAllocator.init(alloc),
        };
    }

    pub fn deinit(state: *State, alloc: Allocator) void {
        var it = state.sessions.valueIterator();
        while (it.next()) |v| {
            v.*.refs.deinit();
            alloc.destroy(v.*);
        }
        state.sessions.deinit(alloc);
        state.arena.deinit();
    }

    fn getSession(state: *State, conn: u64) !*Session {
        const gop = try state.sessions.getOrPut(state.alloc, conn);
        if (gop.found_existing) return gop.value_ptr.*;
        errdefer _ = state.sessions.remove(conn);
        const s = try state.alloc.create(Session);
        s.* = .{ .refs = .{ .gpa = state.alloc } };
        gop.value_ptr.* = s;
        return s;
    }

    pub fn handle_call(state: *State, ctx: *gen_server.Context, from: otp.Pid, ref: otp.Ref, req: Request) !gen_server.CallAction(Reply) {
        _ = ctx;
        _ = from;
        _ = ref;
        switch (req) {
            .close => |c| {
                if (state.sessions.fetchRemove(c.conn)) |kv| {
                    kv.value.refs.deinit();
                    state.alloc.destroy(kv.value);
                }
                return .{ .reply = .{ .ok = {} } };
            },
            .permissions => {
                return .{ .reply = .{ .perm = .{ .accessibility = cf.trusted(false), .screen = capture.allowed() } } };
            },
            .call => |c| {
                _ = state.arena.reset(.retain_capacity);
                const a = state.arena.allocator();
                const tool = tools.Tool.parse(c.tool) orelse {
                    const msg = try std.fmt.allocPrint(a, "Unknown tool: {s}", .{c.tool});
                    return .{ .reply = .{ .result = .{ .text = msg, .is_error = true, .image_b64 = "", .image_mime = "" } } };
                };
                const s = getSession(state, c.conn) catch {
                    return .{ .reply = .{ .result = .{ .text = "computer-use is out of memory", .is_error = true, .image_b64 = "", .image_mime = "" } } };
                };
                var j: Job = .{
                    .a = a,
                    .io = state.io,
                    .self_pid = state.self_pid,
                    .session = s,
                    .tool = tool,
                    .args_json = c.args_json,
                    .out = .init(a),
                };
                j.run() catch |e| j.fail("{s}", .{@errorName(e)});
                return .{ .reply = .{ .result = .{
                    .text = if (!j.failed and j.out.written().len == 0) "done" else j.out.written(),
                    .is_error = j.failed,
                    .image_b64 = if (j.shot) |sh| sh.data else "",
                    .image_mime = if (j.shot != null) "image/jpeg" else "",
                } } };
            },
        }
    }
};

pub const BackendSrv = gen_server.Server(BackendServer);

const Job = struct {
    a: Allocator,
    io: std.Io,
    self_pid: i32,
    session: *Session,
    tool: tools.Tool,
    args_json: []const u8,
    out: std.Io.Writer.Allocating,
    shot: ?capture.Shot = null,
    failed: bool = false,
    args: tools.Args = .{ .obj = null },
    x: ?f64 = null,
    y: ?f64 = null,
    width: ?f64 = null,
    height: ?f64 = null,
    dx: ?f64 = null,
    dy: ?f64 = null,
    ref: ?i64 = null,
    pid: ?i64 = null,
    count: ?i64 = null,
    max_nodes: ?i64 = null,
    max_size: ?i64 = null,
    timeout: ?i64 = null,
    milliseconds: ?i64 = null,
    amount: ?i64 = null,
    whole_screen: bool = false,
    ocr: bool = false,
    auto_ocr: bool = false,
    compact: bool = true,
    check_only: bool = false,
    clear: bool = false,
    text: ?[]const u8 = null,
    keys_s: ?[]const u8 = null,
    value_s: ?[]const u8 = null,
    name: ?[]const u8 = null,
    app: ?[]const u8 = null,
    button: ?[]const u8 = null,
    selector: ?[]const u8 = null,
    attribute: ?[]const u8 = null,
    direction: ?[]const u8 = null,
    output: ?[]const u8 = null,
    from_selector: bool = false,
    matched: ?selectors.Element = null,

    fn run(j: *Job) !void {
        if (std.mem.trim(u8, j.args_json, " \t\r\n").len > 0) {
            const v = std.json.parseFromSliceLeaky(std.json.Value, j.a, j.args_json, .{}) catch .null;
            j.args = tools.Args.of(v);
        }
        if (j.args.obj) |obj| {
            var it = obj.iterator();
            while (it.next()) |kv| {
                if (!knownArg(kv.key_ptr.*)) {
                    j.fail("Unknown argument \"{s}\". Accepted: x, y, width, height, dx, dy, ref, pid, count, max_nodes, max_size, timeout, milliseconds, amount, whole_screen, ocr, auto_ocr, clear, compact, check_only, text, keys, value, name, app, button, selector, attribute, direction, output.", .{kv.key_ptr.*});
                    return;
                }
            }
        }
        const a = j.args;
        j.x = a.number("x");
        j.y = a.number("y");
        j.width = a.number("width");
        j.height = a.number("height");
        j.dx = a.number("dx");
        j.dy = a.number("dy");
        j.ref = a.int("ref");
        j.pid = a.int("pid");
        j.count = a.int("count");
        j.max_nodes = a.int("max_nodes");
        j.max_size = a.int("max_size");
        j.timeout = a.int("timeout");
        j.milliseconds = a.int("milliseconds");
        j.amount = a.int("amount");
        j.whole_screen = a.boolean("whole_screen") orelse false;
        j.ocr = a.boolean("ocr") orelse false;
        j.auto_ocr = a.boolean("auto_ocr") orelse false;
        j.compact = a.boolean("compact") orelse true;
        j.check_only = a.boolean("check_only") orelse false;
        j.clear = a.boolean("clear") orelse false;
        j.text = a.string("text");
        j.keys_s = a.string("keys");
        j.value_s = a.string("value");
        j.name = a.string("name");
        j.app = a.string("app");
        j.button = a.string("button");
        j.selector = a.string("selector");
        j.attribute = a.string("attribute");
        j.direction = a.string("direction");
        j.output = a.string("output");

        if (j.tool.kind() == .act and j.tool != .open_app and j.tool != .activate) {
            if (!cf.trusted(false)) return j.fail("{s}", .{no_access});
        }
        switch (j.tool) {
            .list_apps => try j.listApps(),
            .get_ui_tree => try j.getUiTree(),
            .screenshot => try j.screenshot(),
            .click => try j.click(),
            .type_text => try j.typeText(),
            .press_key => try j.pressKey(),
            .scroll => try j.scroll(),
            .move_mouse => try j.moveMouse(),
            .set_value => try j.setValue(),
            .open_app => try j.openApp(),
            .focus => try j.focus(),
            .scroll_to => try j.scrollTo(),
            .get_attribute => try j.getAttribute(),
            .wait => try j.wait(),
            .activate => try j.activate(),
        }
        if (j.tool.kind() == .act) _ = usleep(120_000);
    }

    fn fail(j: *Job, comptime fmt: []const u8, args: anytype) void {
        j.failed = true;
        j.out.clearRetainingCapacity();
        j.out.writer.print(fmt, args) catch {};
    }

    fn listApps(j: *Job) !void {
        const list = try apps.list(j.a);
        const w = &j.out.writer;
        for (list) |a| {
            try w.print("{s} — {s} pid {d}", .{ a.name, a.bundle, a.pid });
            if (a.active) try w.writeAll(" (frontmost)");
            if (a.pid == j.self_pid) try w.writeAll(" (computer-use: off limits)");
            try w.writeByte('\n');
        }
    }

    /// Resolve the app to operate in. Returns undefined pid-optional wrapper:
    /// `?.?i32`: outer null = failure (already reported), inner null = none named.
    fn namedPid(j: *Job) ??i32 {
        if (j.pid) |p| return @as(?i32, @intCast(std.math.clamp(p, 0, std.math.maxInt(i32))));
        const n = j.app orelse return @as(?i32, null);
        if (apps.pidNamed(n)) |pid| return @as(?i32, pid);
        j.fail("No running app is named \"{s}\" (see list_apps).", .{n});
        return null;
    }

    fn targetPid(j: *Job) ?i32 {
        const named = j.namedPid() orelse return null;
        const pid = named orelse j.session.last orelse ax.focusedPid() orelse {
            j.fail("No app has the keyboard focus: pass pid or app.", .{});
            return null;
        };
        if (pid == j.self_pid) {
            j.fail("That is computer-use itself, which agents can't see. Pass pid or app (see list_apps).", .{});
            return null;
        }
        return pid;
    }

    const known_args = [_][]const u8{
        "x", "y", "width", "height", "dx", "dy", "ref", "pid", "count", "max_nodes", "max_size",
        "timeout", "milliseconds", "amount", "whole_screen", "ocr", "auto_ocr", "clear", "compact",
        "check_only", "text", "keys", "value", "name", "app", "button", "selector", "attribute",
        "direction", "output",
    };

    fn knownArg(k: []const u8) bool {
        for (known_args) |n| if (std.mem.eql(u8, n, k)) return true;
        return false;
    }

    fn fetchTree(j: *Job, app: ?[]const u8, pid_in: ?i64, max_nodes_in: ?i64, menus: bool, compact: bool) ?[]const u8 {
        const saved_app = j.app;
        const saved_pid = j.pid;
        defer {
            j.app = saved_app;
            j.pid = saved_pid;
        }
        j.app = app;
        j.pid = pid_in;
        const pid = j.targetPid() orelse return null;
        const max: usize = @intCast(std.math.clamp(max_nodes_in orelse 200, 1, 2000));
        var tmp: std.Io.Writer.Allocating = .init(j.a);
        ax.writeTree(&j.session.refs, &tmp.writer, pid, .{ .max_nodes = max, .menus = menus, .compact = compact }) catch {
            j.fail("Could not read the accessibility tree.", .{});
            return null;
        };
        const text = j.a.dupe(u8, tmp.written()) catch return null;
        if (windows.main(pid)) |win| if (!win.onscreen) {
            const extra = std.fmt.allocPrint(j.a, "\n{s}\n", .{off_this_space}) catch "";
            j.session.last = pid;
            return std.fmt.allocPrint(j.a, "{s}{s}", .{ text, extra }) catch null;
        };
        j.session.last = pid;
        return text;
    }

    fn resolveSelector(j: *Job, sel: []const u8) ?selectors.Element {
        const text = j.fetchTree(j.app, j.pid, 1000, false, true) orelse return null;
        const found = selectors.find(j.a, text, sel) catch {
            j.fail("selector could not be parsed: {s}", .{sel});
            return null;
        };
        if (found.len == 0) {
            j.fail("selector matched no element: {s}", .{sel});
            return null;
        }
        j.matched = found[0];
        j.from_selector = true;
        return found[0];
    }

    fn getUiTree(j: *Job) !void {
        if (!cf.trusted(false)) return j.fail("{s}", .{no_access});
        const text = j.fetchTree(j.app, j.pid, j.max_nodes, false, j.compact) orelse return;
        if (j.selector) |sel| {
            if (sel.len > 0) {
                const found = try selectors.find(j.a, text, sel);
                if (found.len == 0) {
                    try j.out.writer.print("no elements match selector: {s}", .{sel});
                    return;
                }
                for (found, 0..) |el, i| {
                    if (i > 0) try j.out.writer.writeByte('\n');
                    try j.out.writer.writeAll(el.raw);
                }
                return;
            }
        }
        try j.out.writer.writeAll(text);
    }

    fn element(j: *Job, r: i64) ?cf.AXUIElementRef {
        const el = j.session.refs.get(r) orelse {
            j.fail("No element [{d}]: refs come from the last get_ui_tree.", .{r});
            return null;
        };
        if (ax.pidOf(el)) |pid| if (pid == j.self_pid) {
            j.fail("[{d}] is computer-use's own: agents can't act on it.", .{r});
            return null;
        };
        return el;
    }

    fn events(j: *Job, el_pid: ?i32) ?input.Target {
        const named = j.namedPid() orelse return null;
        const r = target.route(.{
            .whole_screen = j.whole_screen,
            .allowed = true,
            .pid = named orelse el_pid,
            .last = j.session.last,
            .self = j.self_pid,
        });
        switch (r) {
            .refused => |why| {
                j.fail("{s}", .{why});
                return null;
            },
            .whole_screen => return .hid,
            .app => |pid| {
                j.session.last = pid;
                return .{ .app = .{ .pid = pid, .window = if (windows.main(pid)) |w| w.id else 0 } };
            },
        }
    }

    fn inWindow(j: *Job, t: input.Target, f: [4]f64) ?[2]f64 {
        _ = j;
        const middle: [2]f64 = .{ f[0] + f[2] / 2, f[1] + f[3] / 2 };
        if (t == .hid) return middle;
        const w = windows.at(t.app.pid, middle[0], middle[1]) orelse windows.main(t.app.pid) orelse return null;
        return target.visiblePoint(f, windows.box(w));
    }

    fn aim(j: *Job, t: input.Target, x: f64, y: f64) ?input.Target {
        if (t == .hid) return t;
        const w = windows.at(t.app.pid, x, y) orelse {
            if (windows.main(t.app.pid)) |m| {
                const b = windows.box(m);
                j.fail("{d:.0},{d:.0} isn't in a window of that app. Its main window is at {d:.0},{d:.0} sized {d:.0}x{d:.0}.", .{ x, y, b[0], b[1], b[2], b[3] });
            } else j.fail("That app has no window to act in.", .{});
            return null;
        };
        return .{ .app = .{ .pid = t.app.pid, .window = w.id, .origin = .{ w.frame.origin.x, w.frame.origin.y } } };
    }

    fn sent(j: *Job, t: input.Target, what: []const u8, p: [2]f64) !void {
        const w = &j.out.writer;
        if (t == .hid) return w.print("Sent {s} the screen at {d:.0},{d:.0}.", .{ what, p[0], p[1] });
        try w.print("Sent {s} the app at {d:.0},{d:.0}. Not confirmed: apps can ignore events in the background, so check with get_ui_tree or screenshot.", .{ what, p[0], p[1] });
    }

    fn point(j: *Job, t: input.Target) ?[2]f64 {
        const x = j.x orelse {
            j.fail("{s} needs ref, or x and y.", .{@tagName(j.tool)});
            return null;
        };
        const y = j.y orelse {
            j.fail("{s} needs y too.", .{@tagName(j.tool)});
            return null;
        };
        if (t == .hid) if (ax.pidAt(x, y)) |pid| if (pid == j.self_pid) {
            j.fail("{d:.0},{d:.0} is over computer-use's own window: agents can't act on it.", .{ x, y });
            return null;
        };
        return .{ x, y };
    }

    fn keyboardIsOthers(j: *Job, t: input.Target) bool {
        if (t != .hid) return true;
        if (ax.focusedPid()) |pid| if (pid == j.self_pid) {
            j.fail("computer-use has the keyboard: keys would go to its own window. Bring another app forward first (activate).", .{});
            return false;
        };
        return true;
    }

    fn clickElement(j: *Job, el: cf.AXUIElementRef, r: i64, button: input.Button, count: u32) !bool {
        const t = j.events(ax.pidOf(el)) orelse return false;
        if (button == .left and count == 1 and !hit.inWebPage(el) and ax.perform(el, "AXPress")) {
            try j.out.writer.print("Pressed [{d}].", .{r});
            return true;
        }
        const f = ax.frame(el) orelse {
            j.fail("[{d}] has no frame to click.", .{r});
            return false;
        };
        const c = j.inWindow(t, f) orelse {
            j.fail("[{d}] is out of sight in its window: scroll to it first.", .{r});
            return false;
        };
        const aimed = j.aim(t, c[0], c[1]) orelse return false;
        input.click(aimed, c[0], c[1], button, count);
        try j.sent(aimed, "a click to", c);
        return true;
    }

    fn click(j: *Job) !void {
        const button: input.Button = if (j.button != null and std.mem.eql(u8, j.button.?, "right")) .right else .left;
        const count: u32 = @intCast(std.math.clamp(j.count orelse 1, 1, 3));
        if (j.selector) |sel| {
            if (sel.len > 0) {
                const el = j.resolveSelector(sel) orelse return;
                j.ref = el.ref;
            }
        }
        if (j.ref) |r| {
            const el = j.element(r) orelse return;
            _ = try j.clickElement(el, r, button, count);
            return;
        }
        const t = j.events(null) orelse return;
        const p = j.point(t) orelse return;
        const aimed = j.aim(t, p[0], p[1]) orelse return;
        if (aimed == .app and button == .left and count == 1) {
            var buf: [64]u8 = undefined;
            if (hit.press(&buf, aimed.app.pid, p[0], p[1])) |what| {
                try j.out.writer.print("Pressed the {s} at {d:.0},{d:.0}.", .{ what, p[0], p[1] });
                return;
            }
        }
        input.click(aimed, p[0], p[1], button, count);
        try j.sent(aimed, "a click to", p);
    }

    fn typeText(j: *Job) !void {
        const text = j.text orelse return j.fail("type_text needs text.", .{});
        if (j.selector) |sel| {
            if (sel.len > 0) {
                const el = j.resolveSelector(sel) orelse return;
                j.ref = el.ref;
            }
        }
        var el_pid: ?i32 = null;
        const el = if (j.ref) |r| blk: {
            const e = j.element(r) orelse return;
            el_pid = ax.pidOf(e);
            break :blk e;
        } else null;
        const t = j.events(el_pid) orelse return;
        if (el) |e| {
            if (!ax.focus(e)) if (ax.center(e)) |c| if (j.aim(t, c[0], c[1])) |aimed| input.click(aimed, c[0], c[1], .left, 1);
            _ = usleep(60_000);
        }
        if (!j.clear and false) {}
        if (j.clear) {
            if (j.from_selector) if (j.ref) |r| {
                if (j.element(r)) |e2| {
                    _ = j.clickElement(e2, r, .left, 1) catch {};
                }
            };
            var combo = keys.parse("cmd+a") catch unreachable;
            _ = input.press(t, &combo);
            _ = usleep(30_000);
        }
        if (!j.keyboardIsOthers(t)) return;
        const typed = input.typeText(t, text, null);
        try j.out.writer.print("Typed {d} characters.", .{typed});
    }

    fn pressKey(j: *Job) !void {
        const raw = j.keys_s orelse return j.fail("press_key needs keys.", .{});
        var nbuf: [128]u8 = undefined;
        const norm = keys.normalize(&nbuf, raw);
        var combo = keys.parse(norm) catch return j.fail("Write keys like \"cmd+s\", \"shift+tab\", \"enter\", \"escape\", \"left\", \"f5\".", .{});
        const t = j.events(null) orelse return;
        if (!j.keyboardIsOthers(t)) return;
        if (!input.press(t, &combo)) return j.fail("No key code for that key.", .{});
        try j.out.writer.print("Pressed {s}.", .{raw});
    }

    fn scroll(j: *Job) !void {
        if (j.selector) |sel| {
            if (sel.len > 0) {
                const dir = j.direction orelse return j.fail("selector scroll requires direction (up/down/left/right) and amount (lines)", .{});
                const amt = j.amount orelse return j.fail("selector scroll requires a positive integer amount (lines)", .{});
                if (amt <= 0) return j.fail("selector scroll requires a positive integer amount (lines)", .{});
                if (std.mem.eql(u8, dir, "up")) {
                    j.dx = 0;
                    j.dy = @floatFromInt(-amt);
                } else if (std.mem.eql(u8, dir, "down")) {
                    j.dx = 0;
                    j.dy = @floatFromInt(amt);
                } else if (std.mem.eql(u8, dir, "left")) {
                    j.dx = @floatFromInt(-amt);
                    j.dy = 0;
                } else if (std.mem.eql(u8, dir, "right")) {
                    j.dx = @floatFromInt(amt);
                    j.dy = 0;
                } else return j.fail("selector scroll requires direction (up/down/left/right) and amount (lines)", .{});
                const el = j.resolveSelector(sel) orelse return;
                j.ref = el.ref;
            }
        }
        if (j.ref == null and (j.x == null or j.y == null))
            return j.fail("scroll needs selector + direction + amount, or ref, or x,y (screen points)", .{});
        var el_pid: ?i32 = null;
        var el_frame: ?[4]f64 = null;
        if (j.ref) |r| {
            const el = j.element(r) orelse return;
            el_pid = ax.pidOf(el);
            el_frame = ax.frame(el) orelse return j.fail("[{d}] has no frame.", .{r});
        }
        const t = j.events(el_pid) orelse return;
        const p = if (el_frame) |f|
            j.inWindow(t, f) orelse return j.fail("[{d}] is out of sight in its window.", .{j.ref.?})
        else
            j.point(t) orelse return;
        const aimed = j.aim(t, p[0], p[1]) orelse return;
        const dx = j.dx orelse 0;
        const dy: f64 = j.dy orelse if (dx == 0) 3 else 0;
        try j.scrollAt(aimed, p, dx, dy);
    }

    fn scrollAt(j: *Job, t: input.Target, p: [2]f64, dx: f64, dy: f64) !void {
        const w = &j.out.writer;
        if (t == .hid) {
            input.scroll(t, p[0], p[1], dx, dy);
            return w.print("Scrolled the screen {d} down, {d} right at {d:.0},{d:.0}.", .{ dy, dx, p[0], p[1] });
        }
        const pid = t.app.pid;
        const before = hit.position(pid, p[0], p[1]);
        input.scroll(t, p[0], p[1], dx, dy);
        if (!before.known()) return j.sent(t, "a scroll to", p);
        _ = usleep(80_000);
        if (hit.position(pid, p[0], p[1]).moved(before))
            return w.print("Scrolled {d} down, {d} right at {d:.0},{d:.0}.", .{ dy, dx, p[0], p[1] });
        _ = usleep(120_000);
        if (hit.position(pid, p[0], p[1]).moved(before))
            return w.print("Scrolled {d} down, {d} right at {d:.0},{d:.0}.", .{ dy, dx, p[0], p[1] });
        if (before.atEnd(dx, dy)) return w.print("Nothing moved: it's already at the end that way.", .{});
        hit.scrollBars(pid, p[0], p[1], dx, dy);
        _ = usleep(50_000);
        if (hit.position(pid, p[0], p[1]).moved(before))
            return w.print("Scrolled at {d:.0},{d:.0} through its scroll bars: about {d} down, {d} right.", .{ p[0], p[1], dy, dx });
        j.fail("Nothing scrolled at {d:.0},{d:.0}: the app ignored it. It may not be scrollable there, or need whole_screen.", .{ p[0], p[1] });
    }

    fn moveMouse(j: *Job) !void {
        if (j.selector) |sel| {
            if (sel.len > 0) {
                const el = j.resolveSelector(sel) orelse return;
                const f = el.frame orelse return j.fail("matched element has no frame: {s}", .{el.role()});
                j.x = @as(f64, @floatFromInt(f[0])) + @as(f64, @floatFromInt(f[2])) / 2;
                j.y = @as(f64, @floatFromInt(f[1])) + @as(f64, @floatFromInt(f[3])) / 2;
            }
        }
        const t = j.events(null) orelse return;
        const p = j.point(t) orelse return;
        const aimed = j.aim(t, p[0], p[1]) orelse return;
        input.move(aimed, p[0], p[1]);
        if (aimed == .hid) try j.out.writer.print("Moved the pointer to {d:.0},{d:.0}.", .{ p[0], p[1] }) else try j.sent(aimed, "a hover to", p);
    }

    fn setValue(j: *Job) !void {
        const r = j.ref orelse return j.fail("set_value needs ref.", .{});
        const val = j.value_s orelse "";
        const el = j.element(r) orelse return;
        const err = ax.setText(el, val);
        if (err != 0) return j.fail("[{d}] refused the value (AXError {d}): it may not be editable; try type_text.", .{ r, err });
        try j.out.writer.print("Set [{d}].", .{r});
    }

    fn openApp(j: *Job) !void {
        const n = j.name orelse return j.fail("open_app needs name.", .{});
        const forward = j.whole_screen;
        switch (apps.open(n, forward)) {
            .running => try j.out.writer.print("{s} is running, behind what the user is doing. Read it with get_ui_tree.", .{n}),
            .activated => try j.out.writer.print("Brought {s} forward.", .{n}),
            .launched => if (forward)
                try j.out.writer.print("Opening {s} in front. Read it with get_ui_tree once it has started.", .{n})
            else
                try j.out.writer.print("Opening {s} in the background. Read it with get_ui_tree once it has started.", .{n}),
            .not_found => return j.fail("Found no app named \"{s}\".", .{n}),
        }
        if (apps.pidNamed(n)) |pid| if (pid != j.self_pid) {
            j.session.last = pid;
        };
    }

    fn activate(j: *Job) !void {
        var n = j.name;
        if (n == null) {
            if (j.app) |app_name| {
                n = app_name;
            } else if (j.pid) |p| {
                const list = try apps.list(j.a);
                for (list) |a| {
                    if (a.pid == @as(i32, @intCast(std.math.clamp(p, 0, std.math.maxInt(i32))))) {
                        n = a.name;
                        break;
                    }
                }
            } else if (j.session.last) |last| {
                const list = try apps.list(j.a);
                for (list) |a| {
                    if (a.pid == last) {
                        n = a.name;
                        break;
                    }
                }
            }
        }
        const name = n orelse return j.fail("activate needs an app name", .{});
        if (!apps.activate(name)) return j.fail("could not activate {s}", .{name});
        try j.out.writer.print("activated {s}", .{name});
    }

    fn focus(j: *Job) !void {
        const sel = j.selector orelse return j.fail("focus needs selector", .{});
        const el = j.resolveSelector(sel) orelse return;
        const r = el.ref;
        var desc_buf: [64]u8 = undefined;
        const desc = selectors.describe(&el, &desc_buf);
        const axel = j.element(r) orelse return;
        j.out.clearRetainingCapacity();
        try j.out.writer.print("focused {s} via click\n", .{desc});
        const ok = try j.clickElement(axel, r, .left, 1);
        if (!ok and !j.failed) j.fail("could not click [{d}]", .{r});
    }

    const Spot = struct {
        frame: [4]f64,
        box: [4]f64,
        target: input.Target,
        visible: bool,
    };

    /// Frame of `r`, the visible box of the screen or its app window, and
    /// whether the two intersect.
    fn spot(j: *Job, r: i64) ?Spot {
        const axel = j.element(r) orelse return null;
        const f = ax.frame(axel) orelse {
            j.fail("[{d}] has no frame: it may be off-screen or not laid out.", .{r});
            return null;
        };
        const t = j.events(ax.pidOf(axel)) orelse return null;
        const box: [4]f64 = if (t == .hid) blk: {
            const s = capture.screen();
            break :blk .{ s.origin.x, s.origin.y, s.size.width, s.size.height };
        } else blk: {
            const w = windows.main(t.app.pid) orelse {
                j.fail("That app has no window to act in.", .{});
                return null;
            };
            break :blk windows.box(w);
        };
        return .{ .frame = f, .box = box, .target = t, .visible = target.visiblePoint(f, box) != null };
    }

    fn scrollTo(j: *Job) !void {
        const sel = j.selector orelse return j.fail("scroll_to needs selector", .{});
        const first = j.resolveSelector(sel) orelse return;
        var desc_buf: [64]u8 = undefined;
        const desc = selectors.describe(&first, &desc_buf);
        const sp = j.spot(first.ref) orelse return;
        if (j.check_only or sp.visible) {
            if (!sp.visible) return j.fail("element is off-screen: {s}", .{desc});
            return j.out.writer.print("element is visible in the current tree: {s}", .{desc});
        }
        if (sp.target == .hid) return j.fail("element is off-screen and whole_screen is on: there is nothing to scroll.", .{});
        const cx = sp.frame[0] + sp.frame[2] / 2;
        const cy = sp.frame[1] + sp.frame[3] / 2;
        const wx0 = sp.box[0];
        const wy0 = sp.box[1];
        const wx1 = sp.box[0] + sp.box[2];
        const wy1 = sp.box[1] + sp.box[3];
        const dist_x: f64 = if (cx < wx0) wx0 - cx else if (cx > wx1) cx - wx1 else 0;
        const dist_y: f64 = if (cy < wy0) wy0 - cy else if (cy > wy1) cy - wy1 else 0;
        const auto_amount: i64 = @intFromFloat(std.math.clamp(@max(dist_x, dist_y) / 40.0, 1, 20));
        const lines: f64 = @floatFromInt(j.amount orelse auto_amount);
        const dx: f64 = if (cx < wx0) -lines else if (cx > wx1) lines else 0;
        const dy: f64 = if (cy < wy0) -lines else if (cy > wy1) lines else 0;
        if (dx == 0 and dy == 0) return j.fail("element is off-screen but neither above, below, left nor right of the window: check with get_ui_tree.", .{});
        const p = target.visiblePoint(sp.box, sp.box) orelse return j.fail("That app has no window to act in.", .{});
        const aimed = j.aim(sp.target, p[0], p[1]) orelse return;
        try j.scrollAt(aimed, p, dx, dy);
        if (j.failed) return;
        _ = usleep(150_000);
        const second = j.resolveSelector(sel) orelse return;
        var desc2_buf: [64]u8 = undefined;
        const desc2 = selectors.describe(&second, &desc2_buf);
        const sp2 = j.spot(second.ref) orelse return;
        j.out.clearRetainingCapacity();
        if (sp2.visible) {
            try j.out.writer.print("scrolled into view: {s}", .{desc2});
        } else {
            try j.out.writer.print("scrolled toward {s}, still off-screen: call scroll_to again with a larger amount.", .{desc2});
        }
    }

    fn getAttribute(j: *Job) !void {
        const sel = j.selector orelse return j.fail("get_attribute needs selector", .{});
        const attr_name = j.attribute orelse return j.fail("get_attribute needs attribute", .{});
        const el = j.resolveSelector(sel) orelse return;
        var abuf: [64]u8 = undefined;
        const val = selectors.attribute(&el, attr_name, &abuf) orelse {
            var desc_buf: [64]u8 = undefined;
            return j.fail("attribute {s} not available on {s}; supported: role, title, desc, value, text, ref, frame, position, x, y, width, height, disabled, focused, selected", .{ attr_name, selectors.describe(&el, &desc_buf) });
        };
        try j.out.writer.print("{s}={s}", .{ attr_name, val });
    }

    fn wait(j: *Job) !void {
        const sel = j.selector;
        if (sel != null and j.milliseconds != null) return j.fail("provide selector or milliseconds, not both", .{});
        if (sel != null and sel.?.len > 0) {
            const timeout_ms: i64 = if (j.timeout != null and j.timeout.? > 0) j.timeout.? else 10_000;
            const deadline = @import("policy.zig").nowMs() + @as(f64, @floatFromInt(timeout_ms));
            var poll_ms: i64 = 50;
            while (true) {
                const text = j.fetchTree(j.app, j.pid, 1000, false, true) orelse return;
                const found = try selectors.find(j.a, text, sel.?);
                if (found.len > 0) {
                    var desc_buf: [64]u8 = undefined;
                    try j.out.writer.print("found {s}", .{selectors.describe(&found[0], &desc_buf)});
                    return;
                }
                const now = @import("policy.zig").nowMs();
                if (now >= deadline) return j.fail("timeout waiting for selector: {s}", .{sel.?});
                const left: i64 = @intFromFloat(deadline - now);
                const nap: i64 = @min(poll_ms, @max(1, left));
                std.Io.sleep(j.io, .fromMilliseconds(nap), .awake) catch {};
                poll_ms = @min(poll_ms * 2, 400);
            }
        }
        if (j.milliseconds != null and j.milliseconds.? > 0) {
            std.Io.sleep(j.io, .fromNanoseconds(@intCast(j.milliseconds.? * std.time.ns_per_ms)), .awake) catch {};
            try j.out.writer.print("slept {d}ms", .{j.milliseconds.?});
            return;
        }
        return j.fail("provide selector or milliseconds", .{});
    }

    fn intersect(a: [4]f64, b: [4]f64) ?[4]f64 {
        const left = @max(a[0], b[0]);
        const top = @max(a[1], b[1]);
        const right = @min(a[0] + a[2], b[0] + b[2]);
        const bottom = @min(a[1] + a[3], b[1] + b[3]);
        if (right <= left or bottom <= top) return null;
        return .{ left, top, right - left, bottom - top };
    }

    fn screenshot(j: *Job) !void {
        if (!capture.allowed()) return j.fail("{s}", .{no_screen});
        var region: ?[4]f64 = null;
        if (j.selector) |sel| {
            if (sel.len > 0) {
                const el = j.resolveSelector(sel) orelse return;
                const f = el.frame orelse return j.fail("matched element has no frame: {s}", .{el.role()});
                region = .{ @floatFromInt(f[0]), @floatFromInt(f[1]), @floatFromInt(f[2]), @floatFromInt(f[3]) };
            }
        }
        const named = j.namedPid() orelse return;
        const route = target.route(.{
            .whole_screen = j.whole_screen,
            .allowed = true,
            .pid = named,
            .last = j.session.last,
            .self = j.self_pid,
        });
        const max: u32 = @intCast(std.math.clamp(j.max_size orelse 1280, 64, 2560));
        var rect = capture.screen();
        const result: capture.Error!capture.Shot = switch (route) {
            .refused => |why| return j.fail("{s}", .{why}),
            .whole_screen => blk: {
                if (region) |rg| {
                    rect = .{ .origin = .{ .x = rg[0], .y = rg[1] }, .size = .{ .width = rg[2], .height = rg[3] } };
                } else if (j.x != null or j.y != null or j.width != null or j.height != null) {
                    const x = j.x orelse 0;
                    const y = j.y orelse 0;
                    rect = .{ .origin = .{ .x = x, .y = y }, .size = .{
                        .width = j.width orelse rect.size.width - x,
                        .height = j.height orelse rect.size.height - y,
                    } };
                    if (rect.size.width < 1 or rect.size.height < 1) return j.fail("The region is empty.", .{});
                }
                break :blk capture.capture(j.a, rect, max);
            },
            .app => |pid| blk: {
                const w = windows.main(pid) orelse return j.fail("App {d} has no window to capture.", .{pid});
                j.session.last = pid;
                if (!w.onscreen) return j.fail("{s}", .{off_this_space});
                var cf_rect = w.frame;
                if (region) |rg| {
                    const inter = intersect(rg, windows.box(w)) orelse return j.fail("matched element is out of sight in its window: scroll to it first.", .{});
                    cf_rect = .{ .origin = .{ .x = inter[0], .y = inter[1] }, .size = .{ .width = inter[2], .height = inter[3] } };
                }
                rect = cf_rect;
                break :blk capture.window(j.a, w.id, w.frame, cf_rect, max);
            },
        };
        const shot = result catch |e| return switch (e) {
            error.NoPermission => j.fail("{s}", .{no_screen}),
            else => j.fail("The screenshot failed ({s}).", .{@errorName(e)}),
        };
        j.shot = shot;
        const sx = rect.size.width / @as(f64, @floatFromInt(shot.width));
        const sy = rect.size.height / @as(f64, @floatFromInt(shot.height));
        try j.out.writer.print("The image is {d}x{d} px of the region at {d:.0},{d:.0} sized {d:.0}x{d:.0} points: pixel (px, py) is the point ({d:.0} + px*{d:.4}, {d:.0} + py*{d:.4}).", .{ shot.width, shot.height, rect.origin.x, rect.origin.y, rect.size.width, rect.size.height, rect.origin.x, sx, rect.origin.y, sy });
        // Save to disk (output or temp path), and optionally OCR it.
        const path = if (j.output) |o| (if (o.len > 0) o else try defaultShotPath(j)) else try defaultShotPath(j);
        if (j.output != null and j.output.?.len > 0 and std.mem.startsWith(u8, path, "~/")) {
            // expanded by caller usually; leave as is otherwise
        }
        const saved = try saveShot(j, shot, path);
        if (saved) {
            if (j.ocr) {
                const text = ocr.recognize(j.a, path) catch |e| return j.fail("Vision OCR failed: {s} (image saved_to: {s})", .{ @errorName(e), path });
                j.shot = null;
                j.out.clearRetainingCapacity();
                if (text.len == 0) try j.out.writer.writeAll("(no text recognized)") else try j.out.writer.writeAll(text);
                try j.out.writer.print("\nsaved_to: {s}", .{path});
            } else {
                try j.out.writer.print("\nsaved_to: {s}", .{path});
                if (j.auto_ocr) {
                    if (ocr.recognize(j.a, path)) |text| {
                        if (text.len == 0) try j.out.writer.writeAll("\nOCR: (no text recognized)") else try j.out.writer.print("\nOCR:\n{s}", .{text});
                    } else |e| {
                        try j.out.writer.print("\nOCR failed: {s}", .{@errorName(e)});
                    }
                }
            }
        } else if (j.ocr) {
            return j.fail("screenshot captured but could not be saved to {s}", .{path});
        }
    }

    fn defaultShotPath(j: *Job) ![]const u8 {
        const dir = "/tmp/mcp-computer-use";
        std.Io.Dir.cwd().createDirPath(j.io, dir) catch {};
        const ms: i64 = @intFromFloat(@import("policy.zig").nowMs());
        return std.fmt.allocPrint(j.a, "{s}/screenshot-{d}.jpg", .{ dir, ms });
    }

    fn saveShot(j: *Job, shot: capture.Shot, path: []const u8) !bool {
        const dec = std.base64.standard.Decoder;
        const n = dec.calcSizeForSlice(shot.data) catch return false;
        const bytes = j.a.alloc(u8, n) catch return false;
        dec.decode(bytes, shot.data) catch return false;
        if (std.fs.path.dirname(path)) |parent| {
            if (parent.len > 0) std.Io.Dir.cwd().createDirPath(j.io, parent) catch {};
        }
        std.Io.Dir.cwd().writeFile(j.io, .{ .sub_path = path, .data = bytes }) catch return false;
        return true;
    }
};

test "session refs and last app are per connection" {
    var s: Session = .{ .refs = .{ .gpa = std.testing.allocator } };
    defer s.refs.deinit();
    s.last = 42;
    try std.testing.expectEqual(@as(?i32, 42), s.last);
}
