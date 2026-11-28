const std = @import("std");
const qjs = @import("qjs");
const style = @import("../../graphics/style.zig");
const Canvas = @import("../../graphics/canvas.zig");
const window = @import("../../platform/window.zig");
const runtime = @import("../../dsl/runtime.zig");
const screen_manager = @import("../screen_manager.zig");
const animation = @import("../animation.zig");
const widget_pool = @import("widget_pool.zig");
const List = @import("list_widget.zig").List;
const Relative = @import("relative_widget.zig").Relative;
const TextWidget = @import("text_widget.zig").TextWidget;
const InputWidget = @import("input_widget.zig").InputWidget;

pub const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    pub fn isEmpty(self: Rect) bool {
        return self.w <= 0.0 or self.h <= 0.0;
    }

    pub fn intersects(self: Rect, other: Rect) bool {
        if (self.isEmpty() or other.isEmpty()) return false;
        return self.x < (other.x + other.w) and
            (self.x + self.w) > other.x and
            self.y < (other.y + other.h) and
            (self.y + self.h) > other.y;
    }

    pub fn intersect(self: Rect, other: Rect) Rect {
        if (!self.intersects(other)) return .{};
        const min_x = @max(self.x, other.x);
        const min_y = @max(self.y, other.y);
        const max_x = @min(self.x + self.w, other.x + other.w);
        const max_y = @min(self.y + self.h, other.y + other.h);
        return .{
            .x = min_x,
            .y = min_y,
            .w = max_x - min_x,
            .h = max_y - min_y,
        };
    }

    pub fn merge(self: Rect, other: Rect) Rect {
        if (self.isEmpty()) return other;
        if (other.isEmpty()) return self;
        const min_x = @min(self.x, other.x);
        const min_y = @min(self.y, other.y);
        const max_x = @max(self.x + self.w, other.x + other.w);
        const max_y = @max(self.y + self.h, other.y + other.h);
        return .{
            .x = min_x,
            .y = min_y,
            .w = max_x - min_x,
            .h = max_y - min_y,
        };
    }

    pub fn outset(self: Rect, margin: f32) Rect {
        if (self.isEmpty()) return .{};
        return .{
            .x = self.x - margin,
            .y = self.y - margin,
            .w = self.w + margin * 2.0,
            .h = self.h + margin * 2.0,
        };
    }

    pub fn snapToPixels(self: Rect) Rect {
        if (self.isEmpty()) return .{};
        const min_x = @floor(self.x);
        const min_y = @floor(self.y);
        const max_x = @ceil(self.x + self.w);
        const max_y = @ceil(self.y + self.h);
        return .{
            .x = min_x,
            .y = min_y,
            .w = max_x - min_x,
            .h = max_y - min_y,
        };
    }
};

/// Kontrak interface seperti `interface WidgetBehavior` di Java/Kotlin
pub const WidgetBehavior = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        is_container: bool = false,
        can_opaque: bool = true,
        measure: ?*const fn (ptr: *anyopaque, owner: *Widget) void = null,
        layout: ?*const fn (ptr: *anyopaque, owner: *Widget, wx: f32, wy: f32, clip: Rect, suppress_damage: bool) void = null,
        render: ?*const fn (ptr: *anyopaque, x: f32, y: f32, clip: Rect) void = null,
        handleEvent: ?*const fn (ptr: *anyopaque, owner: *Widget, cx: *qjs.JSContext, ev: window.AppEvent) bool = null,
        update: ?*const fn (ptr: *anyopaque, cx: *qjs.JSContext, dt_ms: f32) void = null,
        attachToScreen: ?*const fn (ptr: *anyopaque, screen_idx: ?usize) void = null,
        deinit: ?*const fn (ptr: *anyopaque, allocator: std.mem.Allocator, cx: ?*qjs.JSContext) void = null,
    };

    pub fn isContainer(self: WidgetBehavior) bool {
        return self.vtable.is_container;
    }

    pub fn canOpaque(self: WidgetBehavior) bool {
        return self.vtable.can_opaque;
    }

    pub fn measure(self: WidgetBehavior, owner: *Widget) void {
        if (self.vtable.measure) |f| f(self.ptr, owner);
    }

    pub fn layout(self: WidgetBehavior, owner: *Widget, wx: f32, wy: f32, clip: Rect, suppress_damage: bool) void {
        if (self.vtable.layout) |f| f(self.ptr, owner, wx, wy, clip, suppress_damage);
    }

    pub fn render(self: WidgetBehavior, x: f32, y: f32, clip: Rect) void {
        if (self.vtable.render) |f| f(self.ptr, x, y, clip);
    }

    pub fn handleEvent(self: WidgetBehavior, owner: *Widget, cx: *qjs.JSContext, ev: window.AppEvent) bool {
        if (self.vtable.handleEvent) |f| return f(self.ptr, owner, cx, ev);
        return false;
    }

    pub fn update(self: WidgetBehavior, cx: *qjs.JSContext, dt_ms: f32) void {
        if (self.vtable.update) |f| f(self.ptr, cx, dt_ms);
    }

    pub fn attachToScreen(self: WidgetBehavior, screen_idx: ?usize) void {
        if (self.vtable.attachToScreen) |f| f(self.ptr, screen_idx);
    }

    pub fn deinit(self: WidgetBehavior, allocator: std.mem.Allocator, cx: ?*qjs.JSContext) void {
        if (self.vtable.deinit) |f| f(self.ptr, allocator, cx);
    }
};

/// Generator otomatis untuk mengikat tipe widget `T` ke `WidgetBehavior` pada compile-time
pub fn implWidgetBehavior(comptime T: type, instance: *T) WidgetBehavior {
    const Gen = struct {
        fn measureFn(ptr: *anyopaque, owner: *Widget) void {
            const self: *T = @ptrCast(@alignCast(ptr));
            self.measureAndSyncOwner(owner);
        }
        fn layoutFn(ptr: *anyopaque, owner: *Widget, wx: f32, wy: f32, clip: Rect, suppress_damage: bool) void {
            const self: *T = @ptrCast(@alignCast(ptr));
            self.layoutChildren(owner, wx, wy, clip, suppress_damage);
        }
        fn renderFn(ptr: *anyopaque, x: f32, y: f32, clip: Rect) void {
            const self: *T = @ptrCast(@alignCast(ptr));
            if (@hasDecl(T, "renderClipped")) {
                self.renderClipped(clip);
            } else if (@hasDecl(T, "render")) {
                self.render(x, y);
            }
        }
        fn handleEventFn(ptr: *anyopaque, owner: *Widget, cx: *qjs.JSContext, ev: window.AppEvent) bool {
            const self: *T = @ptrCast(@alignCast(ptr));
            return self.handleEvent(owner, cx, ev);
        }
        fn updateFn(ptr: *anyopaque, cx: *qjs.JSContext, dt_ms: f32) void {
            const self: *T = @ptrCast(@alignCast(ptr));
            self.update(cx, dt_ms);
        }
        fn attachToScreenFn(ptr: *anyopaque, screen_idx: ?usize) void {
            const self: *T = @ptrCast(@alignCast(ptr));
            self.attachToScreen(screen_idx);
        }
        fn deinitFn(ptr: *anyopaque, allocator: std.mem.Allocator, cx: ?*qjs.JSContext) void {
            const self: *T = @ptrCast(@alignCast(ptr));
            if (@TypeOf(T.deinit) == fn (*T, std.mem.Allocator, ?*qjs.JSContext) void) {
                self.deinit(allocator, cx);
            } else {
                self.deinit();
            }
        }

        const has_layout = @hasDecl(T, "layoutChildren");
        const vtable = WidgetBehavior.VTable{
            .is_container = has_layout,
            .can_opaque = !has_layout,
            .measure = if (@hasDecl(T, "measureAndSyncOwner")) measureFn else null,
            .layout = if (has_layout) layoutFn else null,
            .render = if (@hasDecl(T, "renderClipped") or @hasDecl(T, "render")) renderFn else null,
            .handleEvent = if (@hasDecl(T, "handleEvent")) handleEventFn else null,
            .update = if (@hasDecl(T, "update")) updateFn else null,
            .attachToScreen = if (@hasDecl(T, "attachToScreen")) attachToScreenFn else null,
            .deinit = if (@hasDecl(T, "deinit")) deinitFn else null,
        };
    };

    return .{
        .ptr = instance,
        .vtable = &Gen.vtable,
    };
}

pub const WidgetKind = union(enum) {
    empty: void,
    list: List,
    relative: Relative,
    text: TextWidget,
    input: InputWidget,
};

pub const RelativeAlign = enum {
    none,
    top_left,
    top_center,
    top_right,
    center_left,
    center,
    center_right,
    bottom_left,
    bottom_center,
    bottom_right,
};

pub const RelativePlacement = struct {
    left: ?f32 = null,
    left_is_percent: bool = false,
    top: ?f32 = null,
    top_is_percent: bool = false,
    right: ?f32 = null,
    right_is_percent: bool = false,
    bottom: ?f32 = null,
    bottom_is_percent: bool = false,
    alignment: RelativeAlign = .none,
    center_x: bool = false,
    center_y: bool = false,
    z_index: i32 = 0,

    pub fn resolveLeft(self: RelativePlacement, parent_w: f32) ?f32 {
        const v = self.left orelse return null;
        return if (self.left_is_percent) parent_w * v else v;
    }

    pub fn resolveTop(self: RelativePlacement, parent_h: f32) ?f32 {
        const v = self.top orelse return null;
        return if (self.top_is_percent) parent_h * v else v;
    }

    pub fn resolveRight(self: RelativePlacement, parent_w: f32) ?f32 {
        const v = self.right orelse return null;
        return if (self.right_is_percent) parent_w * v else v;
    }

    pub fn resolveBottom(self: RelativePlacement, parent_h: f32) ?f32 {
        const v = self.bottom orelse return null;
        return if (self.bottom_is_percent) parent_h * v else v;
    }
};

pub const Widget = struct {
    handle: widget_pool.WidgetHandle = .{ .index = 0, .generation = 0 },
    /// Induk di tree. Dipakai untuk menolak child masuk dua kali / punya dua induk,
    /// karena handle yang sama akan dihancurkan dua kali saat cleanup.
    parent_handle: ?widget_pool.WidgetHandle = null,
    owner_screen_idx: ?usize = null,

    width: i32 = 0,
    height: i32 = 0,
    width_percent: ?f32 = null,
    height_percent: ?f32 = null,
    explicit_width: bool = false,
    explicit_height: bool = false,
    placement: RelativePlacement = .{},
    x: f32 = 0,
    y: f32 = 0,
    visible: bool = true,
    can_opaque_fast_path: bool = true,

    // Koordinat & area clip frame sebelumnya
    prev_x: f32 = 0,
    prev_y: f32 = 0,
    prev_width: i32 = 0,
    prev_height: i32 = 0,
    prev_clip: Rect = .{},
    has_prev_bounds: bool = false,

    paint_dirty: bool = true,
    layout_dirty: bool = true,

    style: ?style.Style = null,
    padding: style.EdgeInsets = .{},
    margin: style.EdgeInsets = .{},

    transform: animation.TransformState = .{},
    anim_handle: ?animation.AnimationHandle = null,

    kind: WidgetKind = .{ .empty = {} },

    // Event callbacks dari QuickJS
    on_update: ?qjs.JSValue = null,
    on_pointer_down: ?qjs.JSValue = null,
    on_pointer_move: ?qjs.JSValue = null,
    on_pointer_up: ?qjs.JSValue = null,
    on_touch_down: ?qjs.JSValue = null,
    on_touch_move: ?qjs.JSValue = null,
    on_touch_up: ?qjs.JSValue = null,

    /// Kembalikan antarmuka polimorfik widget (`null` untuk primitive `empty`)
    pub fn asBehavior(self: *Widget) ?WidgetBehavior {
        return switch (self.kind) {
            .empty => null,
            .list => |*list| implWidgetBehavior(List, list),
            .relative => |*rel| implWidgetBehavior(Relative, rel),
            .text => |*txt| implWidgetBehavior(TextWidget, txt),
            .input => |*inp| implWidgetBehavior(InputWidget, inp),
        };
    }

    pub fn hasExplicitWidth(self: *const Widget) bool {
        if (self.explicit_width or self.width_percent != null) return true;
        return switch (self.kind) {
            .list => |l| l.explicit_width,
            .relative => |r| r.explicit_width,
            .text => |t| t.explicit_width,
            .input => |i| i.explicit_width,
            else => false,
        };
    }

    pub fn hasExplicitHeight(self: *const Widget) bool {
        if (self.explicit_height or self.height_percent != null) return true;
        return switch (self.kind) {
            .list => |l| l.explicit_height,
            .relative => |r| r.explicit_height,
            .text => |t| t.explicit_height,
            .input => |i| i.explicit_height,
            else => false,
        };
    }

    /// Hitung ulang ukuran piksel dari ukuran persentase terhadap area konten parent
    pub fn resolvePercentSize(self: *Widget, parent_inner_w: f32, parent_inner_h: f32) void {
        if (self.width_percent) |wp| {
            const resolved_w: i32 = @intFromFloat(@round(@max(0.0, parent_inner_w * wp)));
            if (self.width != resolved_w) {
                self.width = resolved_w;
            }
        }
        if (self.height_percent) |hp| {
            const resolved_h: i32 = @intFromFloat(@round(@max(0.0, parent_inner_h * hp)));
            if (self.height != resolved_h) {
                self.height = resolved_h;
            }
        }
    }
    pub fn bounds(self: *const Widget) Rect {
        return .{
            .x = self.x,
            .y = self.y,
            .w = @floatFromInt(self.width),
            .h = @floatFromInt(self.height),
        };
    }

    /// Bounding box widget setelah dikenai transformasi animasi (translate, scale, rotate)
    pub fn transformedBounds(self: *const Widget) Rect {
        const base = self.bounds();
        if (base.isEmpty()) return .{};

        const cx = base.x + base.w * 0.5 + self.transform.tx;
        const cy = base.y + base.h * 0.5 + self.transform.ty;
        const abs_sx = @abs(self.transform.sx);
        const abs_sy = @abs(self.transform.sy);

        const has_rot = @abs(self.transform.rotate_deg) > 0.001;
        const span_w = if (has_rot)
            @sqrt(base.w * base.w + base.h * base.h) * @max(abs_sx, abs_sy)
        else
            base.w * abs_sx;
        const span_h = if (has_rot) span_w else base.h * abs_sy;

        return .{
            .x = cx - span_w * 0.5,
            .y = cy - span_h * 0.5,
            .w = span_w,
            .h = span_h,
        };
    }

    pub fn visibleBounds(self: *const Widget) Rect {
        return self.transformedBounds().intersect(self.prev_clip);
    }

    pub fn paintMargin(self: *const Widget) f32 {
        const border_pad: f32 = if (self.style) |st| st.border_width * 0.5 else 0.0;
        return 1.0 + border_pad;
    }

    pub fn damageBounds(self: *const Widget) Rect {
        const margin = self.paintMargin();
        const expanded = self.transformedBounds().outset(margin).snapToPixels();
        const clip_expanded = self.prev_clip.outset(margin).snapToPixels();
        return expanded.intersect(clip_expanded);
    }

    /// Perbarui transformasi animasi & tandai gabungan area lama + baru sebagai damage rect
    pub fn setTransform(self: *Widget, next: animation.TransformState) void {
        const old_dmg = self.damageBounds();
        self.transform = next;
        const new_dmg = self.damageBounds();

        if (!self.visible) return;
        self.paint_dirty = true;

        if (self.owner_screen_idx) |scr_idx| {
            const combined = old_dmg.merge(new_dmg);
            if (!combined.isEmpty()) {
                screen_manager.addDamageRect(scr_idx, combined);
            }
        }
    }

    /// True jika widget menutup penuh area kotaknya tanpa transparansi, rounded corner, maupun animasi aktif
    pub fn isOpaque(self: *Widget) bool {
        if (!self.visible or !self.can_opaque_fast_path) return false;
        if (!self.transform.isIdentity()) return false;
        if (self.asBehavior()) |b| {
            if (!b.canOpaque()) return false;
        }

        const st = self.style orelse return false;
        if (st.fill_color.a != 255) return false;
        if (st.border_width > 0.0) return false;

        const r = st.border_radius;
        if (r.top_left > 0.0 or r.top_right > 0.0 or r.bottom_right > 0.0 or r.bottom_left > 0.0) {
            return false;
        }
        return true;
    }

    pub fn attachToScreen(self: *Widget, screen_idx: ?usize) void {
        self.owner_screen_idx = screen_idx;
        self.paint_dirty = true;
        self.layout_dirty = true;
        if (screen_idx == null) {
            self.has_prev_bounds = false;
            self.prev_clip = .{};
        }
        if (self.asBehavior()) |b| b.attachToScreen(screen_idx);
    }

    pub fn markPaintDirty(self: *Widget) void {
        if (!self.visible) return;
        self.paint_dirty = true;
        if (self.owner_screen_idx) |scr_idx| {
            if (self.isOpaque() and self.has_prev_bounds and !self.layout_dirty) {
                screen_manager.addOpaqueWidget(scr_idx, self.handle);
                return;
            }
            const dmg = self.damageBounds();
            if (!dmg.isEmpty()) {
                screen_manager.addDamageRect(scr_idx, dmg);
            }
        }
    }

    pub fn markLayoutDirty(self: *Widget) void {
        self.layout_dirty = true;
        if (self.owner_screen_idx) |scr_idx| {
            screen_manager.markLayoutDirty(scr_idx);
        }
    }

    pub fn layout(self: *Widget, wx: f32, wy: f32, allowed_clip: Rect, suppress_damage: bool) void {
        self.x = wx;
        self.y = wy;

        const behavior = self.asBehavior();
        if (behavior) |b| b.measure(self);

        const my_rect = self.bounds();
        const visible_rect = my_rect.intersect(allowed_clip);

        const bounds_changed = !self.has_prev_bounds or
            self.prev_x != wx or self.prev_y != wy or
            self.prev_width != self.width or self.prev_height != self.height or
            self.prev_clip.x != allowed_clip.x or self.prev_clip.y != allowed_clip.y or
            self.prev_clip.w != allowed_clip.w or self.prev_clip.h != allowed_clip.h;

        if (bounds_changed) {
            const margin = self.paintMargin();
            if (self.visible and !suppress_damage) {
                if (self.owner_screen_idx) |scr_idx| {
                    if (self.has_prev_bounds) {
                        const prev_rect = Rect{
                            .x = self.prev_x,
                            .y = self.prev_y,
                            .w = @floatFromInt(self.prev_width),
                            .h = @floatFromInt(self.prev_height),
                        };
                        const prev_dmg = prev_rect.outset(margin).snapToPixels()
                            .intersect(self.prev_clip.outset(margin).snapToPixels());
                        if (!prev_dmg.isEmpty()) {
                            screen_manager.addDamageRect(scr_idx, prev_dmg);
                        }
                    }

                    const new_dmg = self.transformedBounds().outset(margin).snapToPixels()
                        .intersect(allowed_clip.outset(margin).snapToPixels());
                    if (!new_dmg.isEmpty()) {
                        screen_manager.addDamageRect(scr_idx, new_dmg);
                    }
                }
            }

            self.prev_x = wx;
            self.prev_y = wy;
            self.prev_width = self.width;
            self.prev_height = self.height;
            self.prev_clip = allowed_clip;
            self.has_prev_bounds = true;
        }

        if (behavior) |b| b.layout(self, wx, wy, visible_rect, suppress_damage);

        self.layout_dirty = false;
    }

    pub fn contains(self: *const Widget, px: f32, py: f32) bool {
        if (!self.visible) return false;
        const wf: f32 = @floatFromInt(self.width);
        const hf: f32 = @floatFromInt(self.height);
        const lx = px - self.transform.tx;
        const ly = py - self.transform.ty;
        return lx >= self.x and lx <= (self.x + wf) and ly >= self.y and ly <= (self.y + hf);
    }

    fn drawBackground(self: *const Widget) void {
        if (self.style) |st| {
            Canvas.drawRect(
                self.x,
                self.y,
                @floatFromInt(self.width),
                @floatFromInt(self.height),
                st,
            );
        }
    }

    fn contentBounds(self: *const Widget) Rect {
        const inner_x = self.x + self.padding.left;
        const inner_y = self.y + self.padding.top;
        const inner_w = @max(0.0, @as(f32, @floatFromInt(self.width)) - self.padding.horizontalTotal());
        const inner_h = @max(0.0, @as(f32, @floatFromInt(self.height)) - self.padding.verticalTotal());
        return .{ .x = inner_x, .y = inner_y, .w = inner_w, .h = inner_h };
    }

    pub fn drawOpaqueSelf(self: *Widget) void {
        self.drawBackground();
        if (self.asBehavior()) |b| {
            if (!b.isContainer()) {
                b.render(self.x + self.padding.left, self.y + self.padding.top, self.contentBounds());
            }
        }
        self.paint_dirty = false;
    }

    /// Render dengan clipping dan transformasi matriks animasi (jika aktif)
    pub fn renderClipped(self: *Widget, clip: Rect) void {
        if (!self.visible) return;

        const visible = self.transformedBounds().intersect(clip);
        if (visible.isEmpty()) return;

        const has_tx = !self.transform.isIdentity();
        if (has_tx) {
            const cx = self.x + @as(f32, @floatFromInt(self.width)) * 0.5;
            const cy = self.y + @as(f32, @floatFromInt(self.height)) * 0.5;

            if (self.transform.opacity < 0.999) {
                const alpha_u8: u8 = @intFromFloat(std.math.clamp(self.transform.opacity, 0.0, 1.0) * 255.0);
                Canvas.saveLayerAlpha(visible.x, visible.y, visible.w, visible.h, alpha_u8);
            } else {
                Canvas.save();
            }

            Canvas.translate(cx + self.transform.tx, cy + self.transform.ty);
            if (@abs(self.transform.rotate_deg) > 0.001) {
                Canvas.rotate(self.transform.rotate_deg);
            }
            if (@abs(self.transform.sx - 1.0) > 0.001 or @abs(self.transform.sy - 1.0) > 0.001) {
                Canvas.scale(self.transform.sx, self.transform.sy);
            }
            Canvas.translate(-cx, -cy);
        }

        self.drawBackground();

        if (self.asBehavior()) |b| {
            const inner_visible = if (has_tx) self.contentBounds() else self.contentBounds().intersect(visible);
            if (!inner_visible.isEmpty()) {
                if (b.isContainer()) {
                    Canvas.save();
                    Canvas.clipRect(inner_visible.x, inner_visible.y, inner_visible.w, inner_visible.h);
                    b.render(self.x, self.y, inner_visible);
                    Canvas.restore();
                } else {
                    b.render(self.x + self.padding.left, self.y + self.padding.top, inner_visible);
                }
            }
        }

        if (has_tx) {
            Canvas.restore();
        }

        self.paint_dirty = false;
    }

    fn callCallback(cx: *qjs.JSContext, cb_opt: ?qjs.JSValue, arg_opt: ?qjs.JSValue) bool {
        const cb = cb_opt orelse return false;
        if (!qjs.JS_IsFunction(cx, cb)) return false;

        const cb_copy = qjs.JS_DupValue(cx, cb);
        defer qjs.JS_FreeValue(cx, cb_copy);

        if (arg_opt) |arg| {
            var argv = [_]qjs.JSValue{arg};
            const res = qjs.JS_Call(cx, cb_copy, runtime.JS_UNDEFINED, 1, &argv);
            if (res.tag == qjs.JS_TAG_EXCEPTION) {
                runtime.handleException(cx, "<widget-event>");
            }
            qjs.JS_FreeValue(cx, res);
        } else {
            const res = qjs.JS_Call(cx, cb_copy, runtime.JS_UNDEFINED, 0, null);
            if (res.tag == qjs.JS_TAG_EXCEPTION) {
                runtime.handleException(cx, "<widget-update>");
            }
            qjs.JS_FreeValue(cx, res);
        }
        return true;
    }

    fn makePointerEventObj(cx: *qjs.JSContext, x: f32, y: f32, button: u8) qjs.JSValue {
        const obj = qjs.JS_NewObject(cx);
        _ = qjs.JS_SetPropertyStr(cx, obj, "x", qjs.JS_NewFloat64(cx, x));
        _ = qjs.JS_SetPropertyStr(cx, obj, "y", qjs.JS_NewFloat64(cx, y));
        _ = qjs.JS_SetPropertyStr(cx, obj, "button", qjs.JS_NewInt32(cx, button));
        return obj;
    }

    fn makeTouchEventObj(cx: *qjs.JSContext, t: window.TouchEventData) qjs.JSValue {
        const obj = qjs.JS_NewObject(cx);
        _ = qjs.JS_SetPropertyStr(cx, obj, "touchId", qjs.JS_NewInt64(cx, @bitCast(t.touch_id)));
        _ = qjs.JS_SetPropertyStr(cx, obj, "fingerId", qjs.JS_NewInt64(cx, @bitCast(t.finger_id)));
        _ = qjs.JS_SetPropertyStr(cx, obj, "x", qjs.JS_NewFloat64(cx, t.x));
        _ = qjs.JS_SetPropertyStr(cx, obj, "y", qjs.JS_NewFloat64(cx, t.y));
        _ = qjs.JS_SetPropertyStr(cx, obj, "dx", qjs.JS_NewFloat64(cx, t.dx));
        _ = qjs.JS_SetPropertyStr(cx, obj, "dy", qjs.JS_NewFloat64(cx, t.dy));
        _ = qjs.JS_SetPropertyStr(cx, obj, "pressure", qjs.JS_NewFloat64(cx, t.pressure));
        _ = qjs.JS_SetPropertyStr(cx, obj, "touchCount", qjs.JS_NewInt32(cx, @intCast(t.touch_count)));
        return obj;
    }

    pub fn update(self: *Widget, cx: *qjs.JSContext, dt_ms: f32) void {
        if (self.on_update != null) {
            _ = callCallback(cx, self.on_update, qjs.JS_NewFloat64(cx, dt_ms));
        }

        if (self.asBehavior()) |b| b.update(cx, dt_ms);
    }

    pub fn handleEvent(self: *Widget, cx: *qjs.JSContext, ev: window.AppEvent) bool {
        if (!self.visible) return false;

        if (self.asBehavior()) |b| {
            const forward = !b.isContainer() or switch (self.kind) {
                .list => |*l| l.is_dragging,
                else => false,
            } or switch (ev) {
                .PointerDown => |p| self.contains(p.x, p.y),
                .PointerMove => |p| self.contains(p.x, p.y),
                .PointerUp => |p| self.contains(p.x, p.y),
                .TouchDown, .TouchMove, .TouchUp, .TouchCancel => |t| self.contains(t.x, t.y),
                else => true,
            };
            if (forward and b.handleEvent(self, cx, ev)) return true;
        }

        switch (ev) {
            .PointerDown => |p| {
                if (!self.contains(p.x, p.y)) return false;
                if (self.on_pointer_down) |cb| {
                    const ev_obj = makePointerEventObj(cx, p.x - (self.x + self.transform.tx), p.y - (self.y + self.transform.ty), p.button);
                    defer qjs.JS_FreeValue(cx, ev_obj);
                    return callCallback(cx, cb, ev_obj);
                }
            },
            .PointerMove => |p| {
                if (!self.contains(p.x, p.y)) return false;
                if (self.on_pointer_move) |cb| {
                    const ev_obj = makePointerEventObj(cx, p.x - (self.x + self.transform.tx), p.y - (self.y + self.transform.ty), 0);
                    defer qjs.JS_FreeValue(cx, ev_obj);
                    return callCallback(cx, cb, ev_obj);
                }
            },
            .PointerUp => |p| {
                if (!self.contains(p.x, p.y)) return false;
                if (self.on_pointer_up) |cb| {
                    const ev_obj = makePointerEventObj(cx, p.x - (self.x + self.transform.tx), p.y - (self.y + self.transform.ty), p.button);
                    defer qjs.JS_FreeValue(cx, ev_obj);
                    return callCallback(cx, cb, ev_obj);
                }
            },
            .TouchDown => |t| {
                if (!self.contains(t.x, t.y)) return false;
                if (self.on_touch_down) |cb| {
                    var local_t = t;
                    local_t.x -= (self.x + self.transform.tx);
                    local_t.y -= (self.y + self.transform.ty);
                    const ev_obj = makeTouchEventObj(cx, local_t);
                    defer qjs.JS_FreeValue(cx, ev_obj);
                    return callCallback(cx, cb, ev_obj);
                }
            },
            .TouchMove => |t| {
                if (!self.contains(t.x, t.y)) return false;
                if (self.on_touch_move) |cb| {
                    var local_t = t;
                    local_t.x -= (self.x + self.transform.tx);
                    local_t.y -= (self.y + self.transform.ty);
                    const ev_obj = makeTouchEventObj(cx, local_t);
                    defer qjs.JS_FreeValue(cx, ev_obj);
                    return callCallback(cx, cb, ev_obj);
                }
            },
            .TouchUp, .TouchCancel => |t| {
                if (!self.contains(t.x, t.y)) return false;
                if (self.on_touch_up) |cb| {
                    var local_t = t;
                    local_t.x -= (self.x + self.transform.tx);
                    local_t.y -= (self.y + self.transform.ty);
                    const ev_obj = makeTouchEventObj(cx, local_t);
                    defer qjs.JS_FreeValue(cx, ev_obj);
                    return callCallback(cx, cb, ev_obj);
                }
            },
            else => {},
        }

        return false;
    }

    fn freeJsFn(cx: ?*qjs.JSContext, slot: *?qjs.JSValue) void {
        if (slot.*) |val| {
            if (cx) |c| qjs.JS_FreeValue(c, val);
            slot.* = null;
        }
    }

    pub fn deinitChildrenAndCallbacks(self: *Widget, allocator: std.mem.Allocator, cx: ?*qjs.JSContext) void {
        if (self.anim_handle) |ah| {
            animation.destroy(cx, ah);
            self.anim_handle = null;
        }

        freeJsFn(cx, &self.on_update);
        freeJsFn(cx, &self.on_pointer_down);
        freeJsFn(cx, &self.on_pointer_move);
        freeJsFn(cx, &self.on_pointer_up);
        freeJsFn(cx, &self.on_touch_down);
        freeJsFn(cx, &self.on_touch_move);
        freeJsFn(cx, &self.on_touch_up);

        if (self.asBehavior()) |b| b.deinit(allocator, cx);
    }
};
