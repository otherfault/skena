const c = @import("skia");
const log = @import("../logger.zig");

var skia_ctx: ?*c.SkenaSkiaContext = null;

pub fn init() !void {
    if (skia_ctx != null) return;

    skia_ctx = c.skia_gl_create() orelse {
        log.err("GLCanvas", "Gagal membuat konteks Skia OpenGL!");
        return error.SkiaGLInitFailed;
    };
    log.info("GLCanvas", "Skia GPU OpenGL context siap");
}

pub fn beginFrame(width: i32, height: i32) bool {
    const ctx = skia_ctx orelse return false;
    return c.skia_gl_begin_frame(ctx, width, height);
}

/// Skala logical/CSS px ke pixel framebuffer. Dipanggil sebelum widget digambar.
pub fn setContentScale(scale: f32) void {
    if (skia_ctx) |ctx| c.skia_set_content_scale(ctx, scale);
}

pub fn endFrame() void {
    if (skia_ctx) |ctx| {
        c.skia_gl_end_frame(ctx);
    }
}

pub fn getContext() ?*c.SkenaSkiaContext {
    return skia_ctx;
}

pub fn destroy() void {
    if (skia_ctx) |ctx| {
        c.skia_gl_destroy(ctx);
        skia_ctx = null;
        log.info("GLCanvas", "Skia GPU OpenGL context dihancurkan");
    }
}
