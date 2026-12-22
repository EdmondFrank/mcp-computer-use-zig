//! Minimal Objective-C runtime binding for AppKit, Foundation, ScreenCaptureKit
//! and Vision. No C shims; objc_msgSend is called with each selector's real
//! signature.
const std = @import("std");
const builtin = @import("builtin");

pub const Object = *opaque {};
pub const SEL = *opaque {};
pub const Class = *opaque {};
pub const BOOL = bool;
pub const NSInteger = isize;
pub const NSUInteger = usize;

pub const CGPoint = extern struct { x: f64 = 0, y: f64 = 0 };
pub const CGSize = extern struct { width: f64 = 0, height: f64 = 0 };
pub const CGRect = extern struct { origin: CGPoint = .{}, size: CGSize = .{} };

extern "c" fn objc_getClass(name: [*:0]const u8) ?Class;
extern "c" fn sel_registerName(name: [*:0]const u8) SEL;
extern "c" fn objc_msgSend() void;
extern "c" fn objc_autoreleasePoolPush() ?*anyopaque;
extern "c" fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

pub fn class(comptime name: [:0]const u8) Class {
    return objc_getClass(name) orelse std.debug.panic("objc: no class {s}", .{name});
}

pub fn lookupClass(comptime name: [:0]const u8) ?Class {
    return objc_getClass(name);
}

pub fn sel(name: [:0]const u8) SEL {
    return sel_registerName(name);
}

/// Sends `selector` to `target` with `args` (a tuple of concrete C ABI types).
pub fn msg(comptime R: type, target: anytype, selector: [:0]const u8, args: anytype) R {
    const Args = @TypeOf(args);
    const info = @typeInfo(Args).@"struct";
    const params = comptime blk: {
        var p: [info.field_types.len + 2]type = undefined;
        p[0] = @TypeOf(target);
        p[1] = SEL;
        for (info.field_types, 0..) |t, i| p[i + 2] = t;
        break :blk p;
    };
    const F = @Fn(&params, &@splat(.{}), R, .{ .@"callconv" = .c });
    const f: *const F = if (comptime builtin.cpu.arch == .x86_64 and @sizeOf(R) > 16)
        @ptrCast(&objc_msgSend_stret)
    else
        @ptrCast(&objc_msgSend);
    return @call(.auto, f, .{ target, sel(selector) } ++ args);
}

extern "c" fn objc_msgSend_stret() void;

pub fn alloc(comptime class_name: [:0]const u8) Object {
    return msg(Object, class(class_name), "alloc", .{});
}

pub fn new(comptime class_name: [:0]const u8) Object {
    return msg(Object, class(class_name), "new", .{});
}

pub fn release(obj: ?Object) void {
    if (obj) |o| msg(void, o, "release", .{});
}

pub fn retain(obj: Object) Object {
    return msg(Object, obj, "retain", .{});
}

pub fn autorelease(obj: Object) Object {
    return msg(Object, obj, "autorelease", .{});
}

pub const Pool = struct {
    handle: ?*anyopaque,
    pub fn push() Pool {
        return .{ .handle = objc_autoreleasePoolPush() };
    }
    pub fn pop(p: Pool) void {
        objc_autoreleasePoolPop(p.handle);
    }
};

/// An autoreleased NSString from UTF-8 bytes (including embedded NULs).
pub fn nsString(s: []const u8) Object {
    const cls = class("NSString");
    if (s.len == 0) return msg(Object, cls, "string", .{});
    const str = msg(?Object, alloc("NSString"), "initWithBytes:length:encoding:", .{ s.ptr, s.len, @as(NSUInteger, 4) }) orelse
        msg(Object, cls, "string", .{});
    return autorelease(str);
}

/// The UTF-8 bytes of an NSString, valid while the string lives.
pub fn fromNSString(str: ?Object) []const u8 {
    const s = str orelse return "";
    const p = msg(?[*:0]const u8, s, "UTF8String", .{}) orelse return "";
    return std.mem.span(p);
}

// libdispatch + blocks for ScreenCaptureKit completion handlers.
pub const dispatch_queue_t = *opaque {};
pub extern "c" fn dispatch_semaphore_create(value: isize) dispatch_queue_t;
pub extern "c" fn dispatch_semaphore_wait(sem: dispatch_queue_t, timeout: u64) isize;
pub extern "c" fn dispatch_semaphore_signal(sem: dispatch_queue_t) isize;
pub extern "c" fn dispatch_release(obj: *anyopaque) void;
pub extern "c" fn dispatch_time(when: u64, delta: i64) u64;
pub const DISPATCH_TIME_NOW: u64 = 0;

extern "c" var _NSConcreteStackBlock: opaque {};

pub const BlockDescriptor = extern struct { reserved: usize = 0, size: usize };

/// A block carrying one context pointer and up to two object/pointer arguments.
pub fn Block2(comptime Ctx: type, comptime A0: type, comptime A1: type) type {
    return extern struct {
        isa: *anyopaque,
        flags: i32 = 0,
        reserved: i32 = 0,
        invoke: *const anyopaque,
        descriptor: *const BlockDescriptor,
        ctx: *Ctx,

        const Self = @This();
        const descriptor_value: BlockDescriptor = .{ .size = @sizeOf(Self) };

        pub fn init(ctx: *Ctx, comptime func: fn (*Ctx, A0, A1) void) Self {
            const Trampoline = struct {
                fn f(b: *const Self, a: A0, c: A1) callconv(.c) void {
                    func(b.ctx, a, c);
                }
            };
            return .{
                .isa = @ptrCast(&_NSConcreteStackBlock),
                .invoke = @ptrCast(&Trampoline.f),
                .descriptor = &descriptor_value,
                .ctx = ctx,
            };
        }
    };
}

pub fn emptyDictionary() Object {
    return msg(Object, class("NSDictionary"), "dictionary", .{});
}

pub fn arrayWithObject(obj: Object) Object {
    return msg(Object, class("NSArray"), "arrayWithObject:", .{obj});
}
