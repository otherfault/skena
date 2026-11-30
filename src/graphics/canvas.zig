const std = @import("std");
const c = @import("skia");
const style = @import("style.zig");
const gl_canvas = @import("gl_canvas.zig");
const vk_canvas = @import("vk_canvas.zig");
const fileutils = @import("../fileutils.zig");

pub const Backend = enum { GL, Vulkan };
pub const SkiaImage = c.SkenaSkiaImage;
pub const OffscreenSurface = *c.SkenaOffscreen;
pub const TextBlob = *c.SkenaTextBlob;

var active_backend: Backend = .GL;
var font_generation: u32 = 1;
var content_scale: f32 = 1.0;

fn activeContext() ?*c.SkenaSkiaContext {
    return switch (active_backend) {
        .GL => gl_canvas.getContext(),
        .Vulkan => vk_canvas.getContext(),
    };
}

pub fn init(backend: Backend) !void {
    active_backend = backend;
    switch (backend) {
        .GL => try gl_canvas.init(),
        .Vulkan => try vk_canvas.init(),
    }
    _ = initDefaultFont();
}

/// `width`/`height` adalah ukuran framebuffer physical (pixel), bukan unit layout.
pub fn beginFrame(width: i32, height: i32) bool {
    return switch (active_backend) {
        .GL => gl_canvas.beginFrame(width, height),
        .Vulkan => vk_canvas.beginFrame(width, height),
    };
}

/// 1 unit layout = 1 logical/CSS px. Skia menggambar pada framebuffer physical
/// dengan skala ini, sehingga ukuran fisik widget sama di desktop dan mobile.
pub fn setContentScale(value: f32) void {
    if (!(value > 0.0)) return;
    content_scale = value;
    gl_canvas.setContentScale(value);
}

pub fn getContentScale() f32 {
    return content_scale;
}

pub fn endFrame() void {
    switch (active_backend) {
        .GL => gl_canvas.endFrame(),
        .Vulkan => vk_canvas.endFrame(),
    }
}

pub fn clear(col: style.Color) void {
    if (activeContext()) |ctx| {
        c.skia_clear(ctx, col.r, col.g, col.b, col.a);
    }
}

pub fn clearRect(x: f32, y: f32, w: f32, h: f32) void {
    if (activeContext()) |ctx| {
        c.skia_clear_rect(ctx, x, y, w, h);
    }
}

pub fn drawRect(x: f32, y: f32, w: f32, h: f32, st: style.Style) void {
    const ctx = activeContext() orelse return;
    const r = st.border_radius;
    const fill = st.fill_color;
    const brd = st.border_color;

    c.skia_draw_rect(
        ctx,
        x,
        y,
        w,
        h,
        r.top_left,
        r.top_right,
        r.bottom_right,
        r.bottom_left,
        fill.r,
        fill.g,
        fill.b,
        fill.a,
        st.border_width,
        brd.r,
        brd.g,
        brd.b,
        brd.a,
    );
}

pub fn save() void {
    if (activeContext()) |ctx| c.skia_save(ctx);
}

pub fn restore() void {
    if (activeContext()) |ctx| c.skia_restore(ctx);
}

pub fn translate(dx: f32, dy: f32) void {
    if (activeContext()) |ctx| c.skia_translate(ctx, dx, dy);
}

pub fn scale(sx: f32, sy: f32) void {
    if (activeContext()) |ctx| c.skia_scale(ctx, sx, sy);
}

pub fn rotate(degrees: f32) void {
    if (activeContext()) |ctx| c.skia_rotate(ctx, degrees);
}

pub fn saveLayerAlpha(x: f32, y: f32, w: f32, h: f32, alpha: u8) void {
    if (activeContext()) |ctx| c.skia_save_layer_alpha(ctx, x, y, w, h, alpha);
}

pub fn clipRect(x: f32, y: f32, w: f32, h: f32) void {
    if (activeContext()) |ctx| c.skia_clip_rect(ctx, x, y, w, h);
}

// --- Font, Named Typeface & TextBlob Cache ---

pub fn getFontGeneration() u32 {
    return font_generation;
}

pub fn loadFont(name: [:0]const u8, font_path: [:0]const u8) bool {
    const ctx = activeContext() orelse return false;
    if (c.skia_load_font(ctx, name.ptr, font_path.ptr)) {
        font_generation +%= 1;
        return true;
    }
    return false;
}

pub fn loadDefaultFont(font_path: [:0]const u8) bool {
    return loadFont("default", font_path);
}

pub fn loadDefaultFontFromMemory(bytes: []const u8) bool {
    if (bytes.len == 0) return false;
    const ctx = activeContext() orelse return false;
    if (c.skia_load_default_font_memory(ctx, bytes.ptr, bytes.len)) {
        font_generation +%= 1;
        return true;
    }
    return false;
}

fn loadBundledFont(path: [*:0]const u8) bool {
    if (fileutils.loadFile(path)) |font_file| {
        defer font_file.deinit();
        return loadDefaultFontFromMemory(font_file.bytes());
    } else |_| {}
    return false;
}

pub fn initDefaultFont() bool {
    const ctx = activeContext() orelse return false;
    if (c.skia_load_system_fallback_font(ctx)) {
        font_generation +%= 1;
        return true;
    }

    // Android tidak punya path font sistem yang dikenal Skia, dan aset APK
    // bukan file filesystem biasa. Baca font bawaan lewat SDL lalu daftarkan
    // dari memori supaya Text/Input tetap terlihat.
    if (loadBundledFont("assets/fonts/Roboto.ttf")) return true;
    // Di Android root aset APK tidak memakai prefix `assets/`.
    if (loadBundledFont("fonts/Roboto.ttf")) return true;

    return false;
}

pub fn drawText(text: [:0]const u8, typeface: [:0]const u8, x: f32, y: f32, size: f32, col: style.Color) void {
    const ctx = activeContext() orelse return;
    c.skia_draw_text(ctx, text.ptr, typeface.ptr, x, y, size, col.r, col.g, col.b, col.a);
}

pub fn measureText(text: [:0]const u8, typeface: [:0]const u8, size: f32) f32 {
    const ctx = activeContext() orelse return 0;
    return c.skia_measure_text(ctx, text.ptr, typeface.ptr, size);
}

pub fn createTextBlob(text: [:0]const u8, typeface: [:0]const u8, size: f32, out_width: ?*f32) ?TextBlob {
    const ctx = activeContext() orelse return null;
    return c.skia_create_text_blob(ctx, text.ptr, typeface.ptr, size, out_width);
}

pub fn destroyTextBlob(blob: TextBlob) void {
    c.skia_destroy_text_blob(blob);
}

pub fn drawTextBlob(blob: TextBlob, x: f32, y: f32, col: style.Color) void {
    const ctx = activeContext() orelse return;
    c.skia_draw_text_blob(ctx, blob, x, y, col.r, col.g, col.b, col.a);
}

// --- Image ---

pub fn decodeImage(bytes: []const u8) ?*SkiaImage {
    if (bytes.len == 0) return null;
    return c.skia_decode_image(bytes.ptr, bytes.len);
}

pub fn destroyImage(img: *SkiaImage) void {
    c.skia_destroy_image(img);
}

pub fn drawImage(img: *SkiaImage, x: f32, y: f32, w: f32, h: f32, radius: f32) void {
    const ctx = activeContext() orelse return;
    c.skia_draw_image(ctx, img, x, y, w, h, radius);
}

// --- Offscreen Rendering ---

/// `width`/`height` dalam unit logis; surface dibuat seukuran pixel framebuffer
/// supaya teks/widget tidak blur saat digambar dengan content_scale > 1.
pub fn createOffscreen(width: i32, height: i32) ?OffscreenSurface {
    const ctx = activeContext() orelse return null;
    const physical_w: i32 = @intFromFloat(@ceil(@as(f32, @floatFromInt(width)) * content_scale));
    const physical_h: i32 = @intFromFloat(@ceil(@as(f32, @floatFromInt(height)) * content_scale));
    return c.skia_offscreen_create(ctx, @max(1, physical_w), @max(1, physical_h));
}

pub fn destroyOffscreen(surface: OffscreenSurface) void {
    c.skia_offscreen_destroy(surface);
}

pub fn beginOffscreen(surface: OffscreenSurface) bool {
    const ctx = activeContext() orelse return false;
    c.skia_offscreen_begin(ctx, surface);
    return true;
}

pub fn endOffscreen() void {
    const ctx = activeContext() orelse return;
    c.skia_offscreen_end(ctx);
}

pub fn drawOffscreen(surface: OffscreenSurface, x: f32, y: f32) void {
    const ctx = activeContext() orelse return;
    c.skia_offscreen_draw(ctx, surface, x, y);
}

pub fn destroy() void {
    switch (active_backend) {
        .GL => gl_canvas.destroy(),
        .Vulkan => vk_canvas.destroy(),
    }
}
