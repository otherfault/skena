const std = @import("std");
const qjs = @import("qjs");
const sdl = @import("sdl3");
const style = @import("../../graphics/style.zig");
const Canvas = @import("../../graphics/canvas.zig");
const window = @import("../../platform/window.zig");
const widget_pool = @import("widget_pool.zig");
const runtime = @import("../../dsl/runtime.zig");
const popup = @import("../text_selection_popup.zig");
const widget_mod = @import("widget.zig");
const Widget = widget_mod.Widget;
const Rect = widget_mod.Rect;

pub const VisualLine = struct {
    byte_start: usize,
    byte_end: usize,
    hard_break: bool,
};

pub const TextWidget = struct {
    text_buf: std.ArrayListUnmanaged(u8) = .empty,
    lines: std.ArrayListUnmanaged(VisualLine) = .empty,

    typeface_buf: [65]u8 = @splat(0),
    typeface_len: usize = 0,

    font_size: f32 = 16.0,
    color: style.Color = style.Color.fromHex(0xFFFFFF),
    selection_color: style.Color = .{ .r = 56, .g = 189, .b = 248, .a = 95 },

    explicit_width: bool = false,
    explicit_height: bool = false,
    wrap: bool = false,
    selectable: bool = false,

    // State seleksi teks
    is_focused: bool = false,
    is_selecting: bool = false,
    selection_anchor: usize = 0,
    selection_caret: usize = 0,

    // Seleksi via sentuhan (Android mematikan SDL touch->mouse events).
    // TouchDown tidak langsung memilih: tunggu long-press. Kalau jari bergerak
    // lebih dari slop sebelum waktunya, gesture diserahkan ke List.scrollable.
    touch_active: bool = false,
    touch_finger_id: u64 = 0,
    touch_pending: bool = false,
    touch_hold_ms: f32 = 0.0,
    touch_start_x: f32 = 0.0,
    touch_start_y: f32 = 0.0,
    touch_last_x: f32 = 0.0,
    touch_last_y: f32 = 0.0,
    touch_claimed: bool = false,

    on_select: ?qjs.JSValue = null,

    owner_handle: widget_pool.WidgetHandle = .{ .index = 0, .generation = 0 },
    cached_width: i32 = 0,
    cached_font_gen: u32 = 0,
    last_wrap_width: f32 = -1.0,
    lines_dirty: bool = true,

    pub fn setText(self: *TextWidget, value: []const u8) void {
        const allocator = std.heap.page_allocator;
        self.text_buf.clearRetainingCapacity();
        if (value.len > 0) {
            self.text_buf.appendSlice(allocator, value) catch return;
        }
        self.text_buf.ensureTotalCapacity(allocator, self.text_buf.items.len + 1) catch {};
        if (self.text_buf.capacity > self.text_buf.items.len) {
            self.text_buf.items.ptr[self.text_buf.items.len] = 0;
        }

        self.selection_anchor = 0;
        self.selection_caret = 0;
        if (popup.ownsContext(self)) popup.dismiss();
        self.lines_dirty = true;
    }

    pub fn setWrap(self: *TextWidget, enabled: bool) void {
        if (self.wrap != enabled) {
            self.wrap = enabled;
            self.lines_dirty = true;
        }
    }

    pub fn setSelectable(self: *TextWidget, enabled: bool) void {
        if (self.selectable != enabled) {
            self.selectable = enabled;
            if (!enabled) {
                self.is_focused = false;
                self.is_selecting = false;
                self.touch_active = false;
                if (popup.ownsContext(self)) popup.dismiss();
                self.selection_anchor = 0;
                self.selection_caret = 0;
            }
        }
    }

    pub fn setTypeface(self: *TextWidget, name: []const u8) void {
        const n = @min(name.len, self.typeface_buf.len - 1);
        if (self.typeface_len == n and std.mem.eql(u8, self.typeface_buf[0..n], name[0..n])) {
            return;
        }
        @memcpy(self.typeface_buf[0..n], name[0..n]);
        self.typeface_buf[n] = 0;
        self.typeface_len = n;
        self.lines_dirty = true;
    }

    pub fn setFontSize(self: *TextWidget, size: f32) void {
        if (self.font_size != size) {
            self.font_size = size;
            self.lines_dirty = true;
        }
    }

    pub fn getText(self: *const TextWidget) [:0]const u8 {
        if (self.text_buf.items.len == 0) return "";
        return self.text_buf.items.ptr[0..self.text_buf.items.len :0];
    }

    pub fn getTypeface(self: *const TextWidget) [:0]const u8 {
        return self.typeface_buf[0..self.typeface_len :0];
    }

    pub fn lineHeight(self: *const TextWidget) f32 {
        return @ceil(self.font_size * 1.3);
    }

    pub fn hasSelection(self: *const TextWidget) bool {
        return self.selectable and self.selection_anchor != self.selection_caret;
    }

    pub fn selectionRange(self: *const TextWidget) ?struct { start: usize, end: usize } {
        if (!self.hasSelection()) return null;
        return .{
            .start = @min(self.selection_anchor, self.selection_caret),
            .end = @max(self.selection_anchor, self.selection_caret),
        };
    }

    pub const SelectionKey = struct {
        start: usize = 0,
        end: usize = 0,
    };

    pub fn selectionKey(self: *const TextWidget) SelectionKey {
        const sel = self.selectionRange() orelse return .{};
        return .{ .start = sel.start, .end = sel.end };
    }

    fn selectedSlice(self: *const TextWidget) []const u8 {
        const sel = self.selectionRange() orelse return "";
        if (sel.start >= self.text_buf.items.len or sel.end > self.text_buf.items.len or sel.start >= sel.end) return "";
        return self.text_buf.items[sel.start..sel.end];
    }

    fn emitSelection(self: *TextWidget, cx: *qjs.JSContext) void {
        const cb = self.on_select orelse return;
        if (!qjs.JS_IsFunction(cx, cb)) return;

        const cb_copy = qjs.JS_DupValue(cx, cb);
        defer qjs.JS_FreeValue(cx, cb_copy);

        const slice = self.selectedSlice();
        const str_val = if (slice.len == 0)
            qjs.JS_NewString(cx, "")
        else
            qjs.JS_NewStringLen(cx, slice.ptr, slice.len);
        defer qjs.JS_FreeValue(cx, str_val);

        var argv = [_]qjs.JSValue{str_val};
        const res = qjs.JS_Call(cx, cb_copy, runtime.JS_UNDEFINED, 1, &argv);
        if (res.tag == qjs.JS_TAG_EXCEPTION) {
            runtime.handleException(cx, "<text-select-event>");
        }
        qjs.JS_FreeValue(cx, res);
    }

    pub fn emitSelectionIfChanged(self: *TextWidget, cx: ?*qjs.JSContext, before: SelectionKey) void {
        const after = self.selectionKey();
        if (before.start != after.start or before.end != after.end) {
            if (cx) |c| self.emitSelection(c);
        }
    }

    fn measureSliceWidth(self: *const TextWidget, start: usize, end: usize) f32 {
        const clamped_end = @min(end, self.text_buf.items.len);
        if (start >= clamped_end) return 0.0;

        const saved = self.text_buf.items.ptr[clamped_end];
        self.text_buf.items.ptr[clamped_end] = 0;
        defer self.text_buf.items.ptr[clamped_end] = saved;

        const sub_z: [:0]const u8 = self.text_buf.items.ptr[start..clamped_end :0];
        const w = Canvas.measureText(sub_z, self.getTypeface(), self.font_size);
        return if (w > 0.0) w else @as(f32, @floatFromInt(clamped_end - start)) * self.font_size * 0.55;
    }

    fn findFitEnd(self: *const TextWidget, line_start: usize, para_end: usize, max_w: f32) usize {
        const buf = self.text_buf.items;
        const first_next = nextUtf8Boundary(buf, line_start);
        if (first_next >= para_end) return para_end;

        if (self.measureSliceWidth(line_start, para_end) <= max_w) {
            return para_end;
        }

        const est_bytes: usize = @intFromFloat(@max(1.0, max_w / @max(4.0, self.font_size * 0.55)));
        var candidate = @min(para_end, line_start + est_bytes);
        while (candidate > first_next and candidate < para_end and (buf[candidate] & 0b1100_0000) == 0b1000_0000) {
            candidate -= 1;
        }
        if (candidate <= first_next) candidate = first_next;

        if (self.measureSliceWidth(line_start, candidate) <= max_w) {
            while (candidate < para_end) {
                const next = nextUtf8Boundary(buf, candidate);
                if (self.measureSliceWidth(line_start, next) > max_w) break;
                candidate = next;
            }
            return candidate;
        } else {
            while (candidate > first_next) {
                candidate = prevUtf8Boundary(buf, candidate);
                if (self.measureSliceWidth(line_start, candidate) <= max_w) break;
            }
            return @max(first_next, candidate);
        }
    }

    pub fn syncLinesForWidth(self: *TextWidget, wrap_w: f32) void {
        const cur_gen = Canvas.getFontGeneration();
        const effective_w = if (self.wrap and wrap_w > 4.0) wrap_w else 0.0;

        if (!self.lines_dirty and
            self.cached_font_gen == cur_gen and
            @abs(self.last_wrap_width - effective_w) < 0.5)
        {
            return;
        }

        self.cached_font_gen = cur_gen;
        self.last_wrap_width = effective_w;
        self.lines_dirty = false;

        const allocator = std.heap.page_allocator;
        self.lines.clearRetainingCapacity();

        const buf = self.text_buf.items;
        if (buf.len == 0) {
            self.cached_width = 0;
            return;
        }

        var max_w: f32 = 0.0;
        var para_start: usize = 0;
        while (para_start <= buf.len) {
            var para_end = para_start;
            while (para_end < buf.len and buf[para_end] != '\n') {
                para_end += 1;
            }
            const has_nl = (para_end < buf.len and buf[para_end] == '\n');

            if (para_start == para_end or effective_w <= 0.0) {
                const lw = self.measureSliceWidth(para_start, para_end);
                if (lw > max_w) max_w = lw;
                self.lines.append(allocator, .{
                    .byte_start = para_start,
                    .byte_end = para_end,
                    .hard_break = has_nl,
                }) catch break;
            } else {
                var line_start = para_start;
                while (line_start < para_end) {
                    const fit_end = self.findFitEnd(line_start, para_end, effective_w);
                    if (fit_end >= para_end) {
                        const lw = self.measureSliceWidth(line_start, para_end);
                        if (lw > max_w) max_w = lw;
                        self.lines.append(allocator, .{
                            .byte_start = line_start,
                            .byte_end = para_end,
                            .hard_break = has_nl,
                        }) catch break;
                        break;
                    }

                    var break_pos = fit_end;
                    if (buf[fit_end] == ' ' or buf[fit_end] == '\t') {
                        while (break_pos < para_end and (buf[break_pos] == ' ' or buf[break_pos] == '\t')) {
                            break_pos = nextUtf8Boundary(buf, break_pos);
                        }
                    } else {
                        var scan = fit_end;
                        while (scan > line_start) {
                            const prev = prevUtf8Boundary(buf, scan);
                            if (buf[prev] == ' ' or buf[prev] == '\t') {
                                break_pos = scan;
                                break;
                            }
                            scan = prev;
                        }
                    }

                    const lw = self.measureSliceWidth(line_start, break_pos);
                    if (lw > max_w) max_w = lw;
                    const is_last_piece = (break_pos >= para_end);
                    self.lines.append(allocator, .{
                        .byte_start = line_start,
                        .byte_end = break_pos,
                        .hard_break = if (is_last_piece) has_nl else false,
                    }) catch break;
                    line_start = break_pos;
                }
            }

            if (!has_nl) break;
            para_start = para_end + 1;
        }

        self.cached_width = @intFromFloat(@ceil(max_w));
    }

    pub fn measureWidth(self: *TextWidget) i32 {
        self.syncLinesForWidth(0.0);
        return self.cached_width;
    }

    pub fn measureHeight(self: *const TextWidget) i32 {
        if (self.text_buf.items.len == 0) return 0;
        const count = @max(1, self.lines.items.len);
        return @intFromFloat(@ceil(@as(f32, @floatFromInt(count)) * self.lineHeight()));
    }

    /// Implementasi kontrak `measure` pada WidgetBehavior
    pub fn measureAndSyncOwner(self: *TextWidget, owner: *Widget) void {
        self.owner_handle = owner.handle;

        const known_inner_w: f32 = if (self.wrap and owner.width > 0)
            @max(1.0, @as(f32, @floatFromInt(owner.width)) - owner.padding.horizontalTotal())
        else
            0.0;

        self.syncLinesForWidth(known_inner_w);

        if (!self.explicit_width and owner.width <= 0) {
            owner.width = self.cached_width + @as(i32, @intFromFloat(@ceil(owner.padding.horizontalTotal())));
        }
        if (!self.explicit_height) {
            owner.height = self.measureHeight() + @as(i32, @intFromFloat(@ceil(owner.padding.verticalTotal())));
        }
    }

    fn drawLineSlice(self: *const TextWidget, start: usize, end: usize, x: f32, baseline_y: f32) void {
        if (start >= end or end > self.text_buf.items.len) return;
        const saved = self.text_buf.items.ptr[end];
        self.text_buf.items.ptr[end] = 0;
        defer self.text_buf.items.ptr[end] = saved;

        const sub_z: [:0]const u8 = self.text_buf.items.ptr[start..end :0];
        Canvas.drawText(sub_z, self.getTypeface(), x, baseline_y, self.font_size, self.color);
    }

    pub fn renderClipped(self: *TextWidget, clip: Rect) void {
        if (clip.isEmpty() or self.text_buf.items.len == 0) return;

        var draw_x = clip.x;
        var draw_y = clip.y;
        var inner_w = clip.w;

        if (widget_pool.get(self.owner_handle)) |owner| {
            draw_x = owner.x + owner.padding.left;
            draw_y = owner.y + owner.padding.top;
            inner_w = @max(0.0, @as(f32, @floatFromInt(owner.width)) - owner.padding.horizontalTotal());

            if (self.wrap and inner_w > 4.0) {
                self.syncLinesForWidth(inner_w);
                if (!self.explicit_height) {
                    const next_h = self.measureHeight() + @as(i32, @intFromFloat(@ceil(owner.padding.verticalTotal())));
                    if (owner.height != next_h) {
                        owner.height = next_h;
                        owner.markLayoutDirty();
                    }
                }
            } else {
                self.syncLinesForWidth(0.0);
            }
        } else {
            self.syncLinesForWidth(if (self.wrap) inner_w else 0.0);
        }

        Canvas.save();
        defer Canvas.restore();
        Canvas.clipRect(clip.x, clip.y, clip.w, clip.h);

        const line_h = self.lineHeight();
        const sel_opt = self.selectionRange();

        for (self.lines.items, 0..) |ln, i| {
            const line_top = draw_y + @as(f32, @floatFromInt(i)) * line_h;
            if (line_top + line_h < clip.y or line_top > clip.y + clip.h) continue;

            if (sel_opt) |sel| {
                const line_max_offset = if (ln.hard_break) ln.byte_end + 1 else ln.byte_end;
                if (sel.end > ln.byte_start and sel.start < line_max_offset) {
                    const s0 = @max(sel.start, ln.byte_start);
                    const s1 = @min(sel.end, ln.byte_end);
                    const x0 = draw_x + self.measureSliceWidth(ln.byte_start, s0);
                    var x1 = draw_x + self.measureSliceWidth(ln.byte_start, s1);
                    if (sel.end > ln.byte_end and ln.hard_break) x1 += 6.0;
                    Canvas.drawRect(x0, line_top, @max(2.0, x1 - x0), line_h, .{
                        .fill_color = self.selection_color,
                    });
                }
            }

            self.drawLineSlice(ln.byte_start, ln.byte_end, draw_x, line_top + self.font_size);
        }
    }

    fn hitTestPoint(self: *TextWidget, owner: *const Widget, px: f32, py: f32) usize {
        const inner_w = @max(0.0, @as(f32, @floatFromInt(owner.width)) - owner.padding.horizontalTotal());
        self.syncLinesForWidth(if (self.wrap) inner_w else 0.0);

        const buf = self.text_buf.items;
        if (buf.len == 0 or self.lines.items.len == 0) return 0;

        const local_x = px - (owner.x + owner.transform.tx) - owner.padding.left;
        const local_y = py - (owner.y + owner.transform.ty) - owner.padding.top;
        const line_h = self.lineHeight();
        const raw_idx: isize = @intFromFloat(@floor(local_y / @max(1.0, line_h)));
        const max_idx: isize = @intCast(self.lines.items.len - 1);
        const line_idx: usize = @intCast(std.math.clamp(raw_idx, 0, max_idx));

        const ln = self.lines.items[line_idx];
        if (local_x <= 0.0 or ln.byte_start >= ln.byte_end) return ln.byte_start;

        var idx = ln.byte_start;
        var prev_w: f32 = 0.0;
        while (idx < ln.byte_end) {
            const next = nextUtf8Boundary(buf, idx);
            const cur_w = self.measureSliceWidth(ln.byte_start, next);
            if (local_x < (prev_w + cur_w) * 0.5) return idx;
            prev_w = cur_w;
            idx = next;
        }
        return ln.byte_end;
    }

    pub fn copySelectionToClipboard(self: *const TextWidget) void {
        const sel = self.selectionRange() orelse return;
        const slice = self.text_buf.items[sel.start..sel.end];
        if (slice.len == 0) return;

        const allocator = std.heap.page_allocator;
        const z_copy = allocator.allocSentinel(u8, slice.len, 0) catch return;
        defer allocator.free(z_copy);
        @memcpy(z_copy, slice);
        _ = sdl.SDL_SetClipboardText(z_copy.ptr);
    }

    fn selectionPointFor(self: *TextWidget, owner: *const Widget, index: usize) popup.Point {
        const draw_x = owner.x + owner.padding.left + owner.transform.tx;
        const draw_y = owner.y + owner.padding.top + owner.transform.ty;
        const inner_w = @max(0.0, @as(f32, @floatFromInt(owner.width)) - owner.padding.horizontalTotal());
        self.syncLinesForWidth(if (self.wrap and inner_w > 4.0) inner_w else 0.0);

        const line_h = self.lineHeight();
        const buf = self.text_buf.items;
        var idx = std.math.clamp(index, 0, buf.len);
        if (idx > 0 and idx < buf.len and (buf[idx] & 0b1100_0000) == 0b1000_0000) {
            idx = prevUtf8Boundary(buf, idx);
        }

        var line_idx: usize = 0;
        var x = draw_x;
        for (self.lines.items, 0..) |ln, i| {
            line_idx = i;
            x = draw_x + self.measureSliceWidth(ln.byte_start, std.math.clamp(idx, ln.byte_start, ln.byte_end));
            if (idx <= ln.byte_end) break;
        }
        return .{
            .x = x,
            .y = draw_y + @as(f32, @floatFromInt(line_idx + 1)) * line_h,
        };
    }

    fn selectionHandlePoints(self: *TextWidget) ?popup.HandlePair {
        const owner = widget_pool.get(self.owner_handle) orelse return null;
        const sel = self.selectionRange() orelse return null;
        return .{
            .start = self.selectionPointFor(owner, sel.start),
            .end = self.selectionPointFor(owner, sel.end),
        };
    }

    fn handlePositions(ctx: ?*anyopaque) ?popup.HandlePair {
        const self: *TextWidget = @ptrCast(@alignCast(ctx orelse return null));
        return self.selectionHandlePoints();
    }

    fn handleMove(ctx: ?*anyopaque, cx: *qjs.JSContext, kind: popup.HandleKind, x: f32, y: f32) void {
        const self: *TextWidget = @ptrCast(@alignCast(ctx orelse return));
        const owner = widget_pool.get(self.owner_handle) orelse return;
        const before = self.selectionKey();
        defer self.emitSelectionIfChanged(cx, before);

        const idx = self.hitTestPoint(owner, x, y);
        switch (kind) {
            .start => {
                self.selection_anchor = @min(idx, self.selection_caret);
            },
            .end => {
                self.selection_caret = @max(idx, self.selection_anchor);
            },
        }
        owner.markPaintDirty();
        self.repositionPopup(owner);
    }

    fn selectionAnchorPoint(self: *TextWidget, owner: *const Widget) popup.Point {
        const sel = self.selectionRange() orelse return .{};
        return self.selectionPointFor(owner, sel.end);
    }

    fn repositionPopup(self: *TextWidget, owner: *Widget) void {
        if (!popup.isActive()) return;
        const p = self.selectionAnchorPoint(owner);
        popup.reposition(p.x, p.y, window.getWidth(), window.getHeight());
    }

    fn maybeShowSelectionPopup(self: *TextWidget, owner: *Widget) void {
        if (!self.hasSelection()) {
            popup.dismiss();
            return;
        }
        const p = self.selectionAnchorPoint(owner);
        popup.show(p.x, p.y, window.getWidth(), window.getHeight(), .{
            .context = self,
            .copy = popupCopy,
            .select_all = popupSelectAll,
            .editable = false,
            .handle_callbacks = .{
                .get_positions = handlePositions,
                .move = handleMove,
            },
        });
    }

    fn popupCopy(ctx: ?*anyopaque, _: *qjs.JSContext) void {
        const self: *const TextWidget = @ptrCast(@alignCast(ctx orelse return));
        self.copySelectionToClipboard();
        popup.dismiss();
    }

    fn popupSelectAll(ctx: ?*anyopaque, cx: *qjs.JSContext) void {
        const self: *TextWidget = @ptrCast(@alignCast(ctx orelse return));
        const before = self.selectionKey();
        const owner = widget_pool.get(self.owner_handle) orelse return;
        self.selectAll();
        owner.markPaintDirty();
        self.maybeShowSelectionPopup(owner);
        self.emitSelectionIfChanged(cx, before);
    }

    fn selectAll(self: *TextWidget) void {
        self.selection_anchor = 0;
        self.selection_caret = self.text_buf.items.len;
    }

    pub fn update(self: *TextWidget, cx: *qjs.JSContext, dt_ms: f32) void {
        if (!self.touch_pending) return;

        const tp = window.getTouch(self.touch_finger_id) orelse {
            self.cancelTouchPending();
            return;
        };
        self.touch_last_x = tp.x;
        self.touch_last_y = tp.y;

        if (@abs(tp.x - self.touch_start_x) > TOUCH_SLOP_PX or
            @abs(tp.y - self.touch_start_y) > TOUCH_SLOP_PX)
        {
            self.cancelTouchPending();
            return;
        }

        self.touch_hold_ms += dt_ms;
        if (self.touch_hold_ms < TOUCH_LONG_PRESS_MS) return;

        self.touch_pending = false;
        self.touch_active = true;
        self.touch_claimed = true;
        popup.claimTouch(self.touch_finger_id);

        const owner = widget_pool.get(self.owner_handle) orelse return;
        const before = self.selectionKey();
        defer self.emitSelectionIfChanged(cx, before);

        self.is_focused = true;
        self.is_selecting = true;
        const idx = self.hitTestPoint(owner, tp.x, tp.y);
        self.selectWordAt(idx);
        owner.markPaintDirty();
        self.maybeShowSelectionPopup(owner);
    }

    fn cancelTouchPending(self: *TextWidget) void {
        self.touch_pending = false;
        self.touch_active = false;
        if (self.touch_claimed) {
            popup.releaseTouch(self.touch_finger_id);
            self.touch_claimed = false;
        }
    }

    fn selectWordAt(self: *TextWidget, index: usize) void {
        const buf = self.text_buf.items;
        if (buf.len == 0) {
            self.selection_anchor = 0;
            self.selection_caret = 0;
            return;
        }

        var pos = std.math.clamp(index, 0, buf.len);
        if (pos > 0 and pos < buf.len and (buf[pos] & 0b1100_0000) == 0b1000_0000) {
            pos = prevUtf8Boundary(buf, pos);
        }

        var start = pos;
        while (start > 0) {
            const prev = prevUtf8Boundary(buf, start);
            if (isWordSeparator(buf[prev])) break;
            start = prev;
        }
        var end = pos;
        while (end < buf.len) {
            if (isWordSeparator(buf[end])) break;
            end = nextUtf8Boundary(buf, end);
        }
        if (end == start) end = @min(buf.len, nextUtf8Boundary(buf, start));

        self.selection_anchor = start;
        self.selection_caret = end;
    }

    pub fn handleEvent(self: *TextWidget, owner: *Widget, cx: *qjs.JSContext, ev: window.AppEvent) bool {
        if (!self.selectable) return false;
        self.owner_handle = owner.handle;

        const before_selection = self.selectionKey();
        defer self.emitSelectionIfChanged(cx, before_selection);

        switch (ev) {
            .PointerDown => |p| {
                if (owner.contains(p.x, p.y)) {
                    const idx = self.hitTestPoint(owner, p.x, p.y);
                    self.is_focused = true;
                    self.is_selecting = true;
                    self.selection_anchor = idx;
                    self.selection_caret = idx;
                    owner.markPaintDirty();
                    return true;
                } else if (self.is_focused or self.hasSelection()) {
                    self.is_focused = false;
                    self.is_selecting = false;
                    popup.dismiss();
                    self.selection_anchor = 0;
                    self.selection_caret = 0;
                    owner.markPaintDirty();
                }
                return false;
            },
            .PointerMove => |p| {
                if (self.is_selecting) {
                    const idx = self.hitTestPoint(owner, p.x, p.y);
                    if (self.selection_caret != idx) {
                        self.selection_caret = idx;
                        owner.markPaintDirty();
                    }
                    return true;
                }
                return false;
            },
            .PointerUp => {
                if (self.is_selecting) {
                    self.is_selecting = false;
                    self.maybeShowSelectionPopup(owner);
                    return true;
                }
                return false;
            },
            .TouchDown => |t| {
                if (owner.contains(t.x, t.y)) {
                    self.cancelTouchPending();
                    self.touch_pending = true;
                    self.touch_active = false;
                    self.touch_finger_id = t.finger_id;
                    self.touch_hold_ms = 0.0;
                    self.touch_start_x = t.x;
                    self.touch_start_y = t.y;
                    self.touch_last_x = t.x;
                    self.touch_last_y = t.y;
                    // Tidak langsung memilih. List.scrollable bebas memakai
                    // gesture ini sampai long-press benar-benar terjadi.
                    return true;
                } else if (self.is_focused or self.hasSelection()) {
                    self.cancelTouchPending();
                    self.is_focused = false;
                    self.is_selecting = false;
                    popup.dismiss();
                    self.selection_anchor = 0;
                    self.selection_caret = 0;
                    owner.markPaintDirty();
                }
                return false;
            },
            .TouchMove => |t| {
                if (t.finger_id != self.touch_finger_id) return false;
                if (self.touch_pending) {
                    self.touch_last_x = t.x;
                    self.touch_last_y = t.y;
                    if (@abs(t.x - self.touch_start_x) > TOUCH_SLOP_PX or
                        @abs(t.y - self.touch_start_y) > TOUCH_SLOP_PX)
                    {
                        self.cancelTouchPending();
                    }
                    return false;
                }
                if (self.touch_active and self.is_selecting) {
                    const idx = self.hitTestPoint(owner, t.x, t.y);
                    if (self.selection_caret != idx) {
                        self.selection_caret = idx;
                        owner.markPaintDirty();
                        self.repositionPopup(owner);
                    }
                    return true;
                }
                return false;
            },
            .TouchUp, .TouchCancel => |t| {
                if (t.finger_id != self.touch_finger_id) return false;
                if (self.touch_pending) {
                    self.cancelTouchPending();
                    // Tap biasa membersihkan seleksi lama.
                    if (self.hasSelection()) {
                        self.selection_anchor = 0;
                        self.selection_caret = 0;
                        owner.markPaintDirty();
                    }
                    self.is_focused = false;
                    popup.dismiss();
                    return ev == .TouchUp;
                }
                if (self.touch_active and self.is_selecting) {
                    self.touch_active = false;
                    self.is_selecting = false;
                    if (self.touch_claimed) {
                        popup.releaseTouch(t.finger_id);
                        self.touch_claimed = false;
                    }
                    self.maybeShowSelectionPopup(owner);
                    return true;
                }
                return false;
            },
            .KeyDown => |key_ev| {
                if (!self.is_focused) return false;
                const has_ctrl_or_gui = (key_ev.mod & (sdl.SDL_KMOD_CTRL | sdl.SDL_KMOD_GUI)) != 0;
                if (has_ctrl_or_gui and key_ev.keycode == @as(i32, @intCast(sdl.SDLK_C))) {
                    self.copySelectionToClipboard();
                    return true;
                }
                if (has_ctrl_or_gui and key_ev.keycode == @as(i32, @intCast(sdl.SDLK_A))) {
                    self.selection_anchor = 0;
                    self.selection_caret = self.text_buf.items.len;
                    owner.markPaintDirty();
                    self.maybeShowSelectionPopup(owner);
                    return true;
                }
                return false;
            },
            else => return false,
        }
    }

    fn freeJsSlot(cx: ?*qjs.JSContext, slot: *?qjs.JSValue) void {
        if (slot.*) |val| {
            if (cx) |c| qjs.JS_FreeValue(c, val);
            slot.* = null;
        }
    }

    pub fn deinit(self: *TextWidget, allocator: std.mem.Allocator, cx: ?*qjs.JSContext) void {
        _ = allocator;
        if (popup.ownsContext(self)) popup.dismiss();
        freeJsSlot(cx, &self.on_select);
        const page_allocator = std.heap.page_allocator;
        self.text_buf.deinit(page_allocator);
        self.lines.deinit(page_allocator);
    }
};

const TOUCH_LONG_PRESS_MS: f32 = 350.0;
const TOUCH_SLOP_PX: f32 = 10.0;

fn isWordSeparator(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r' or
        ch == '.' or ch == ',' or ch == ';' or ch == ':' or
        ch == '!' or ch == '?' or ch == '(' or ch == ')' or
        ch == '[' or ch == ']' or ch == '{' or ch == '}' or
        ch == '/' or ch == '\\' or ch == '"' or ch == '\'';
}

fn prevUtf8Boundary(buf: []const u8, index: usize) usize {
    if (index == 0) return 0;
    var i = @min(index, buf.len) - 1;
    while (i > 0 and (buf[i] & 0b1100_0000) == 0b1000_0000) {
        i -= 1;
    }
    return i;
}

fn nextUtf8Boundary(buf: []const u8, index: usize) usize {
    if (index >= buf.len) return buf.len;
    const seq_len = std.unicode.utf8ByteSequenceLength(buf[index]) catch 1;
    return @min(buf.len, index + seq_len);
}
