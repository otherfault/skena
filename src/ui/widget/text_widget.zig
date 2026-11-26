const std = @import("std");
const style = @import("../../graphics/style.zig");
const Canvas = @import("../../graphics/canvas.zig");
const Widget = @import("widget.zig").Widget;

pub const TextWidget = struct {
    text_buf: [513]u8 = @splat(0),
    text_len: usize = 0,

    typeface_buf: [65]u8 = @splat(0),
    typeface_len: usize = 0,

    font_size: f32 = 16.0,
    color: style.Color = style.Color.fromHex(0xFFFFFF),

    explicit_width: bool = false,
    explicit_height: bool = false,

    cached_blob: ?Canvas.TextBlob = null,
    cached_width: i32 = 0,
    cached_font_gen: u32 = 0,
    blob_dirty: bool = true,

    pub fn setText(self: *TextWidget, value: []const u8) void {
        const n = @min(value.len, self.text_buf.len - 1);
        @memcpy(self.text_buf[0..n], value[0..n]);
        self.text_buf[n] = 0;
        self.text_len = n;
        self.blob_dirty = true;
    }

    pub fn setTypeface(self: *TextWidget, name: []const u8) void {
        const n = @min(name.len, self.typeface_buf.len - 1);
        if (self.typeface_len == n and std.mem.eql(u8, self.typeface_buf[0..n], name[0..n])) {
            return;
        }
        @memcpy(self.typeface_buf[0..n], name[0..n]);
        self.typeface_buf[n] = 0;
        self.typeface_len = n;
        self.blob_dirty = true;
    }

    pub fn setFontSize(self: *TextWidget, size: f32) void {
        if (self.font_size != size) {
            self.font_size = size;
            self.blob_dirty = true;
        }
    }

    pub fn getText(self: *const TextWidget) [:0]const u8 {
        return self.text_buf[0..self.text_len :0];
    }

    pub fn getTypeface(self: *const TextWidget) [:0]const u8 {
        return self.typeface_buf[0..self.typeface_len :0];
    }

    /// Membangun ulang SkTextBlob hanya jika teks, typeface, ukuran font, atau font registry berubah
    pub fn syncCache(self: *TextWidget) bool {
        const cur_gen = Canvas.getFontGeneration();
        if (!self.blob_dirty and self.cached_font_gen == cur_gen) {
            return false;
        }

        if (self.cached_blob) |old_blob| {
            Canvas.destroyTextBlob(old_blob);
            self.cached_blob = null;
        }

        self.cached_font_gen = cur_gen;
        self.blob_dirty = false;

        if (self.text_len == 0) {
            const changed = (self.cached_width != 0);
            self.cached_width = 0;
            return changed;
        }

        var measured_w: f32 = 0.0;
        self.cached_blob = Canvas.createTextBlob(
            self.getText(),
            self.getTypeface(),
            self.font_size,
            &measured_w,
        );

        const next_w: i32 = if (measured_w > 0.0)
            @intFromFloat(@ceil(measured_w))
        else
            @intFromFloat(@ceil(@as(f32, @floatFromInt(self.text_len)) * self.font_size * 0.55));

        const changed = (self.cached_width != next_w);
        self.cached_width = next_w;
        return changed;
    }

    pub fn measureWidth(self: *TextWidget) i32 {
        _ = self.syncCache();
        return self.cached_width;
    }

    pub fn measureHeight(self: *const TextWidget) i32 {
        if (self.text_len == 0) return 0;
        return @intFromFloat(@ceil(self.font_size * 1.3));
    }

    /// Implementasi kontrak `measure` pada WidgetBehavior
    pub fn measureAndSyncOwner(self: *TextWidget, owner: *Widget) void {
        _ = self.syncCache();
        if (!self.explicit_width) {
            owner.width = self.measureWidth() + @as(i32, @intFromFloat(@ceil(owner.padding.horizontalTotal())));
        }
        if (!self.explicit_height) {
            owner.height = self.measureHeight() + @as(i32, @intFromFloat(@ceil(owner.padding.verticalTotal())));
        }
    }

    pub fn render(self: *TextWidget, x: f32, y: f32) void {
        if (self.text_len == 0) return;
        _ = self.syncCache();

        if (self.cached_blob) |blob| {
            Canvas.drawTextBlob(blob, x, y + self.font_size, self.color);
        } else {
            Canvas.drawText(
                self.getText(),
                self.getTypeface(),
                x,
                y + self.font_size,
                self.font_size,
                self.color,
            );
        }
    }

    pub fn deinit(self: *TextWidget) void {
        if (self.cached_blob) |old_blob| {
            Canvas.destroyTextBlob(old_blob);
            self.cached_blob = null;
        }
    }
};
