const std = @import("std");
const qjs = @import("qjs");
const sdl = @import("sdl3");
const style = @import("../../graphics/style.zig");
const Canvas = @import("../../graphics/canvas.zig");
const window = @import("../../platform/window.zig");
const runtime = @import("../../dsl/runtime.zig");
const widget_pool = @import("widget_pool.zig");
const widget_mod = @import("widget.zig");
const popup = @import("../text_selection_popup.zig");
const Widget = widget_mod.Widget;
const Rect = widget_mod.Rect;

pub const ImeType = enum {
    text,
    name,
    email,
    username,
    password,
    number,
};

pub const ImeCapitalization = enum {
    none,
    sentences,
    words,
    letters,
};

/// Menyimpan handle widget Input yang sedang aktif fokus secara global
var focused_input_handle: ?widget_pool.WidgetHandle = null;

pub fn getFocusedHandle() ?widget_pool.WidgetHandle {
    return focused_input_handle;
}

pub fn clearGlobalFocus(cx: ?*qjs.JSContext) void {
    if (focused_input_handle) |h| {
        focused_input_handle = null;
        if (widget_pool.get(h)) |w| {
            if (w.kind == .input) {
                w.kind.input.setFocusedInternal(w, cx, false);
            }
        } else {
            // Handle sudah basi: tetap matikan text input SDL.
            window.stopTextInput();
        }
    }
}

/// Dipanggil widget_pool sebelum benar-benar menghancurkan widget Input.
pub fn clearFocusForHandle(handle: widget_pool.WidgetHandle, cx: ?*qjs.JSContext) void {
    const focused = focused_input_handle orelse return;
    if (focused.index != handle.index or focused.generation != handle.generation) return;

    focused_input_handle = null;
    if (widget_pool.get(focused)) |w| {
        if (w.kind == .input) {
            w.kind.input.setFocusedInternal(w, cx, false);
            return;
        }
    }
    window.stopTextInput();
}

/// Opsional dipanggil dari main.zig saat PointerDown/TouchDown global
pub fn handleGlobalPointerDown(cx: ?*qjs.JSContext, x: f32, y: f32) void {
    const h = focused_input_handle orelse return;
    const w = widget_pool.get(h) orelse {
        focused_input_handle = null;
        return;
    };
    if (!w.visible or !w.contains(x, y)) {
        if (w.kind == .input) {
            const before = w.kind.input.selectionKey();
            w.kind.input.blur(w, cx);
            w.kind.input.emitSelectionIfChanged(cx, before);
        }
    }
}

pub const VisualLine = struct {
    byte_start: usize,
    byte_end: usize,
    hard_break: bool,
};

pub const InputWidget = struct {
    buffer: std.ArrayListUnmanaged(u8) = .empty,
    mask_buffer: std.ArrayListUnmanaged(u8) = .empty,
    lines: std.ArrayListUnmanaged(VisualLine) = .empty,
    placeholder: ?[:0]u8 = null,

    typeface_buf: [65]u8 = @splat(0),
    typeface_len: usize = 0,

    font_size: f32 = 15.0,
    color: style.Color = style.Color.fromHex(0xF8FAFC),
    placeholder_color: style.Color = style.Color.fromHex(0x64748B),
    caret_color: style.Color = style.Color.fromHex(0x38BDF8),
    selection_color: style.Color = .{ .r = 56, .g = 189, .b = 248, .a = 95 },
    focus_border_color: ?style.Color = style.Color.fromHex(0x38BDF8),

    // Backup border saat tidak fokus agar pulih otomatis saat blur
    saved_border_color: ?style.Color = null,
    saved_border_width: f32 = 0.0,

    explicit_width: bool = false,
    explicit_height: bool = false,
    is_multiline: bool = false,
    // Jumlah baris tampilan. `.lines(n)` menyamakan keduanya (setara `rows`
    // lama). Bila berbeda, tinggi Input mengikuti jumlah baris aktif di
    // dalam rentang ini, lalu bergulir setelah mencapai `max_lines`.
    min_lines: usize = 3,
    max_lines: usize = 3,
    is_password: bool = false,
    ime_type: ImeType = .text,
    ime_capitalization: ImeCapitalization = .none,
    ime_autocorrect: bool = true,
    disabled: bool = false,
    read_only: bool = false,
    max_length: ?usize = null,

    is_focused: bool = false,
    caret_index: usize = 0, // Byte offset (selalu di batas UTF-8 valid)
    selection_anchor: ?usize = null,
    preferred_caret_x: ?f32 = null,

    scroll_x: f32 = 0.0,
    scroll_y: f32 = 0.0,

    // State interaksi mouse & touch
    is_pointer_selecting: bool = false,
    touch_active: bool = false,
    touch_dragging: bool = false,
    touch_selecting: bool = false,
    touch_finger_id: u64 = 0,
    touch_start_x: f32 = 0.0,
    touch_start_y: f32 = 0.0,
    touch_last_x: f32 = 0.0,
    touch_last_y: f32 = 0.0,
    touch_start_scroll_x: f32 = 0.0,
    touch_start_scroll_y: f32 = 0.0,
    touch_hold_ms: f32 = 0.0,
    touch_claimed: bool = false,

    blink_timer_ms: f32 = 0.0,
    caret_visible: bool = true,

    // Preedit/composition dari IME. Belum masuk buffer sampai SDL mengirim
    // SDL_TEXTINPUT final, tetapi ditampilkan bergaris bawah di caret.
    composition_buf: [256]u8 = @splat(0),
    composition_len: usize = 0,
    composition_start: i32 = 0,
    composition_length: i32 = 0,

    // Cache layout baris & placeholder
    lines_dirty: bool = true,
    cached_lines_font_gen: u32 = 0,
    last_wrap_width: f32 = -1.0,

    cached_placeholder_blob: ?Canvas.TextBlob = null,
    cached_placeholder_font_gen: u32 = 0,
    placeholder_blob_dirty: bool = true,

    // Cached geometry dari owner Widget
    owner_handle: widget_pool.WidgetHandle = .{ .index = 0, .generation = 0 },
    owner_screen_idx: ?usize = null,
    content_x: f32 = 0.0,
    content_y: f32 = 0.0,
    content_w: f32 = 0.0,
    content_h: f32 = 0.0,

    // QuickJS Callbacks
    on_change: ?qjs.JSValue = null,
    on_submit: ?qjs.JSValue = null,
    on_select: ?qjs.JSValue = null,
    on_focus: ?qjs.JSValue = null,
    on_blur: ?qjs.JSValue = null,

    const CARET_BLINK_INTERVAL_MS: f32 = 530.0;
    const TOUCH_SLOP_PX: f32 = 6.0;
    const TOUCH_LONG_PRESS_MS: f32 = 420.0;
    const DEFAULT_WIDTH: i32 = 220;

    pub fn valueSlice(self: *const InputWidget) []const u8 {
        return self.buffer.items;
    }

    pub fn getTextZ(self: *const InputWidget) [:0]const u8 {
        if (self.buffer.items.len == 0) return "";
        return self.buffer.items.ptr[0..self.buffer.items.len :0];
    }

    pub fn getPlaceholderZ(self: *const InputWidget) [:0]const u8 {
        return self.placeholder orelse "";
    }

    pub fn getTypefaceZ(self: *const InputWidget) [:0]const u8 {
        return self.typeface_buf[0..self.typeface_len :0];
    }

    fn ensureNullTerminated(self: *InputWidget, allocator: std.mem.Allocator) void {
        self.buffer.ensureTotalCapacity(allocator, self.buffer.items.len + 1) catch return;
        self.buffer.items.ptr[self.buffer.items.len] = 0;
    }

    pub fn hasSelection(self: *const InputWidget) bool {
        if (self.selection_anchor) |anchor| {
            return anchor != self.caret_index;
        }
        return false;
    }

    pub fn selectionRange(self: *const InputWidget) ?struct { start: usize, end: usize } {
        const anchor = self.selection_anchor orelse return null;
        if (anchor == self.caret_index) return null;
        return .{
            .start = @min(anchor, self.caret_index),
            .end = @max(anchor, self.caret_index),
        };
    }

    pub const SelectionKey = struct {
        start: usize = 0,
        end: usize = 0,
    };

    pub fn selectionKey(self: *const InputWidget) SelectionKey {
        const sel = self.selectionRange() orelse return .{};
        return .{ .start = sel.start, .end = sel.end };
    }

    fn selectedSlice(self: *const InputWidget) []const u8 {
        const sel = self.selectionRange() orelse return "";
        if (sel.start >= self.buffer.items.len or sel.end > self.buffer.items.len or sel.start >= sel.end) return "";
        return self.buffer.items[sel.start..sel.end];
    }

    fn emitSelection(self: *InputWidget, cx: *qjs.JSContext) void {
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
            runtime.handleException(cx, "<input-select-event>");
        }
        qjs.JS_FreeValue(cx, res);
    }

    pub fn emitSelectionIfChanged(self: *InputWidget, cx: ?*qjs.JSContext, before: SelectionKey) void {
        const after = self.selectionKey();
        if (before.start != after.start or before.end != after.end) {
            if (cx) |c| self.emitSelection(c);
        }
    }

    pub fn clearSelection(self: *InputWidget) void {
        if (self.hasSelection() and popup.ownsContext(self)) popup.dismiss();
        self.selection_anchor = null;
    }

    pub fn selectAll(self: *InputWidget) void {
        self.selection_anchor = 0;
        self.caret_index = self.buffer.items.len;
        self.preferred_caret_x = null;
    }

    pub fn setMultiline(self: *InputWidget, enabled: bool) void {
        const next = enabled and !self.is_password;
        if (self.is_multiline != next) {
            self.is_multiline = next;
            self.scroll_x = 0.0;
            self.scroll_y = 0.0;
            self.lines_dirty = true;
            self.preferred_caret_x = null;
        }
    }

    /// Set jumlah baris tampilan tetap. Ini pengganti `rows` lama.
    pub fn setLines(self: *InputWidget, line_count: usize) void {
        const n = @max(1, line_count);
        self.min_lines = n;
        self.max_lines = n;
    }

    /// Batas bawah tinggi Input (dalam baris). Melebihi batas atas akan
    /// menaikkan `max_lines` supaya rentang tetap valid.
    pub fn setMinLines(self: *InputWidget, line_count: usize) void {
        self.min_lines = @max(1, line_count);
        if (self.max_lines < self.min_lines) self.max_lines = self.min_lines;
    }

    /// Batas atas tinggi Input (dalam baris). Di bawah batas bawah akan
    /// menurunkan `min_lines` supaya rentang tetap valid.
    pub fn setMaxLines(self: *InputWidget, line_count: usize) void {
        self.max_lines = @max(1, line_count);
        if (self.min_lines > self.max_lines) self.min_lines = self.max_lines;
    }

    pub fn setValue(self: *InputWidget, allocator: std.mem.Allocator, text: []const u8) void {
        var slice = text;
        if (self.max_length) |max_len| {
            slice = sliceUpToCodepoints(text, max_len);
        }
        self.buffer.clearRetainingCapacity();
        self.buffer.appendSlice(allocator, slice) catch return;
        self.ensureNullTerminated(allocator);

        // Nilai awal dari JS harus ditampilkan dari awal teks. Kalau caret
        // diletakkan di akhir, ensureCaretVisible() saat layout pertama akan
        // langsung menggulir Input multiline ke bawah dan pengguna merasa
        // geser ke atas "tidak bisa scroll".
        self.caret_index = 0;
        self.scroll_x = 0.0;
        self.scroll_y = 0.0;
        self.clearSelection();
        self.preferred_caret_x = null;
        self.lines_dirty = true;
        self.resetBlink();
        self.ensureCaretVisible();
    }

    pub fn setPlaceholder(self: *InputWidget, allocator: std.mem.Allocator, text: []const u8) void {
        if (self.placeholder) |old| {
            allocator.free(old);
            self.placeholder = null;
        }
        if (text.len > 0) {
            if (allocator.allocSentinel(u8, text.len, 0)) |buf| {
                @memcpy(buf, text);
                self.placeholder = buf;
            } else |_| {
                self.placeholder = null;
            }
        }
        self.placeholder_blob_dirty = true;
    }

    pub fn setTypeface(self: *InputWidget, name: []const u8) void {
        const n = @min(name.len, self.typeface_buf.len - 1);
        if (self.typeface_len == n and std.mem.eql(u8, self.typeface_buf[0..n], name[0..n])) {
            return;
        }
        @memcpy(self.typeface_buf[0..n], name[0..n]);
        self.typeface_buf[n] = 0;
        self.typeface_len = n;
        self.lines_dirty = true;
        self.placeholder_blob_dirty = true;
    }

    pub fn setFontSize(self: *InputWidget, size: f32) void {
        if (self.font_size != size) {
            self.font_size = size;
            self.lines_dirty = true;
            self.placeholder_blob_dirty = true;
        }
    }

    pub fn setPassword(self: *InputWidget, enabled: bool) void {
        if (self.is_password != enabled) {
            self.is_password = enabled;
            if (enabled) {
                self.is_multiline = false;
                self.scroll_y = 0.0;
                self.ime_type = .password;
            } else if (self.ime_type == .password) {
                self.ime_type = .text;
            }
            self.lines_dirty = true;
        }
    }

    pub fn setImeType(self: *InputWidget, kind: ImeType) void {
        self.ime_type = kind;
        self.is_password = (kind == .password);
        if (self.is_password) {
            self.is_multiline = false;
            self.scroll_y = 0.0;
            self.lines_dirty = true;
        }
        if (self.is_focused) self.startIme();
    }

    pub fn setImeCapitalization(self: *InputWidget, value: ImeCapitalization) void {
        self.ime_capitalization = value;
        if (self.is_focused) self.startIme();
    }

    pub fn setImeAutocorrect(self: *InputWidget, enabled: bool) void {
        self.ime_autocorrect = enabled;
        if (self.is_focused) self.startIme();
    }

    pub fn lineHeight(self: *const InputWidget) f32 {
        return @ceil(self.font_size * 1.3);
    }

    fn wrapWidthFor(self: *const InputWidget, owner: *const Widget) f32 {
        _ = self;
        var right_edge = owner.x + @as(f32, @floatFromInt(owner.width));
        if (owner.has_prev_bounds and !owner.prev_clip.isEmpty()) {
            right_edge = @min(right_edge, owner.prev_clip.x + owner.prev_clip.w);
        }
        return @max(0.0, right_edge - owner.x - owner.padding.left - owner.padding.right);
    }

    pub fn measureDefaultHeight(self: *InputWidget, owner: *Widget) i32 {
        const line_h = self.lineHeight();
        var visible_lines: usize = 1;
        if (self.is_multiline) {
            self.syncLinesWithWidth(self.wrapWidthFor(owner));
            visible_lines = @max(self.min_lines, @min(self.lines.items.len, self.max_lines));
        }
        const total = line_h * @as(f32, @floatFromInt(visible_lines)) + owner.padding.verticalTotal();
        return @intFromFloat(@ceil(@max(line_h, total)));
    }

    fn syncContentViewport(self: *InputWidget, owner: *const Widget) void {
        self.content_x = owner.x + owner.padding.left;
        self.content_y = owner.y + owner.padding.top;

        var right_edge = owner.x + @as(f32, @floatFromInt(owner.width));
        var bottom_edge = owner.y + @as(f32, @floatFromInt(owner.height));

        // Jika Input melewati batas parent, gunakan batas clip parent yang terlihat
        if (owner.has_prev_bounds and !owner.prev_clip.isEmpty()) {
            right_edge = @min(right_edge, owner.prev_clip.x + owner.prev_clip.w);
            bottom_edge = @min(bottom_edge, owner.prev_clip.y + owner.prev_clip.h);
        }

        self.content_w = @max(0.0, right_edge - self.content_x - owner.padding.right);
        self.content_h = @max(0.0, bottom_edge - self.content_y - owner.padding.bottom);
    }

    pub fn measureAndSyncOwner(self: *InputWidget, owner: *Widget) void {
        self.owner_handle = owner.handle;
        self.owner_screen_idx = owner.owner_screen_idx;

        if (!self.explicit_width and owner.width <= 0) {
            owner.width = DEFAULT_WIDTH;
        }
        if (!self.explicit_height) {
            owner.height = self.measureDefaultHeight(owner);
        }

        self.syncContentViewport(owner);
        self.syncLines();
        self.ensureCaretVisible();
    }

    pub fn attachToScreen(self: *InputWidget, screen_idx: ?usize) void {
        self.owner_screen_idx = screen_idx;
        if (screen_idx == null and self.is_focused) {
            self.is_focused = false;
            self.is_pointer_selecting = false;
            self.touch_active = false;
            if (focused_input_handle) |fh| {
                if (fh.index == self.owner_handle.index and fh.generation == self.owner_handle.generation) {
                    focused_input_handle = null;
                    window.stopTextInput();
                }
            }
        }
    }

    pub fn focus(self: *InputWidget, owner: *Widget, cx: ?*qjs.JSContext) void {
        if (self.disabled) return;
        self.owner_handle = owner.handle;
        self.owner_screen_idx = owner.owner_screen_idx;
        if (self.is_focused) {
            self.startIme();
            return;
        }

        const prev_opt = focused_input_handle;
        focused_input_handle = owner.handle;

        if (prev_opt) |prev_h| {
            if (prev_h.index != owner.handle.index or prev_h.generation != owner.handle.generation) {
                if (widget_pool.get(prev_h)) |prev_w| {
                    if (prev_w.kind == .input) {
                        prev_w.kind.input.setFocusedInternal(prev_w, cx, false);
                    }
                }
            }
        }

        self.setFocusedInternal(owner, cx, true);
    }

    pub fn blur(self: *InputWidget, owner: *Widget, cx: ?*qjs.JSContext) void {
        if (!self.is_focused) return;
        self.is_pointer_selecting = false;
        self.clearSelection();
        if (focused_input_handle) |fh| {
            if (fh.index == owner.handle.index and fh.generation == owner.handle.generation) {
                focused_input_handle = null;
            }
        }
        self.setFocusedInternal(owner, cx, false);
    }

    fn setFocusedInternal(self: *InputWidget, owner: *Widget, cx: ?*qjs.JSContext, next_focus: bool) void {
        if (self.is_focused == next_focus) return;
        self.is_focused = next_focus;
        self.resetBlink();

        if (next_focus) {
            self.clearComposition();
            self.startIme();
        } else if (focused_input_handle == null) {
            window.stopTextInput();
        }

        if (self.focus_border_color) |fcol| {
            var st = owner.style orelse style.Style{};
            if (next_focus) {
                self.saved_border_color = st.border_color;
                self.saved_border_width = st.border_width;
                st.border_color = fcol;
                if (st.border_width <= 0.0) st.border_width = 1.5;
                owner.style = st;
            } else {
                if (self.saved_border_color) |scol| {
                    st.border_color = scol;
                    st.border_width = self.saved_border_width;
                    owner.style = st;
                }
                self.saved_border_color = null;
            }
        }

        owner.markPaintDirty();

        if (cx) |ctx| {
            if (next_focus) {
                self.emitVoid(ctx, self.on_focus);
            } else {
                self.emitVoid(ctx, self.on_blur);
            }
        }
    }

    pub fn update(self: *InputWidget, cx: *qjs.JSContext, dt_ms: f32) void {
        // Deteksi long-press sentuhan untuk mulai seleksi kata via touch.
        // Geseran kecil membatalkan long-press: jari yang sedang menggeser
        // (untuk scroll) tidak boleh berubah jadi seleksi teks.
        if (self.touch_active and !self.touch_dragging and !self.touch_selecting and !self.disabled) {
            if (window.getTouch(self.touch_finger_id)) |tp| {
                if (@abs(tp.x - self.touch_start_x) > TOUCH_SLOP_PX or
                    @abs(tp.y - self.touch_start_y) > TOUCH_SLOP_PX)
                {
                    self.touch_dragging = true;
                }
            }
            if (!self.touch_dragging) {
                self.touch_hold_ms += dt_ms;
                if (self.touch_hold_ms >= TOUCH_LONG_PRESS_MS) {
                    if (widget_pool.get(self.owner_handle)) |owner| {
                        const before = self.selectionKey();
                        self.focus(owner, cx);
                        const idx = self.hitTestPoint(owner, self.touch_last_x, self.touch_last_y);
                        self.selectWordAt(idx);
                        self.touch_selecting = true;
                        self.touch_claimed = true;
                        popup.claimTouch(self.touch_finger_id);
                        self.resetBlink();
                        owner.markPaintDirty();
                        self.maybeShowSelectionPopup(owner);
                        self.emitSelectionIfChanged(cx, before);
                    }
                }
            }
        }

        if (!self.is_focused or self.disabled or self.read_only) return;

        self.syncImeArea();

        self.blink_timer_ms += dt_ms;
        if (self.blink_timer_ms >= CARET_BLINK_INTERVAL_MS) {
            self.blink_timer_ms = @mod(self.blink_timer_ms, CARET_BLINK_INTERVAL_MS);
            self.caret_visible = !self.caret_visible;
            if (widget_pool.get(self.owner_handle)) |owner| {
                owner.markPaintDirty();
            }
        }
    }

    fn getMaskedZ(self: *InputWidget, cp_count: usize) [:0]const u8 {
        if (cp_count == 0) return "";
        const allocator = std.heap.page_allocator;
        self.mask_buffer.clearRetainingCapacity();
        self.mask_buffer.ensureTotalCapacity(allocator, cp_count + 1) catch return "";
        self.mask_buffer.appendNTimesAssumeCapacity('*', cp_count);
        self.mask_buffer.items.ptr[cp_count] = 0;
        return self.mask_buffer.items.ptr[0..cp_count :0];
    }

    fn syncLines(self: *InputWidget) void {
        const wrap_w = if (self.is_multiline and self.content_w > 4.0) self.content_w else 0.0;
        self.syncLinesWithWidth(wrap_w);
    }

    fn syncLinesWithWidth(self: *InputWidget, wrap_w: f32) void {
        const cur_gen = Canvas.getFontGeneration();
        if (!self.lines_dirty and
            self.cached_lines_font_gen == cur_gen and
            @abs(self.last_wrap_width - wrap_w) < 0.5)
        {
            return;
        }

        self.cached_lines_font_gen = cur_gen;
        self.last_wrap_width = wrap_w;
        self.lines_dirty = false;

        const allocator = std.heap.page_allocator;
        self.lines.clearRetainingCapacity();

        const buf = self.buffer.items;
        if (!self.is_multiline or buf.len == 0) {
            self.lines.append(allocator, .{
                .byte_start = 0,
                .byte_end = buf.len,
                .hard_break = false,
            }) catch {};
            return;
        }

        var para_start: usize = 0;
        while (para_start <= buf.len) {
            var para_end = para_start;
            while (para_end < buf.len and buf[para_end] != '\n') {
                para_end += 1;
            }
            const has_nl = (para_end < buf.len and buf[para_end] == '\n');

            if (para_start == para_end or wrap_w <= 0.0) {
                self.lines.append(allocator, .{
                    .byte_start = para_start,
                    .byte_end = para_end,
                    .hard_break = has_nl,
                }) catch break;
            } else {
                var line_start = para_start;
                while (line_start < para_end) {
                    const fit_end = self.findFitEnd(line_start, para_end, wrap_w);
                    if (fit_end >= para_end) {
                        self.lines.append(allocator, .{
                            .byte_start = line_start,
                            .byte_end = para_end,
                            .hard_break = has_nl,
                        }) catch break;
                        break;
                    }

                    // Cari batas kata (spasi/tab) agar tidak memotong tengah kata jika memungkinkan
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

        if (self.lines.items.len == 0) {
            self.lines.append(allocator, .{
                .byte_start = 0,
                .byte_end = 0,
                .hard_break = false,
            }) catch {};
        }
    }

    fn findFitEnd(self: *InputWidget, line_start: usize, para_end: usize, max_w: f32) usize {
        const buf = self.buffer.items;
        const first_next = nextUtf8Boundary(buf, line_start);
        if (first_next >= para_end) return para_end;

        if (self.measureSliceWidth(line_start, para_end) <= max_w) {
            return para_end;
        }

        // Perkiraan awal berbasis rasio lebar font lalu haluskan per batas UTF-8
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

    fn locateCaretLine(self: *const InputWidget, byte_index: usize) struct { line_idx: usize, line: VisualLine } {
        const list = self.lines.items;
        if (list.len == 0) {
            return .{
                .line_idx = 0,
                .line = .{ .byte_start = 0, .byte_end = self.buffer.items.len, .hard_break = false },
            };
        }

        for (list, 0..) |ln, i| {
            const is_last = (i + 1 == list.len);
            if (byte_index >= ln.byte_start and
                (byte_index < ln.byte_end or (byte_index == ln.byte_end and (ln.hard_break or is_last))))
            {
                return .{ .line_idx = i, .line = ln };
            }
        }

        const last_idx = list.len - 1;
        return .{ .line_idx = last_idx, .line = list[last_idx] };
    }

    fn imeKind(self: *const InputWidget) c_int {
        return switch (self.ime_type) {
            .text => sdl.SDL_TEXTINPUT_TYPE_TEXT,
            .name => sdl.SDL_TEXTINPUT_TYPE_TEXT_NAME,
            .email => sdl.SDL_TEXTINPUT_TYPE_TEXT_EMAIL,
            .username => sdl.SDL_TEXTINPUT_TYPE_TEXT_USERNAME,
            .password => if (self.is_password)
                sdl.SDL_TEXTINPUT_TYPE_TEXT_PASSWORD_HIDDEN
            else
                sdl.SDL_TEXTINPUT_TYPE_TEXT_PASSWORD_VISIBLE,
            .number => sdl.SDL_TEXTINPUT_TYPE_NUMBER,
        };
    }

    fn imeCapitalization(self: *const InputWidget) c_int {
        return switch (self.ime_capitalization) {
            .none => sdl.SDL_CAPITALIZE_NONE,
            .sentences => sdl.SDL_CAPITALIZE_SENTENCES,
            .words => sdl.SDL_CAPITALIZE_WORDS,
            .letters => sdl.SDL_CAPITALIZE_LETTERS,
        };
    }

    fn imeConfig(self: *InputWidget, owner: *const Widget) window.TextInputConfig {
        self.syncContentViewport(owner);
        self.syncLines();

        const line_h = self.lineHeight();
        const base_y = if (self.is_multiline)
            self.content_y - self.scroll_y
        else
            self.content_y + @max(0.0, (self.content_h - line_h) * 0.5);
        const draw_x = self.content_x - self.scroll_x;
        const loc = self.locateCaretLine(self.caret_index);
        const caret_x = draw_x + self.measureSliceWidth(loc.line.byte_start, self.caret_index);

        return .{
            .kind = self.imeKind(),
            .capitalization = self.imeCapitalization(),
            .autocorrect = self.ime_autocorrect,
            .multiline = self.is_multiline,
            .x = caret_x - 2.0,
            .y = base_y + @as(f32, @floatFromInt(loc.line_idx)) * line_h + 1.0,
            .w = @max(8.0, self.font_size * 0.75),
            .h = @max(2.0, line_h - 2.0),
            .cursor_x = 2.0,
        };
    }

    fn startIme(self: *InputWidget) void {
        const owner = widget_pool.get(self.owner_handle) orelse return;
        window.startTextInput(self.imeConfig(owner));
    }

    fn syncImeArea(self: *InputWidget) void {
        if (!self.is_focused or self.disabled or self.read_only) return;
        const owner = widget_pool.get(self.owner_handle) orelse return;
        window.setTextInputArea(self.imeConfig(owner));
    }

    fn setComposition(self: *InputWidget, text: []const u8, start: i32, length: i32) void {
        const n = @min(text.len, self.composition_buf.len - 1);
        @memcpy(self.composition_buf[0..n], text[0..n]);
        self.composition_buf[n] = 0;
        self.composition_len = n;
        self.composition_start = start;
        self.composition_length = length;
    }

    fn clearComposition(self: *InputWidget) void {
        self.composition_len = 0;
        self.composition_start = 0;
        self.composition_length = 0;
    }

    fn compositionSlice(self: *const InputWidget) [:0]const u8 {
        return self.composition_buf[0..self.composition_len :0];
    }

    fn syncPlaceholderBlob(self: *InputWidget) void {
        const cur_gen = Canvas.getFontGeneration();
        if (!self.placeholder_blob_dirty and self.cached_placeholder_font_gen == cur_gen) return;

        if (self.cached_placeholder_blob) |old_blob| {
            Canvas.destroyTextBlob(old_blob);
            self.cached_placeholder_blob = null;
        }
        self.cached_placeholder_font_gen = cur_gen;
        self.placeholder_blob_dirty = false;

        const ph_z = self.getPlaceholderZ();
        if (ph_z.len > 0) {
            self.cached_placeholder_blob = Canvas.createTextBlob(
                ph_z,
                self.getTypefaceZ(),
                self.font_size,
                null,
            );
        }
    }

    fn drawBufferRange(self: *InputWidget, start: usize, end: usize, x: f32, baseline_y: f32) void {
        if (start >= end or end > self.buffer.items.len) return;

        if (self.is_password) {
            const cp_count = countUtf8Codepoints(self.buffer.items[start..end]);
            const masked_z = self.getMaskedZ(cp_count);
            if (masked_z.len > 0) {
                Canvas.drawText(masked_z, self.getTypefaceZ(), x, baseline_y, self.font_size, self.color);
            }
            return;
        }

        const saved = self.buffer.items.ptr[end];
        self.buffer.items.ptr[end] = 0;
        defer self.buffer.items.ptr[end] = saved;

        const sub_z: [:0]const u8 = self.buffer.items.ptr[start..end :0];
        Canvas.drawText(sub_z, self.getTypefaceZ(), x, baseline_y, self.font_size, self.color);
    }

    pub fn renderClipped(self: *InputWidget, clip: Rect) void {
        if (clip.isEmpty()) return;

        if (widget_pool.get(self.owner_handle)) |owner| {
            self.syncContentViewport(owner);
        }

        self.syncLines();

        const content_rect = Rect{
            .x = self.content_x,
            .y = self.content_y,
            .w = self.content_w,
            .h = self.content_h,
        };
        const inner_clip = clip.intersect(content_rect);
        if (inner_clip.isEmpty()) return;

        Canvas.save();
        defer Canvas.restore();
        Canvas.clipRect(inner_clip.x, inner_clip.y, inner_clip.w, inner_clip.h);

        const line_h = self.lineHeight();
        const base_y = if (self.is_multiline)
            self.content_y - self.scroll_y
        else
            self.content_y + @max(0.0, (self.content_h - line_h) * 0.5);
        const draw_x = self.content_x - self.scroll_x;

        if (self.buffer.items.len == 0) {
            const ph_z = self.getPlaceholderZ();
            if (ph_z.len > 0) {
                self.syncPlaceholderBlob();
                const baseline_y = base_y + self.font_size;
                if (self.cached_placeholder_blob) |blob| {
                    Canvas.drawTextBlob(blob, self.content_x, baseline_y, self.placeholder_color);
                } else {
                    Canvas.drawText(
                        ph_z,
                        self.getTypefaceZ(),
                        self.content_x,
                        baseline_y,
                        self.font_size,
                        self.placeholder_color,
                    );
                }
            }
        } else {
            const sel_opt = self.selectionRange();
            const comp_active = self.is_focused and self.composition_len > 0;
            const comp_line = if (comp_active) self.locateCaretLine(self.caret_index).line_idx else 0;

            for (self.lines.items, 0..) |ln, i| {
                const line_top = base_y + @as(f32, @floatFromInt(i)) * line_h;
                if (line_top + line_h < self.content_y or line_top > self.content_y + self.content_h) {
                    continue;
                }

                // Gambar highlight seleksi jika baris ini termasuk dalam rentang seleksi
                if (sel_opt) |sel| {
                    const line_max_offset = if (ln.hard_break) ln.byte_end + 1 else ln.byte_end;
                    if (sel.end > ln.byte_start and sel.start < line_max_offset) {
                        const s0 = @max(sel.start, ln.byte_start);
                        const s1 = @min(sel.end, ln.byte_end);
                        const x0 = draw_x + self.measureSliceWidth(ln.byte_start, s0);
                        var x1 = draw_x + self.measureSliceWidth(ln.byte_start, s1);
                        if (sel.end > ln.byte_end and ln.hard_break) {
                            x1 += 6.0;
                        }
                        Canvas.drawRect(x0, line_top, @max(2.0, x1 - x0), line_h, .{
                            .fill_color = self.selection_color,
                        });
                    }
                }

                if (comp_active and comp_line == i) {
                    const split = std.math.clamp(self.caret_index, ln.byte_start, ln.byte_end);
                    const before_w = self.measureSliceWidth(ln.byte_start, split);
                    const comp_x = draw_x + before_w;
                    self.drawBufferRange(ln.byte_start, split, draw_x, line_top + self.font_size);

                    var comp_w: f32 = 0.0;
                    if (self.is_password) {
                        const cp = countUtf8Codepoints(self.compositionSlice());
                        comp_w = @as(f32, @floatFromInt(cp)) * self.font_size * 0.6;
                    } else {
                        comp_w = Canvas.measureText(self.compositionSlice(), self.getTypefaceZ(), self.font_size);
                        Canvas.drawText(
                            self.compositionSlice(),
                            self.getTypefaceZ(),
                            comp_x,
                            line_top + self.font_size,
                            self.font_size,
                            style.Color.fromHex(0xFDE68A),
                        );
                    }
                    Canvas.drawRect(comp_x, line_top + line_h - 2.0, @max(2.0, comp_w), 2.0, .{
                        .fill_color = self.caret_color,
                    });
                    self.drawBufferRange(split, ln.byte_end, comp_x + comp_w, line_top + self.font_size);
                } else {
                    self.drawBufferRange(ln.byte_start, ln.byte_end, draw_x, line_top + self.font_size);
                }
            }
        }

        if (self.is_focused and !self.disabled and !self.read_only and self.caret_visible) {
            const loc = self.locateCaretLine(self.caret_index);
            var caret_offset_x = self.measureSliceWidth(loc.line.byte_start, self.caret_index);
            if (self.composition_len > 0) {
                const comp_w = if (self.is_password)
                    @as(f32, @floatFromInt(countUtf8Codepoints(self.compositionSlice()))) * self.font_size * 0.6
                else
                    Canvas.measureText(self.compositionSlice(), self.getTypefaceZ(), self.font_size);
                caret_offset_x += comp_w;
            }
            const cx_pos = draw_x + caret_offset_x;
            const line_top = base_y + @as(f32, @floatFromInt(loc.line_idx)) * line_h;
            const caret_h = if (self.is_multiline)
                line_h
            else
                @min(line_h, if (self.content_h > 0.0) self.content_h else line_h);
            const caret_y = if (self.is_multiline)
                line_top
            else
                self.content_y + @max(0.0, (self.content_h - caret_h) * 0.5);

            Canvas.drawRect(cx_pos, caret_y, 1.5, caret_h, .{
                .fill_color = self.caret_color,
            });
        }
    }

    pub fn handleEvent(self: *InputWidget, owner: *Widget, cx: *qjs.JSContext, ev: window.AppEvent) bool {
        const before_selection = self.selectionKey();
        defer self.emitSelectionIfChanged(cx, before_selection);

        switch (ev) {
            .PointerDown => |p| {
                if (owner.contains(p.x, p.y)) {
                    if (!self.disabled) {
                        self.focus(owner, cx);
                        const idx = self.hitTestPoint(owner, p.x, p.y);
                        // Jika tidak menahan Shift, mulai anchor seleksi baru di titik klik
                        const mods = sdl.SDL_GetModState();
                        if ((mods & sdl.SDL_KMOD_SHIFT) != 0) {
                            if (self.selection_anchor == null) self.selection_anchor = self.caret_index;
                        } else {
                            self.selection_anchor = idx;
                        }
                        self.caret_index = idx;
                        self.preferred_caret_x = null;
                        self.is_pointer_selecting = true;
                        self.resetBlink();
                        self.ensureCaretVisible();
                        owner.markPaintDirty();
                    }
                    return owner.on_pointer_down == null;
                } else if (self.is_focused) {
                    self.blur(owner, cx);
                }
                return false;
            },
            .PointerMove => |p| {
                if (self.is_pointer_selecting and !self.disabled) {
                    const idx = self.hitTestPoint(owner, p.x, p.y);
                    if (self.caret_index != idx) {
                        self.caret_index = idx;
                        self.preferred_caret_x = null;
                        self.resetBlink();
                        self.ensureCaretVisible();
                        owner.markPaintDirty();
                    }
                    return true;
                }
                return false;
            },
            .PointerUp => {
                if (self.is_pointer_selecting) {
                    self.is_pointer_selecting = false;
                    if (!self.hasSelection()) {
                        self.clearSelection();
                    } else {
                        self.maybeShowSelectionPopup(owner);
                    }
                    return true;
                }
                return false;
            },
            .TouchDown => |t| {
                if (owner.contains(t.x, t.y)) {
                    self.touch_active = true;
                    self.touch_dragging = false;
                    self.touch_selecting = false;
                    self.touch_finger_id = t.finger_id;
                    self.touch_start_x = t.x;
                    self.touch_start_y = t.y;
                    self.touch_last_x = t.x;
                    self.touch_last_y = t.y;
                    self.touch_start_scroll_x = self.scroll_x;
                    self.touch_start_scroll_y = self.scroll_y;
                    self.touch_hold_ms = 0.0;
                    return owner.on_touch_down == null;
                } else if (self.is_focused) {
                    self.blur(owner, cx);
                }
                return false;
            },
            .TouchMove => |t| {
                if (self.touch_active and t.finger_id == self.touch_finger_id) {
                    self.touch_last_x = t.x;
                    self.touch_last_y = t.y;

                    if (self.touch_selecting) {
                        const idx = self.hitTestPoint(owner, t.x, t.y);
                        if (self.caret_index != idx) {
                            self.caret_index = idx;
                            self.preferred_caret_x = null;
                            self.resetBlink();
                            self.ensureCaretVisible();
                            owner.markPaintDirty();
                            self.repositionPopup(owner);
                        }
                        return true;
                    }

                    self.syncContentViewport(owner);
                    self.syncLines();

                    const delta_x = t.x - self.touch_start_x;
                    const delta_y = t.y - self.touch_start_y;
                    const can_scroll_y = self.is_multiline and self.maxScrollY() > 0.0;
                    const can_scroll_x = !self.is_multiline and self.maxScrollX() > 0.0;

                    if (!self.touch_dragging) {
                        if (can_scroll_y and @abs(delta_y) > TOUCH_SLOP_PX) {
                            self.touch_dragging = true;
                        } else if (can_scroll_x and @abs(delta_x) > TOUCH_SLOP_PX) {
                            self.touch_dragging = true;
                        }
                    }

                    if (self.touch_dragging) {
                        if (can_scroll_y) {
                            self.scroll_y = std.math.clamp(self.touch_start_scroll_y - delta_y, 0.0, self.maxScrollY());
                        } else if (can_scroll_x) {
                            self.scroll_x = std.math.clamp(self.touch_start_scroll_x - delta_x, 0.0, self.maxScrollX());
                        }
                        owner.markPaintDirty();
                        self.repositionPopup(owner);
                        return true;
                    }
                }
                return false;
            },
            .TouchUp, .TouchCancel => |t| {
                if (self.touch_active and t.finger_id == self.touch_finger_id) {
                    const was_dragging = self.touch_dragging;
                    const was_selecting = self.touch_selecting;
                    self.touch_active = false;
                    self.touch_dragging = false;
                    self.touch_selecting = false;
                    if (self.touch_claimed) {
                        popup.releaseTouch(t.finger_id);
                        self.touch_claimed = false;
                    }

                    if (!was_dragging and !was_selecting and owner.contains(t.x, t.y) and !self.disabled) {
                        self.focus(owner, cx);
                        self.clearSelection();
                        self.caret_index = self.hitTestPoint(owner, t.x, t.y);
                        self.preferred_caret_x = null;
                        self.resetBlink();
                        self.ensureCaretVisible();
                        owner.markPaintDirty();
                    } else if (self.hasSelection()) {
                        self.maybeShowSelectionPopup(owner);
                    }
                    return true;
                }
                return false;
            },
            .MouseWheel => |w_ev| {
                if (self.is_multiline and owner.contains(w_ev.x, w_ev.y)) {
                    self.syncLines();
                    const max_sy = self.maxScrollY();
                    if (max_sy > 0.0) {
                        const step = self.lineHeight() * 2.0;
                        self.scroll_y = std.math.clamp(self.scroll_y - w_ev.dy * step, 0.0, max_sy);
                        owner.markPaintDirty();
                        return true;
                    }
                }
                return false;
            },
            .TextEditing => |edit_ev| {
                if (!self.is_focused or self.disabled or self.read_only) return false;
                if (edit_ev.len == 0 or edit_ev.slice().len == 0) {
                    self.clearComposition();
                } else {
                    self.setComposition(edit_ev.slice(), edit_ev.start, edit_ev.length);
                    self.clearSelection();
                }
                owner.markPaintDirty();
                return true;
            },
            .TextInput => |txt_ev| {
                if (!self.is_focused or self.disabled or self.read_only) return false;
                self.clearComposition();
                window.clearComposition();
                const incoming = txt_ev.slice();
                if (incoming.len > 0) {
                    self.insertText(owner, cx, incoming);
                }
                return true;
            },
            .KeyDown => |key_ev| {
                if (!self.is_focused or self.disabled) return false;
                const handled = self.handleKeyDown(owner, cx, key_ev.keycode, key_ev.mod);
                if (handled) self.maybeShowSelectionPopup(owner);
                return handled;
            },
            else => return false,
        }
    }

    pub fn copySelectionToClipboard(self: *const InputWidget) void {
        if (self.is_password or self.buffer.items.len == 0) return;

        const slice = if (self.selectionRange()) |sel|
            self.buffer.items[sel.start..sel.end]
        else
            self.buffer.items;

        if (slice.len == 0) return;
        const allocator = std.heap.page_allocator;
        const z_copy = allocator.allocSentinel(u8, slice.len, 0) catch return;
        defer allocator.free(z_copy);
        @memcpy(z_copy, slice);
        _ = sdl.SDL_SetClipboardText(z_copy.ptr);
    }

    fn selectionPointFor(self: *InputWidget, owner: *const Widget, index: usize) popup.Point {
        self.syncContentViewport(owner);
        self.syncLines();

        const line_h = self.lineHeight();
        const base_y = if (self.is_multiline)
            self.content_y - self.scroll_y
        else
            self.content_y + @max(0.0, (self.content_h - line_h) * 0.5);
        const draw_x = self.content_x - self.scroll_x;

        const buf = self.buffer.items;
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
            .y = base_y + @as(f32, @floatFromInt(line_idx + 1)) * line_h,
        };
    }

    fn selectionHandlePoints(self: *InputWidget) ?popup.HandlePair {
        const owner = widget_pool.get(self.owner_handle) orelse return null;
        const sel = self.selectionRange() orelse return null;
        return .{
            .start = self.selectionPointFor(owner, sel.start),
            .end = self.selectionPointFor(owner, sel.end),
        };
    }

    fn handlePositions(ctx: ?*anyopaque) ?popup.HandlePair {
        const self: *InputWidget = @ptrCast(@alignCast(ctx orelse return null));
        return self.selectionHandlePoints();
    }

    fn handleMove(ctx: ?*anyopaque, cx: *qjs.JSContext, kind: popup.HandleKind, x: f32, y: f32) void {
        const self: *InputWidget = @ptrCast(@alignCast(ctx orelse return));
        const owner = widget_pool.get(self.owner_handle) orelse return;
        const before = self.selectionKey();
        defer self.emitSelectionIfChanged(cx, before);

        const idx = self.hitTestPoint(owner, x, y);
        switch (kind) {
            .start => {
                self.selection_anchor = @min(idx, self.caret_index);
            },
            .end => {
                const anchor = self.selection_anchor orelse self.caret_index;
                self.caret_index = @max(idx, anchor);
            },
        }
        self.preferred_caret_x = null;
        self.resetBlink();
        self.ensureCaretVisible();
        owner.markPaintDirty();
        self.repositionPopup(owner);
    }

    fn selectionAnchorPoint(self: *InputWidget, owner: *const Widget) popup.Point {
        const sel = self.selectionRange() orelse return .{};
        return self.selectionPointFor(owner, sel.end);
    }

    fn repositionPopup(self: *InputWidget, owner: *Widget) void {
        if (!popup.isActive()) return;
        const p = self.selectionAnchorPoint(owner);
        popup.reposition(p.x, p.y, window.getWidth(), window.getHeight());
    }

    fn maybeShowSelectionPopup(self: *InputWidget, owner: *Widget) void {
        if (!self.hasSelection()) {
            popup.dismiss();
            return;
        }
        const p = self.selectionAnchorPoint(owner);
        popup.show(p.x, p.y, window.getWidth(), window.getHeight(), .{
            .context = self,
            .copy = popupCopy,
            .cut = if (self.read_only or self.disabled) null else popupCut,
            .paste = if (self.read_only or self.disabled) null else popupPaste,
            .select_all = popupSelectAll,
            .editable = !self.read_only and !self.disabled,
            .handle_callbacks = .{
                .get_positions = handlePositions,
                .move = handleMove,
            },
        });
    }

    fn popupCopy(ctx: ?*anyopaque, _: *qjs.JSContext) void {
        const self: *InputWidget = @ptrCast(@alignCast(ctx orelse return));
        self.copySelectionToClipboard();
        popup.dismiss();
    }

    fn popupCut(ctx: ?*anyopaque, cx: *qjs.JSContext) void {
        const self: *InputWidget = @ptrCast(@alignCast(ctx orelse return));
        const before = self.selectionKey();
        self.copySelectionToClipboard();
        const owner = widget_pool.get(self.owner_handle) orelse return;
        if (!self.read_only and self.deleteSelectedRange()) {
            self.resetBlink();
            self.ensureCaretVisible();
            self.markTextChanged(owner);
            self.emitValue(cx, self.on_change);
        }
        self.emitSelectionIfChanged(cx, before);
        popup.dismiss();
    }

    fn popupPaste(ctx: ?*anyopaque, cx: *qjs.JSContext) void {
        const self: *InputWidget = @ptrCast(@alignCast(ctx orelse return));
        if (self.read_only or !sdl.SDL_HasClipboardText()) return;
        const before = self.selectionKey();
        const owner = widget_pool.get(self.owner_handle) orelse return;
        if (sdl.SDL_GetClipboardText()) |clip_ptr| {
            defer sdl.SDL_free(clip_ptr);
            self.insertText(owner, cx, std.mem.span(clip_ptr));
        }
        self.emitSelectionIfChanged(cx, before);
        popup.dismiss();
    }

    fn popupSelectAll(ctx: ?*anyopaque, cx: *qjs.JSContext) void {
        const self: *InputWidget = @ptrCast(@alignCast(ctx orelse return));
        const before = self.selectionKey();
        const owner = widget_pool.get(self.owner_handle) orelse return;
        self.selectAll();
        self.resetBlink();
        self.ensureCaretVisible();
        owner.markPaintDirty();
        self.maybeShowSelectionPopup(owner);
        self.emitSelectionIfChanged(cx, before);
    }

    fn deleteSelectedRange(self: *InputWidget) bool {
        const sel = self.selectionRange() orelse return false;
        self.deleteRange(sel.start, sel.end);
        self.caret_index = sel.start;
        self.clearSelection();
        self.preferred_caret_x = null;
        self.lines_dirty = true;
        return true;
    }

    fn handleKeyDown(self: *InputWidget, owner: *Widget, cx: *qjs.JSContext, keycode: i32, mod: u16) bool {
        const has_ctrl_or_gui = (mod & (sdl.SDL_KMOD_CTRL | sdl.SDL_KMOD_GUI)) != 0;
        const has_shift = (mod & sdl.SDL_KMOD_SHIFT) != 0;

        if (has_ctrl_or_gui) {
            if (keycode == @as(i32, @intCast(sdl.SDLK_A))) {
                self.selectAll();
                self.resetBlink();
                owner.markPaintDirty();
                return true;
            }
            if (keycode == @as(i32, @intCast(sdl.SDLK_C))) {
                self.copySelectionToClipboard();
                return true;
            }
            if (keycode == @as(i32, @intCast(sdl.SDLK_X))) {
                self.copySelectionToClipboard();
                if (!self.read_only and self.deleteSelectedRange()) {
                    self.resetBlink();
                    self.ensureCaretVisible();
                    self.markTextChanged(owner);
                    self.emitValue(cx, self.on_change);
                }
                return true;
            }
            if (keycode == @as(i32, @intCast(sdl.SDLK_V))) {
                if (!self.read_only and sdl.SDL_HasClipboardText()) {
                    if (sdl.SDL_GetClipboardText()) |clip_ptr| {
                        defer sdl.SDL_free(clip_ptr);
                        self.insertText(owner, cx, std.mem.span(clip_ptr));
                    }
                }
                return true;
            }
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_LEFT))) {
            if (!has_shift) {
                if (self.selectionRange()) |sel| {
                    self.caret_index = sel.start;
                    self.clearSelection();
                    self.preferred_caret_x = null;
                    self.resetBlink();
                    self.ensureCaretVisible();
                    owner.markPaintDirty();
                    return true;
                }
                self.clearSelection();
            } else if (self.selection_anchor == null) {
                self.selection_anchor = self.caret_index;
            }

            if (self.caret_index > 0) {
                self.caret_index = prevUtf8Boundary(self.buffer.items, self.caret_index);
                self.preferred_caret_x = null;
                self.resetBlink();
                self.ensureCaretVisible();
                owner.markPaintDirty();
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_RIGHT))) {
            if (!has_shift) {
                if (self.selectionRange()) |sel| {
                    self.caret_index = sel.end;
                    self.clearSelection();
                    self.preferred_caret_x = null;
                    self.resetBlink();
                    self.ensureCaretVisible();
                    owner.markPaintDirty();
                    return true;
                }
                self.clearSelection();
            } else if (self.selection_anchor == null) {
                self.selection_anchor = self.caret_index;
            }

            if (self.caret_index < self.buffer.items.len) {
                self.caret_index = nextUtf8Boundary(self.buffer.items, self.caret_index);
                self.preferred_caret_x = null;
                self.resetBlink();
                self.ensureCaretVisible();
                owner.markPaintDirty();
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_UP)) and self.is_multiline) {
            self.syncLines();
            if (!has_shift) {
                self.clearSelection();
            } else if (self.selection_anchor == null) {
                self.selection_anchor = self.caret_index;
            }

            const loc = self.locateCaretLine(self.caret_index);
            if (loc.line_idx > 0) {
                const target_x = self.preferred_caret_x orelse self.measureSliceWidth(loc.line.byte_start, self.caret_index);
                self.preferred_caret_x = target_x;
                self.caret_index = self.hitTestLineX(self.lines.items[loc.line_idx - 1], loc.line_idx - 1, target_x);
                self.resetBlink();
                self.ensureCaretVisible();
                owner.markPaintDirty();
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_DOWN)) and self.is_multiline) {
            self.syncLines();
            if (!has_shift) {
                self.clearSelection();
            } else if (self.selection_anchor == null) {
                self.selection_anchor = self.caret_index;
            }

            const loc = self.locateCaretLine(self.caret_index);
            if (loc.line_idx + 1 < self.lines.items.len) {
                const target_x = self.preferred_caret_x orelse self.measureSliceWidth(loc.line.byte_start, self.caret_index);
                self.preferred_caret_x = target_x;
                self.caret_index = self.hitTestLineX(self.lines.items[loc.line_idx + 1], loc.line_idx + 1, target_x);
                self.resetBlink();
                self.ensureCaretVisible();
                owner.markPaintDirty();
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_HOME))) {
            self.syncLines();
            if (!has_shift) {
                self.clearSelection();
            } else if (self.selection_anchor == null) {
                self.selection_anchor = self.caret_index;
            }
            const next_idx = if (self.is_multiline) self.locateCaretLine(self.caret_index).line.byte_start else 0;
            if (self.caret_index != next_idx) {
                self.caret_index = next_idx;
                self.preferred_caret_x = null;
                self.resetBlink();
                self.ensureCaretVisible();
                owner.markPaintDirty();
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_END))) {
            self.syncLines();
            if (!has_shift) {
                self.clearSelection();
            } else if (self.selection_anchor == null) {
                self.selection_anchor = self.caret_index;
            }
            const next_idx = if (self.is_multiline) self.locateCaretLine(self.caret_index).line.byte_end else self.buffer.items.len;
            if (self.caret_index != next_idx) {
                self.caret_index = next_idx;
                self.preferred_caret_x = null;
                self.resetBlink();
                self.ensureCaretVisible();
                owner.markPaintDirty();
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_BACKSPACE))) {
            if (!self.read_only) {
                if (self.deleteSelectedRange()) {
                    self.resetBlink();
                    self.ensureCaretVisible();
                    self.markTextChanged(owner);
                    self.emitValue(cx, self.on_change);
                } else if (self.caret_index > 0) {
                    const prev = prevUtf8Boundary(self.buffer.items, self.caret_index);
                    self.deleteRange(prev, self.caret_index);
                    self.caret_index = prev;
                    self.preferred_caret_x = null;
                    self.lines_dirty = true;
                    self.resetBlink();
                    self.ensureCaretVisible();
                    self.markTextChanged(owner);
                    self.emitValue(cx, self.on_change);
                }
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_DELETE))) {
            if (!self.read_only) {
                if (self.deleteSelectedRange()) {
                    self.resetBlink();
                    self.ensureCaretVisible();
                    self.markTextChanged(owner);
                    self.emitValue(cx, self.on_change);
                } else if (self.caret_index < self.buffer.items.len) {
                    const next = nextUtf8Boundary(self.buffer.items, self.caret_index);
                    self.deleteRange(self.caret_index, next);
                    self.preferred_caret_x = null;
                    self.lines_dirty = true;
                    self.resetBlink();
                    self.ensureCaretVisible();
                    self.markTextChanged(owner);
                    self.emitValue(cx, self.on_change);
                }
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_RETURN)) or keycode == @as(i32, @intCast(sdl.SDLK_KP_ENTER))) {
            if (self.is_multiline and !has_ctrl_or_gui) {
                if (!self.read_only) {
                    self.insertText(owner, cx, "\n");
                }
            } else {
                self.emitValue(cx, self.on_submit);
            }
            return true;
        }

        if (keycode == @as(i32, @intCast(sdl.SDLK_ESCAPE))) {
            if (self.hasSelection()) {
                self.clearSelection();
                owner.markPaintDirty();
            } else {
                self.blur(owner, cx);
            }
            return true;
        }

        return false;
    }

    fn insertText(self: *InputWidget, owner: *Widget, cx: *qjs.JSContext, incoming: []const u8) void {
        const allocator = std.heap.page_allocator;
        var clean_buf: [1024]u8 = undefined;
        var clean_len: usize = 0;

        var i: usize = 0;
        while (i < incoming.len and clean_len < clean_buf.len) : (i += 1) {
            const ch = incoming[i];
            if (ch == '\r') {
                if (self.is_multiline) {
                    clean_buf[clean_len] = '\n';
                    clean_len += 1;
                    if (i + 1 < incoming.len and incoming[i + 1] == '\n') i += 1;
                }
            } else if (ch == '\n') {
                if (self.is_multiline) {
                    clean_buf[clean_len] = '\n';
                    clean_len += 1;
                }
            } else if (ch >= 0x20 and ch != 0x7F) {
                clean_buf[clean_len] = ch;
                clean_len += 1;
            }
        }

        const had_sel = self.deleteSelectedRange();
        if (clean_len == 0) {
            if (had_sel) {
                self.resetBlink();
                self.ensureCaretVisible();
                self.markTextChanged(owner);
                self.emitValue(cx, self.on_change);
            }
            return;
        }

        var to_insert: []const u8 = clean_buf[0..clean_len];
        if (self.max_length) |max_len| {
            const current_cp = countUtf8Codepoints(self.buffer.items);
            if (current_cp >= max_len) return;
            to_insert = sliceUpToCodepoints(to_insert, max_len - current_cp);
            if (to_insert.len == 0) return;
        }

        self.buffer.insertSlice(allocator, self.caret_index, to_insert) catch return;
        self.ensureNullTerminated(allocator);

        self.caret_index += to_insert.len;
        self.preferred_caret_x = null;
        self.lines_dirty = true;
        self.resetBlink();
        self.ensureCaretVisible();
        self.markTextChanged(owner);
        self.emitValue(cx, self.on_change);
    }

    /// Tandai perubahan teks. Layout hanya perlu diukur ulang ketika rentang
    /// min/max berbeda, karena jumlah baris aktif bisa mengubah tinggi widget.
    fn markTextChanged(self: *InputWidget, owner: *Widget) void {
        owner.markPaintDirty();
        if (self.is_multiline and self.min_lines < self.max_lines) {
            owner.markLayoutDirty();
        }
    }

    fn deleteRange(self: *InputWidget, start: usize, end: usize) void {
        if (start >= end or end > self.buffer.items.len) return;
        const count = end - start;
        std.mem.copyForwards(u8, self.buffer.items[start..], self.buffer.items[end..]);
        self.buffer.items.len -= count;
        self.buffer.items.ptr[self.buffer.items.len] = 0;
    }

    fn resetBlink(self: *InputWidget) void {
        self.blink_timer_ms = 0.0;
        self.caret_visible = true;
    }

    fn maxScrollX(self: *InputWidget) f32 {
        if (self.is_multiline or self.content_w <= 2.0) return 0.0;
        const total_w = self.measureSliceWidth(0, self.buffer.items.len);
        return @max(0.0, total_w - self.content_w + 4.0);
    }

    fn maxScrollY(self: *const InputWidget) f32 {
        if (!self.is_multiline or self.content_h <= 2.0) return 0.0;
        const total_h = @as(f32, @floatFromInt(self.lines.items.len)) * self.lineHeight();
        return @max(0.0, total_h - self.content_h);
    }

    fn ensureCaretVisible(self: *InputWidget) void {
        self.syncLines();
        if (self.is_multiline) {
            self.scroll_x = 0.0;
            if (self.content_h <= 2.0) {
                self.scroll_y = 0.0;
                return;
            }
            const loc = self.locateCaretLine(self.caret_index);
            const line_h = self.lineHeight();
            const caret_top = @as(f32, @floatFromInt(loc.line_idx)) * line_h;
            const caret_bottom = caret_top + line_h;

            if (caret_top < self.scroll_y) {
                self.scroll_y = caret_top;
            } else if (caret_bottom > self.scroll_y + self.content_h) {
                self.scroll_y = caret_bottom - self.content_h;
            }
            self.scroll_y = std.math.clamp(self.scroll_y, 0.0, self.maxScrollY());
            return;
        }

        self.scroll_y = 0.0;
        if (self.content_w <= 2.0) {
            self.scroll_x = 0.0;
            return;
        }
        const caret_x = self.measureSliceWidth(0, self.caret_index);
        const right_pad: f32 = 4.0;

        if (caret_x < self.scroll_x) {
            self.scroll_x = caret_x;
        } else if (caret_x > self.scroll_x + self.content_w - right_pad) {
            self.scroll_x = caret_x - self.content_w + right_pad;
        }

        self.scroll_x = std.math.clamp(self.scroll_x, 0.0, self.maxScrollX());
    }

    fn hitTestPoint(self: *InputWidget, owner: *const Widget, px: f32, py: f32) usize {
        self.syncLines();
        if (self.buffer.items.len == 0 or self.lines.items.len == 0) return 0;

        const local_x = (px - (owner.x + owner.transform.tx) - owner.padding.left) + self.scroll_x;
        if (!self.is_multiline) {
            return self.hitTestLineX(self.lines.items[0], 0, local_x);
        }

        const local_y = (py - (owner.y + owner.transform.ty) - owner.padding.top) + self.scroll_y;
        const line_h = self.lineHeight();
        const raw_idx: isize = @intFromFloat(@floor(local_y / @max(1.0, line_h)));
        const max_idx: isize = @intCast(self.lines.items.len - 1);
        const line_idx: usize = @intCast(std.math.clamp(raw_idx, 0, max_idx));

        return self.hitTestLineX(self.lines.items[line_idx], line_idx, local_x);
    }

    fn hitTestLineX(self: *InputWidget, line: VisualLine, line_idx: usize, local_x: f32) usize {
        if (local_x <= 0.0 or line.byte_start >= line.byte_end) return line.byte_start;

        const buf = self.buffer.items;
        var idx = line.byte_start;
        var prev_w: f32 = 0.0;
        while (idx < line.byte_end) {
            const next = nextUtf8Boundary(buf, idx);
            const cur_w = self.measureSliceWidth(line.byte_start, next);
            const mid = (prev_w + cur_w) * 0.5;
            if (local_x < mid) return idx;
            prev_w = cur_w;
            idx = next;
        }

        // Jika baris soft-wrap (bukan hard newline & bukan baris terakhir), mundurkan 1 codepoint agar kursor tetap di baris ini
        if (!line.hard_break and line_idx + 1 < self.lines.items.len and line.byte_end > line.byte_start) {
            return prevUtf8Boundary(buf, line.byte_end);
        }
        return line.byte_end;
    }

    fn selectWordAt(self: *InputWidget, index: usize) void {
        const buf = self.buffer.items;
        if (buf.len == 0) {
            self.selection_anchor = 0;
            self.caret_index = 0;
            return;
        }

        var pos = @min(index, buf.len);
        if (pos == buf.len and pos > 0) pos = prevUtf8Boundary(buf, pos);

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

        if (start == end and end < buf.len) {
            end = nextUtf8Boundary(buf, end);
        }

        self.selection_anchor = start;
        self.caret_index = end;
        self.preferred_caret_x = null;
    }

    fn measureSliceWidth(self: *InputWidget, start: usize, end: usize) f32 {
        const clamped_end = @min(end, self.buffer.items.len);
        if (start >= clamped_end) return 0.0;

        if (self.is_password) {
            const cp_count = countUtf8Codepoints(self.buffer.items[start..clamped_end]);
            const masked_z = self.getMaskedZ(cp_count);
            const w = Canvas.measureText(masked_z, self.getTypefaceZ(), self.font_size);
            return if (w > 0.0) w else @as(f32, @floatFromInt(cp_count)) * self.font_size * 0.55;
        }

        const saved = self.buffer.items.ptr[clamped_end];
        self.buffer.items.ptr[clamped_end] = 0;
        defer self.buffer.items.ptr[clamped_end] = saved;

        const sub_z: [:0]const u8 = self.buffer.items.ptr[start..clamped_end :0];
        const w = Canvas.measureText(sub_z, self.getTypefaceZ(), self.font_size);
        return if (w > 0.0) w else @as(f32, @floatFromInt(clamped_end - start)) * self.font_size * 0.55;
    }

    fn emitValue(self: *InputWidget, cx: *qjs.JSContext, cb_opt: ?qjs.JSValue) void {
        const cb = cb_opt orelse return;
        if (!qjs.JS_IsFunction(cx, cb)) return;

        const cb_copy = qjs.JS_DupValue(cx, cb);
        defer qjs.JS_FreeValue(cx, cb_copy);

        const str_val = qjs.JS_NewStringLen(cx, self.buffer.items.ptr, self.buffer.items.len);
        defer qjs.JS_FreeValue(cx, str_val);

        var argv = [_]qjs.JSValue{str_val};
        const res = qjs.JS_Call(cx, cb_copy, runtime.JS_UNDEFINED, 1, &argv);
        if (res.tag == qjs.JS_TAG_EXCEPTION) {
            runtime.handleException(cx, "<input-event>");
        }
        qjs.JS_FreeValue(cx, res);
    }

    fn emitVoid(self: *InputWidget, cx: *qjs.JSContext, cb_opt: ?qjs.JSValue) void {
        _ = self;
        const cb = cb_opt orelse return;
        if (!qjs.JS_IsFunction(cx, cb)) return;

        const cb_copy = qjs.JS_DupValue(cx, cb);
        defer qjs.JS_FreeValue(cx, cb_copy);

        const res = qjs.JS_Call(cx, cb_copy, runtime.JS_UNDEFINED, 0, null);
        if (res.tag == qjs.JS_TAG_EXCEPTION) {
            runtime.handleException(cx, "<input-focus-event>");
        }
        qjs.JS_FreeValue(cx, res);
    }

    fn freeJsSlot(cx: ?*qjs.JSContext, slot: *?qjs.JSValue) void {
        if (slot.*) |val| {
            if (cx) |c| qjs.JS_FreeValue(c, val);
            slot.* = null;
        }
    }

    pub fn deinit(self: *InputWidget, allocator: std.mem.Allocator, cx: ?*qjs.JSContext) void {
        if (popup.ownsContext(self)) popup.dismiss();
        if (focused_input_handle) |fh| {
            if (fh.index == self.owner_handle.index and fh.generation == self.owner_handle.generation) {
                focused_input_handle = null;
                window.stopTextInput();
            }
        }

        if (self.cached_placeholder_blob) |old_ph_blob| {
            Canvas.destroyTextBlob(old_ph_blob);
            self.cached_placeholder_blob = null;
        }

        freeJsSlot(cx, &self.on_change);
        freeJsSlot(cx, &self.on_submit);
        freeJsSlot(cx, &self.on_select);
        freeJsSlot(cx, &self.on_focus);
        freeJsSlot(cx, &self.on_blur);

        self.buffer.deinit(allocator);
        self.mask_buffer.deinit(allocator);
        self.lines.deinit(allocator);
        if (self.placeholder) |ph| allocator.free(ph);
    }
};

// --- Utilitas UTF-8 ---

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

fn countUtf8Codepoints(buf: []const u8) usize {
    var count: usize = 0;
    var i: usize = 0;
    while (i < buf.len) {
        i = nextUtf8Boundary(buf, i);
        count += 1;
    }
    return count;
}

fn sliceUpToCodepoints(buf: []const u8, max_cp: usize) []const u8 {
    if (max_cp == 0) return buf[0..0];
    var count: usize = 0;
    var i: usize = 0;
    while (i < buf.len and count < max_cp) {
        i = nextUtf8Boundary(buf, i);
        count += 1;
    }
    return buf[0..i];
}
