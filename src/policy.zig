//! Policy switches and the activity log. Stopped refuses everything; input
//! is refused until the user turns it on; the whole screen (real pointer and
//! keyboard, display captures) is refused until they turn that on too.
const std = @import("std");
const otp = @import("otpz");
const gen_server = otp.gen_server;
const tools = @import("tools.zig");
const Allocator = std.mem.Allocator;

pub const Policy = struct {
    stopped: bool = false,
    allow_input: bool = false,
    allow_whole_screen: bool = false,

    pub fn denial(p: Policy, tool: tools.Tool, whole_screen: bool) ?[]const u8 {
        if (p.stopped) return "computer-use is stopped: the user pressed Stop. Wait for them to resume it.";
        if (tool.kind() == .act and !p.allow_input)
            return "Input is off in computer-use: you may look (list_apps, get_ui_tree, screenshot) but not act. Ask the user to turn on \"Allow input\".";
        if (whole_screen and !p.allow_whole_screen and tool != .list_apps and tool != .get_ui_tree)
            return "The whole screen is off in computer-use: work inside one app (leave out whole_screen). If that can't work, ask the user to turn on \"Allow whole screen\".";
        return null;
    }
};

pub const Status = enum { running, ok, failed, denied };

pub const Entry = struct {
    seq: u64,
    tool: tools.Tool,
    status: Status = .running,
    at: f64,
    ms: f32 = 0,
    summary_buf: [96]u8 = undefined,
    summary_len: u8 = 0,
    detail_buf: [120]u8 = undefined,
    detail_len: u8 = 0,

    pub fn summary(e: *const Entry) []const u8 {
        return e.summary_buf[0..e.summary_len];
    }
    pub fn detail(e: *const Entry) []const u8 {
        return e.detail_buf[0..e.detail_len];
    }
};

pub const Log = struct {
    pub const capacity = 200;
    entries: [capacity]Entry = undefined,
    len: usize = 0,
    head: usize = 0,
    next_seq: u64 = 1,
    calls: u64 = 0,
    denied: u64 = 0,

    pub fn add(l: *Log, tool: tools.Tool, summary: []const u8, at: f64) u64 {
        const seq = l.next_seq;
        l.next_seq += 1;
        l.calls += 1;
        const slot = if (l.len < capacity) blk: {
            l.len += 1;
            break :blk l.len - 1;
        } else blk: {
            const s = l.head;
            l.head = (l.head + 1) % capacity;
            break :blk s;
        };
        l.entries[slot] = .{ .seq = seq, .tool = tool, .at = at };
        const n = clip(&l.entries[slot].summary_buf, summary);
        l.entries[slot].summary_len = @intCast(n);
        return seq;
    }

    pub fn finish(l: *Log, seq: u64, status: Status, detail: []const u8, now: f64) void {
        const e = l.find(seq) orelse return;
        e.status = status;
        if (status == .denied) l.denied += 1;
        e.ms = @floatCast(@max(0, (now - e.at) * 1000));
        e.detail_len = @intCast(clip(&e.detail_buf, detail));
    }

    pub fn find(l: *Log, seq: u64) ?*Entry {
        for (l.entries[0..l.len]) |*e| if (e.seq == seq) return e;
        return null;
    }

    pub fn newest(l: *Log, i: usize) ?*const Entry {
        if (i >= l.len) return null;
        const oldest_first = l.len - 1 - i;
        return &l.entries[(l.head + oldest_first) % l.len];
    }

    pub fn clear(l: *Log) void {
        l.len = 0;
        l.head = 0;
    }
};

fn clip(buf: []u8, s: []const u8) usize {
    const ell = "…";
    var n = s.len;
    var cut = false;
    if (n > buf.len) {
        n = buf.len - ell.len;
        while (n > 0 and (s[n] & 0xc0) == 0x80) n -= 1;
        cut = true;
    }
    for (s[0..n], 0..) |ch, i| buf[i] = if (ch == '\n' or ch == '\r' or ch == '\t') ' ' else ch;
    if (cut) {
        @memcpy(buf[n..][0..ell.len], ell);
        n += ell.len;
    }
    return n;
}

const Timespec = extern struct { sec: i64, nsec: i64 };
extern "c" fn clock_gettime(clk_id: c_int, tp: *Timespec) c_int;
pub fn nowMs() f64 {
    var ts: Timespec = undefined;
    if (clock_gettime(6, &ts) != 0) return 0;
    return @as(f64, @floatFromInt(ts.sec)) * 1000.0 + @as(f64, @floatFromInt(ts.nsec)) / 1e6;
}

pub const PolicyServer = struct {
    pub const State = struct {
        alloc: Allocator,
        policy: Policy = .{},
        log: Log = .{},
    };

    pub const Args = struct {
        allow_input: bool = false,
        allow_whole_screen: bool = false,
    };

    pub const Request = union(enum) {
        begin: struct { tool: []const u8, whole_screen: bool, summary: []const u8 },
        finish: struct { seq: u64, ok: bool, detail: []const u8 },
        status_json: void,
        stop: void,
        @"resume": void,
        input: bool,
        screen: bool,
        log_clear: void,
    };

    pub const Reply = union(enum) {
        begin_result: struct { denied: []const u8, started: u64 },
        status: []const u8,
        ok: void,
    };

    pub fn init_ctx(alloc: Allocator, ctx: *gen_server.Context, args: Args) !State {
        try ctx.node.registerName(ctx.selfPid(), "cu_policy");
        var st: State = .{ .alloc = alloc };
        st.policy.allow_input = args.allow_input;
        st.policy.allow_whole_screen = args.allow_whole_screen;
        return st;
    }

    pub fn handle_call(state: *State, ctx: *gen_server.Context, from: otp.Pid, ref: otp.Ref, req: Request) !gen_server.CallAction(Reply) {
        _ = from;
        _ = ref;
        switch (req) {
            .begin => |b| {
                const tool = tools.Tool.parse(b.tool) orelse tools.Tool.list_apps;
                if (state.policy.denial(tool, b.whole_screen)) |why| {
                    const seq = state.log.add(tool, b.summary, nowMs());
                    state.log.finish(seq, .denied, why, nowMs());
                    return .{ .reply = .{ .begin_result = .{ .denied = why, .started = 0 } } };
                }
                const seq = state.log.add(tool, b.summary, nowMs());
                return .{ .reply = .{ .begin_result = .{ .denied = "", .started = seq } } };
            },
            .finish => |f| {
                state.log.finish(f.seq, if (f.ok) .ok else .failed, f.detail, nowMs());
                return .{ .reply = .{ .ok = {} } };
            },
            .status_json => return .{ .reply = .{ .status = try buildStatusJson(ctx, state) } },
            .stop => {
                state.policy.stopped = true;
                return .{ .reply = .{ .status = try buildStatusJson(ctx, state) } };
            },
            .@"resume" => {
                state.policy.stopped = false;
                return .{ .reply = .{ .status = try buildStatusJson(ctx, state) } };
            },
            .input => |on| {
                state.policy.allow_input = on;
                return .{ .reply = .{ .status = try buildStatusJson(ctx, state) } };
            },
            .screen => |on| {
                state.policy.allow_whole_screen = on;
                return .{ .reply = .{ .status = try buildStatusJson(ctx, state) } };
            },
            .log_clear => {
                state.log.clear();
                return .{ .reply = .{ .status = try buildStatusJson(ctx, state) } };
            },
        }
    }

    fn buildStatusJson(ctx: *gen_server.Context, state: *State) ![]const u8 {
        const a = ctx.alloc();
        var out: std.Io.Writer.Allocating = .init(a);
        defer out.deinit();
        const w = &out.writer;
        try w.print("{{\"stopped\":{},\"allow_input\":{},\"allow_whole_screen\":{},\"calls\":{d},\"denied\":{d},\"entries\":[", .{
            state.policy.stopped,
            state.policy.allow_input,
            state.policy.allow_whole_screen,
            state.log.calls,
            state.log.denied,
        });
        var i: usize = 0;
        while (state.log.newest(i)) |e| : (i += 1) {
            if (i > 0) try w.writeByte(',');
            try w.print("{{\"seq\":{d},\"tool\":\"{s}\",\"status\":\"{s}\",\"ms\":{d:.0},\"summary\":", .{
                e.seq,
                @tagName(e.tool),
                @tagName(e.status),
                e.ms,
            });
            try std.json.Stringify.encodeJsonString(e.summary(), .{}, w);
            try w.writeAll(",\"detail\":");
            try std.json.Stringify.encodeJsonString(e.detail(), .{}, w);
            try w.writeByte('}');
        }
        try w.writeAll("]}");
        return try a.dupe(u8, out.written());
    }
};

pub const PolicySrv = gen_server.Server(PolicyServer);

test "stopped refuses everything; input waits for the user" {
    var p: Policy = .{};
    try std.testing.expect(p.denial(.get_ui_tree, false) == null);
    try std.testing.expect(p.denial(.click, false) != null);
    p.allow_input = true;
    try std.testing.expect(p.denial(.click, false) == null);
    p.stopped = true;
    try std.testing.expect(p.denial(.screenshot, false) != null);
    try std.testing.expect(p.denial(.click, false) != null);
}

test "the whole screen waits for the user, one app doesn't" {
    var p: Policy = .{ .allow_input = true };
    try std.testing.expect(p.denial(.screenshot, false) == null);
    try std.testing.expect(p.denial(.click, false) == null);
    try std.testing.expect(p.denial(.screenshot, true) != null);
    try std.testing.expect(p.denial(.click, true) != null);
    try std.testing.expect(p.denial(.press_key, true) != null);
    try std.testing.expect(p.denial(.get_ui_tree, true) == null);
    p.allow_whole_screen = true;
    try std.testing.expect(p.denial(.screenshot, true) == null);
    try std.testing.expect(p.denial(.click, true) == null);
    p.allow_input = false;
    try std.testing.expect(p.denial(.click, true) != null);
}

test "the log keeps the newest calls, clipped to a line" {
    var l: Log = .{};
    const first = l.add(.click, "a\nb", 1);
    l.finish(first, .ok, "pressed", 1.25);
    try std.testing.expectEqualStrings("a b", l.newest(0).?.summary());
    try std.testing.expectEqual(@as(f32, 250), l.newest(0).?.ms);
    const long: [200]u8 = @splat('x');
    for (0..Log.capacity + 5) |i| _ = l.add(.scroll, &long, @floatFromInt(i));
    try std.testing.expectEqual(@as(usize, Log.capacity), l.len);
    try std.testing.expect(l.find(first) == null);
    const e = l.newest(0).?;
    try std.testing.expectEqual(l.next_seq - 1, e.seq);
    try std.testing.expect(std.mem.endsWith(u8, e.summary(), "…"));
    try std.testing.expect(e.summary().len <= 96);
    try std.testing.expectEqual(l.next_seq - Log.capacity, l.newest(Log.capacity - 1).?.seq);
}
