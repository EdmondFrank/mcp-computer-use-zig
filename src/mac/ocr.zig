//! Local macOS Vision OCR, called directly through the Objective-C API.
const std = @import("std");
const objc = @import("objc.zig");

pub const Error = error{ OcrFailed, OutOfMemory };

pub fn recognize(gpa: std.mem.Allocator, path: []const u8) Error![]u8 {
    const pool = objc.Pool.push();
    defer pool.pop();
    const url = objc.msg(objc.Object, objc.class("NSURL"), "fileURLWithPath:", .{objc.nsString(path)});
    const handler = objc.msg(?objc.Object, objc.alloc("VNImageRequestHandler"), "initWithURL:options:", .{ url, objc.emptyDictionary() }) orelse return error.OcrFailed;
    const request = objc.msg(objc.Object, objc.alloc("VNRecognizeTextRequest"), "init", .{});
    // VNRequestTextRecognitionLevelAccurate = 0
    objc.msg(void, request, "setRecognitionLevel:", .{@as(objc.NSInteger, 0)});
    objc.msg(void, request, "setUsesLanguageCorrection:", .{true});
    const langs = objc.msg(objc.Object, objc.alloc("NSMutableArray"), "init", .{});
    objc.msg(void, langs, "addObject:", .{objc.nsString("zh-Hans")});
    objc.msg(void, langs, "addObject:", .{objc.nsString("en-US")});
    objc.msg(void, request, "setRecognitionLanguages:", .{langs});
    const requests = objc.arrayWithObject(request);
    var err_obj: ?objc.Object = null;
    const ok = objc.msg(bool, handler, "performRequests:error:", .{ requests, &err_obj });
    if (!ok) return error.OcrFailed;
    var out: std.ArrayList(u8) = .empty;
    const results = objc.msg(?objc.Object, request, "results", .{}) orelse return out.toOwnedSlice(gpa);
    const n = objc.msg(usize, results, "count", .{});
    for (0..n) |i| {
        const obs = objc.msg(objc.Object, results, "objectAtIndex:", .{i});
        const candidates = objc.msg(?objc.Object, obs, "topCandidates:", .{@as(objc.NSUInteger, 1)}) orelse continue;
        const first = objc.msg(?objc.Object, candidates, "firstObject", .{}) orelse continue;
        const str = objc.msg(?objc.Object, first, "string", .{}) orelse continue;
        const text = objc.fromNSString(str);
        if (text.len == 0) continue;
        if (out.items.len > 0) try out.append(gpa, '\n');
        try out.appendSlice(gpa, text);
    }
    return out.toOwnedSlice(gpa);
}
