//! Running apps through NSWorkspace: regular apps with windows, finding one
//! by name/bundle, opening one, and activating it.
const std = @import("std");
const objc = @import("objc.zig");
const Allocator = std.mem.Allocator;

pub const App = struct {
    pid: i32,
    name: []const u8,
    bundle: []const u8,
    active: bool,
};

fn runningApps() objc.Object {
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    return objc.msg(objc.Object, ws, "runningApplications", .{});
}

pub fn list(a: Allocator) ![]App {
    const pool = objc.Pool.push();
    defer pool.pop();
    var out: std.ArrayList(App) = .empty;
    const list_obj = runningApps();
    const n = objc.msg(usize, list_obj, "count", .{});
    for (0..n) |i| {
        const aobj = objc.msg(objc.Object, list_obj, "objectAtIndex:", .{@as(usize, i)});
        if (objc.msg(isize, aobj, "activationPolicy", .{}) != 0) continue;
        const name = objc.fromNSString(objc.msg(?objc.Object, aobj, "localizedName", .{}));
        const bundle = objc.fromNSString(objc.msg(?objc.Object, aobj, "bundleIdentifier", .{}));
        try out.append(a, .{
            .pid = objc.msg(i32, aobj, "processIdentifier", .{}),
            .name = try a.dupe(u8, name),
            .bundle = try a.dupe(u8, bundle),
            .active = objc.msg(bool, aobj, "isActive", .{}),
        });
    }
    return out.toOwnedSlice(a);
}

fn find(name: []const u8) ?objc.Object {
    const list_obj = runningApps();
    const n = objc.msg(usize, list_obj, "count", .{});
    for (0..n) |i| {
        const aobj = objc.msg(objc.Object, list_obj, "objectAtIndex:", .{@as(usize, i)});
        const an = objc.fromNSString(objc.msg(?objc.Object, aobj, "localizedName", .{}));
        const ab = objc.fromNSString(objc.msg(?objc.Object, aobj, "bundleIdentifier", .{}));
        if (std.ascii.eqlIgnoreCase(an, name) or std.ascii.eqlIgnoreCase(ab, name)) return aobj;
    }
    return null;
}

pub fn pidNamed(name: []const u8) ?i32 {
    const pool = objc.Pool.push();
    defer pool.pop();
    const a = find(name) orelse return null;
    return objc.msg(i32, a, "processIdentifier", .{});
}

pub const OpenResult = enum { running, activated, launched, not_found };

/// Launches `name` (or by bundle id) if it isn't running. Only with `forward`
/// does it come in front of the user's work.
pub fn open(name: []const u8, forward: bool) OpenResult {
    const pool = objc.Pool.push();
    defer pool.pop();
    if (find(name)) |a| {
        if (!forward) return .running;
        _ = objc.msg(bool, a, "activateWithOptions:", .{@as(usize, 3)});
        return .activated;
    }
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    var url: ?objc.Object = null;
    if (std.mem.indexOfScalar(u8, name, '.') != null)
        url = objc.msg(?objc.Object, ws, "URLForApplicationWithBundleIdentifier:", .{objc.nsString(name)});
    if (url == null) url = byPath(name);
    const u = url orelse return .not_found;
    const config = objc.msg(objc.Object, objc.class("NSWorkspaceOpenConfiguration"), "configuration", .{});
    objc.msg(void, config, "setActivates:", .{forward});
    var block = objc.Block2(u8, ?objc.Object, ?objc.Object).init(&open_nothing, openDone);
    objc.msg(void, ws, "openApplicationAtURL:configuration:completionHandler:", .{ u, config, @as(*anyopaque, @ptrCast(&block)) });
    return .launched;
}

var open_nothing: u8 = 0;
fn openDone(_: *u8, _: ?objc.Object, _: ?objc.Object) void {}

fn byPath(name: []const u8) ?objc.Object {
    if (name.len == 0 or name.len > 200 or std.mem.indexOfScalar(u8, name, '/') != null) return null;
    const dirs = [_][]const u8{ "/Applications/", "/System/Applications/", "/System/Applications/Utilities/", "/Applications/Utilities/" };
    const fm = objc.msg(objc.Object, objc.class("NSFileManager"), "defaultManager", .{});
    var buf: [300]u8 = undefined;
    for (dirs) |d| {
        const path = std.fmt.bufPrint(&buf, "{s}{s}.app", .{ d, name }) catch continue;
        const ns = objc.nsString(path);
        if (!objc.msg(bool, fm, "fileExistsAtPath:", .{ns})) continue;
        return objc.msg(objc.Object, objc.class("NSURL"), "fileURLWithPath:", .{ns});
    }
    return null;
}

/// Bring `name` to the foreground (activating if running, launching forward
/// if not). Returns false when no such app is running or installed.
pub fn activate(name: []const u8) bool {
    const pool = objc.Pool.push();
    defer pool.pop();
    if (find(name)) |a| {
        // NSApplicationActivateAllWindows | NSApplicationActivateIgnoringOtherApps
        return objc.msg(bool, a, "activateWithOptions:", .{@as(usize, 3)});
    }
    return open(name, true) != .not_found;
}
