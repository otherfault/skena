const c = @import("skia");
const log = @import("../logger.zig");

var skia_ctx: ?*c.SkenaSkiaContext = null;

pub fn init() !void {
    log.warn("VKCanvas", "Backend Skia Vulkan belum diaktifkan, gunakan .GL", .{});
}

pub fn beginFrame(_: i32, _: i32) bool {
    return false;
}

pub fn endFrame() void {}

pub fn getContext() ?*c.SkenaSkiaContext {
    return skia_ctx;
}

pub fn destroy() void {
    skia_ctx = null;
}
