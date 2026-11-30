const std = @import("std");
const qjs = @import("qjs");
const window = @import("../platform/window.zig");
const canvas = @import("../graphics/canvas.zig");
const style = @import("../graphics/style.zig");
const runtime = @import("../dsl/runtime.zig");
const js_value = @import("../dsl/js_value.zig");
const control = @import("../dsl/control_binding.zig");
const log = @import("../logger.zig");
const animation = @import("animation.zig");
const widget_pool = @import("widget/widget_pool.zig");
const selection_popup = @import("text_selection_popup.zig");
const Rect = @import("widget/widget.zig").Rect;
const WidgetHandle = widget_pool.WidgetHandle;

const MAX_SCREENS = 32;
const MAX_STACK = 32;
const MAX_PENDING_NAVS = 16;
const MAX_DAMAGE_RECTS = 16;
const MAX_OPAQUE_WIDGETS = 16;
const MAX_OFFSCREEN_SURFACES = 3;

pub const TransitionPreset = enum {
    inherit,
    none,
    fade,
    slide_left,
    slide_right,
    slide_up,
    slide_down,
    zoom_in,
    zoom_out,
    custom,

    pub fn inverse(self: TransitionPreset) TransitionPreset {
        return switch (self) {
            .slide_left => .slide_right,
            .slide_right => .slide_left,
            .slide_up => .slide_down,
            .slide_down => .slide_up,
            .zoom_in => .zoom_out,
            .zoom_out => .zoom_in,
            else => self,
        };
    }
};

pub const LayerTransformSpec = struct {
    translate: animation.Vec2Range = .{},
    scale: animation.Vec2Range = .{ .from_x = 1.0, .from_y = 1.0, .to_x = 1.0, .to_y = 1.0 },
    opacity: animation.FloatRange = .{ .from = 1.0, .to = 1.0 },

    pub fn evaluate(self: LayerTransformSpec, t: f32) animation.TransformState {
        var out = animation.TransformState{};
        if (self.translate.active) {
            out.tx = self.translate.lerpX(t);
            out.ty = self.translate.lerpY(t);
        }
        if (self.scale.active) {
            out.sx = self.scale.lerpX(t);
            out.sy = self.scale.lerpY(t);
        }
        if (self.opacity.active) {
            out.opacity = std.math.clamp(self.opacity.lerp(t), 0.0, 1.0);
        }
        return out;
    }
};

pub const TransitionSpec = struct {
    preset: TransitionPreset = .inherit,
    duration_ms: f32 = 280.0,
    easing: animation.Easing = .ease_out,
    enter: LayerTransformSpec = .{},
    exit: LayerTransformSpec = .{},
};

const ActiveTransition = struct {
    active: bool = false,
    from_idx: usize = 0,
    to_idx: usize = 0,
    spec: TransitionSpec = .{},
    elapsed_ms: f32 = 0.0,
};

pub const Screen = struct {
    active: bool = false,
    name_buf: [64:0]u8 = @splat(0),
    name_len: usize = 0,

    js_screen_obj: qjs.JSValue = runtime.JS_UNDEFINED,
    js_control_obj: qjs.JSValue = runtime.JS_UNDEFINED,
    control_builder: qjs.JSValue = runtime.JS_UNDEFINED,

    // Lifecycle callbacks
    on_ready: qjs.JSValue = runtime.JS_UNDEFINED,
    on_resumed: qjs.JSValue = runtime.JS_UNDEFINED,
    on_paused: qjs.JSValue = runtime.JS_UNDEFINED,
    on_destroyed: qjs.JSValue = runtime.JS_UNDEFINED,

    // Konfigurasi transisi khusus screen ini & riwayat transisi push terakhir
    transition: TransitionSpec = .{},
    pushed_with: TransitionSpec = .{},

    // Cache widget tree & offscreen SkSurface per screen
    control_root: ?WidgetHandle = null,
    has_rendered_control: bool = false,

    offscreen: ?canvas.OffscreenSurface = null,
    offscreen_w: i32 = 0,
    offscreen_h: i32 = 0,
    last_used_tick: u64 = 0,

    full_redraw: bool = true,
    layout_dirty: bool = true,
    damage_rects: [MAX_DAMAGE_RECTS]Rect = undefined,
    damage_count: usize = 0,

    opaque_widgets: [MAX_OPAQUE_WIDGETS]WidgetHandle = undefined,
    opaque_count: usize = 0,

    pub fn getName(self: *const Screen) []const u8 {
        return self.name_buf[0..self.name_len];
    }
};

const NavOp = enum { push, navigate, pop, destroy };

const PendingNav = struct {
    op: NavOp,
    target_idx: usize = 0,
    has_props: bool = false,
    props: qjs.JSValue = runtime.JS_UNDEFINED,
    transition: TransitionSpec = .{},
};

var screens: [MAX_SCREENS]Screen = @splat(.{});
var nav_stack: [MAX_STACK]usize = @splat(0);
var stack_len: usize = 0;
var access_clock: u64 = 0;

var default_transition: TransitionSpec = .{ .preset = .none, .duration_ms = 280.0, .easing = .ease_out };
var active_transition: ActiveTransition = .{};

// Jumlah frame presentasi yang masih perlu di-blit agar kedua swapchain buffer sinkron
var force_present_frames: u8 = 3;

var is_dispatching: bool = false;
var is_bootstrapped: bool = false;

var pending_navs: [MAX_PENDING_NAVS]PendingNav = undefined;
var pending_nav_count: usize = 0;

var pending_root: ?WidgetHandle = null;
var pending_root_screen: usize = 0;
var has_pending_root: bool = false;

pub fn requestRender() void {
    force_present_frames = 3;
}

fn touchScreenLru(scr: *Screen) void {
    access_clock +%= 1;
    scr.last_used_tick = access_clock;
}

fn rectArea(r: Rect) f32 {
    if (r.isEmpty()) return 0.0;
    return r.w * r.h;
}

fn findScreenIndex(name: []const u8) ?usize {
    for (screens, 0..) |scr, idx| {
        if (scr.active and std.mem.eql(u8, scr.getName(), name)) {
            return idx;
        }
    }
    return null;
}

fn activeScreenIndex() ?usize {
    if (stack_len == 0) return null;
    return nav_stack[stack_len - 1];
}

// --- Parsing Konfigurasi Transisi dari JS ---

fn parseTransitionPresetName(s: []const u8) TransitionPreset {
    if (std.mem.eql(u8, s, "none")) return .none;
    if (std.mem.eql(u8, s, "fade")) return .fade;
    if (std.mem.eql(u8, s, "slideLeft") or std.mem.eql(u8, s, "slide-left")) return .slide_left;
    if (std.mem.eql(u8, s, "slideRight") or std.mem.eql(u8, s, "slide-right")) return .slide_right;
    if (std.mem.eql(u8, s, "slideUp") or std.mem.eql(u8, s, "slide-up")) return .slide_up;
    if (std.mem.eql(u8, s, "slideDown") or std.mem.eql(u8, s, "slide-down")) return .slide_down;
    if (std.mem.eql(u8, s, "zoom") or std.mem.eql(u8, s, "zoomIn") or std.mem.eql(u8, s, "zoom-in")) return .zoom_in;
    if (std.mem.eql(u8, s, "zoomOut") or std.mem.eql(u8, s, "zoom-out")) return .zoom_out;
    return .inherit;
}

fn parseEasingName(s: []const u8) animation.Easing {
    if (std.mem.eql(u8, s, "linear")) return .linear;
    if (std.mem.eql(u8, s, "ease-in") or std.mem.eql(u8, s, "easeIn")) return .ease_in;
    if (std.mem.eql(u8, s, "ease-in-out") or std.mem.eql(u8, s, "easeInOut")) return .ease_in_out;
    if (std.mem.eql(u8, s, "back-out") or std.mem.eql(u8, s, "backOut")) return .back_out;
    return .ease_out;
}

fn readFiniteFloat(cx: *qjs.JSContext, val: qjs.JSValue, out: *f32) bool {
    if (val.tag == qjs.JS_TAG_UNDEFINED or val.tag == qjs.JS_TAG_NULL) return false;
    var num: f64 = 0;
    if (qjs.JS_ToFloat64(cx, &num, val) == 0 and std.math.isFinite(num)) {
        out.* = @floatCast(num);
        return true;
    }
    return false;
}

fn parseVec2Val(cx: *qjs.JSContext, v: qjs.JSValue, out_x: *f32, out_y: *f32) bool {
    if (v.tag == qjs.JS_TAG_UNDEFINED or v.tag == qjs.JS_TAG_NULL) return false;
    if (qjs.JS_IsArray(v)) {
        const v0 = qjs.JS_GetPropertyUint32(cx, v, 0);
        defer qjs.JS_FreeValue(cx, v0);
        const v1 = qjs.JS_GetPropertyUint32(cx, v, 1);
        defer qjs.JS_FreeValue(cx, v1);
        const ok_x = readFiniteFloat(cx, v0, out_x);
        const ok_y = readFiniteFloat(cx, v1, out_y);
        return ok_x or ok_y;
    }
    if (v.tag == qjs.JS_TAG_OBJECT) {
        const xv = qjs.JS_GetPropertyStr(cx, v, "x");
        defer qjs.JS_FreeValue(cx, xv);
        const yv = qjs.JS_GetPropertyStr(cx, v, "y");
        defer qjs.JS_FreeValue(cx, yv);
        const ok_x = readFiniteFloat(cx, xv, out_x);
        const ok_y = readFiniteFloat(cx, yv, out_y);
        return ok_x or ok_y;
    }
    var scalar: f32 = 0;
    if (readFiniteFloat(cx, v, &scalar)) {
        out_x.* = scalar;
        out_y.* = scalar;
        return true;
    }
    return false;
}

fn parseLayerSpec(cx: *qjs.JSContext, obj: qjs.JSValue) LayerTransformSpec {
    var layer = LayerTransformSpec{};
    if (obj.tag != qjs.JS_TAG_OBJECT) return layer;

    const tr = qjs.JS_GetPropertyStr(cx, obj, "translate");
    defer qjs.JS_FreeValue(cx, tr);
    if (tr.tag == qjs.JS_TAG_OBJECT) {
        layer.translate.active = true;
        const f = qjs.JS_GetPropertyStr(cx, tr, "from");
        defer qjs.JS_FreeValue(cx, f);
        const t = qjs.JS_GetPropertyStr(cx, tr, "to");
        defer qjs.JS_FreeValue(cx, t);
        _ = parseVec2Val(cx, f, &layer.translate.from_x, &layer.translate.from_y);
        _ = parseVec2Val(cx, t, &layer.translate.to_x, &layer.translate.to_y);
    }

    const sc = qjs.JS_GetPropertyStr(cx, obj, "scale");
    defer qjs.JS_FreeValue(cx, sc);
    if (sc.tag == qjs.JS_TAG_OBJECT) {
        layer.scale.active = true;
        const f = qjs.JS_GetPropertyStr(cx, sc, "from");
        defer qjs.JS_FreeValue(cx, f);
        const t = qjs.JS_GetPropertyStr(cx, sc, "to");
        defer qjs.JS_FreeValue(cx, t);
        _ = parseVec2Val(cx, f, &layer.scale.from_x, &layer.scale.from_y);
        _ = parseVec2Val(cx, t, &layer.scale.to_x, &layer.scale.to_y);
    }

    const op = qjs.JS_GetPropertyStr(cx, obj, "opacity");
    defer qjs.JS_FreeValue(cx, op);
    if (op.tag == qjs.JS_TAG_OBJECT) {
        layer.opacity.active = true;
        const f = qjs.JS_GetPropertyStr(cx, op, "from");
        defer qjs.JS_FreeValue(cx, f);
        const t = qjs.JS_GetPropertyStr(cx, op, "to");
        defer qjs.JS_FreeValue(cx, t);
        _ = readFiniteFloat(cx, f, &layer.opacity.from);
        _ = readFiniteFloat(cx, t, &layer.opacity.to);
    }

    return layer;
}

fn parseTransitionArg(cx: *qjs.JSContext, val: qjs.JSValue) TransitionSpec {
    var spec = TransitionSpec{};
    if (val.tag == qjs.JS_TAG_UNDEFINED or val.tag == qjs.JS_TAG_NULL) return spec;

    if (val.tag == qjs.JS_TAG_STRING) {
        if (qjs.JS_ToCStringLen2(cx, null, val, false)) |ptr| {
            defer qjs.JS_FreeCString(cx, ptr);
            spec.preset = parseTransitionPresetName(std.mem.span(ptr));
        }
        return spec;
    }

    if (val.tag == qjs.JS_TAG_OBJECT) {
        const type_val = qjs.JS_GetPropertyStr(cx, val, "type");
        defer qjs.JS_FreeValue(cx, type_val);
        if (type_val.tag == qjs.JS_TAG_STRING) {
            if (qjs.JS_ToCStringLen2(cx, null, type_val, false)) |ptr| {
                defer qjs.JS_FreeCString(cx, ptr);
                spec.preset = parseTransitionPresetName(std.mem.span(ptr));
            }
        } else {
            const tr_val = qjs.JS_GetPropertyStr(cx, val, "transition");
            defer qjs.JS_FreeValue(cx, tr_val);
            if (tr_val.tag == qjs.JS_TAG_STRING) {
                if (qjs.JS_ToCStringLen2(cx, null, tr_val, false)) |ptr| {
                    defer qjs.JS_FreeCString(cx, ptr);
                    spec.preset = parseTransitionPresetName(std.mem.span(ptr));
                }
            }
        }

        const dur_val = qjs.JS_GetPropertyStr(cx, val, "duration");
        defer qjs.JS_FreeValue(cx, dur_val);
        var dur: f32 = 280.0;
        if (readFiniteFloat(cx, dur_val, &dur) and dur > 0.0) {
            spec.duration_ms = dur;
        }

        const ease_val = qjs.JS_GetPropertyStr(cx, val, "easing");
        defer qjs.JS_FreeValue(cx, ease_val);
        if (ease_val.tag == qjs.JS_TAG_STRING) {
            if (qjs.JS_ToCStringLen2(cx, null, ease_val, false)) |ptr| {
                defer qjs.JS_FreeCString(cx, ptr);
                spec.easing = parseEasingName(std.mem.span(ptr));
            }
        }

        const enter_val = qjs.JS_GetPropertyStr(cx, val, "enter");
        defer qjs.JS_FreeValue(cx, enter_val);
        const exit_val = qjs.JS_GetPropertyStr(cx, val, "exit");
        defer qjs.JS_FreeValue(cx, exit_val);
        if (enter_val.tag == qjs.JS_TAG_OBJECT or exit_val.tag == qjs.JS_TAG_OBJECT) {
            spec.preset = .custom;
            spec.enter = parseLayerSpec(cx, enter_val);
            spec.exit = parseLayerSpec(cx, exit_val);
        }
    }

    return spec;
}

fn resolveTransition(explicit: TransitionSpec, screen_default: TransitionSpec) TransitionSpec {
    var out = default_transition;
    if (screen_default.preset != .inherit) {
        out = screen_default;
    }
    if (explicit.preset != .inherit) {
        out = explicit;
    } else {
        if (explicit.duration_ms != 280.0) out.duration_ms = explicit.duration_ms;
        if (explicit.easing != .ease_out) out.easing = explicit.easing;
    }
    return out;
}

fn startTransition(from_idx: usize, to_idx: usize, spec: TransitionSpec) void {
    if (from_idx == to_idx) return;
    if (spec.preset == .none or spec.preset == .inherit) return;
    if (from_idx >= MAX_SCREENS or !screens[from_idx].active) return;
    if (to_idx >= MAX_SCREENS or !screens[to_idx].active) return;

    active_transition = .{
        .active = true,
        .from_idx = from_idx,
        .to_idx = to_idx,
        .spec = spec,
        .elapsed_ms = 0.0,
    };
    requestRender();
}

// --- Damage Tracking ---

fn coalesceRectAt(scr: *Screen, start_idx: usize) void {
    var idx = start_idx;
    var did_merge = true;
    while (did_merge) {
        did_merge = false;
        var i: usize = 0;
        while (i < scr.damage_count) {
            if (i != idx and scr.damage_rects[i].intersects(scr.damage_rects[idx])) {
                scr.damage_rects[idx] = scr.damage_rects[idx].merge(scr.damage_rects[i]);
                scr.damage_count -= 1;
                if (i < scr.damage_count) {
                    scr.damage_rects[i] = scr.damage_rects[scr.damage_count];
                    if (idx == scr.damage_count) {
                        idx = i;
                    }
                }
                did_merge = true;
            } else {
                i += 1;
            }
        }
    }
}

pub fn addDamageRect(screen_idx: usize, raw_rect: Rect) void {
    if (screen_idx >= MAX_SCREENS or !screens[screen_idx].active) return;
    const scr = &screens[screen_idx];
    const new_rect = raw_rect.snapToPixels();
    if (scr.full_redraw or new_rect.isEmpty()) return;

    if (activeScreenIndex()) |act| {
        if (act == screen_idx) requestRender();
    }

    var merged = new_rect;
    var did_merge = true;
    while (did_merge) {
        did_merge = false;
        var i: usize = 0;
        while (i < scr.damage_count) {
            if (scr.damage_rects[i].intersects(merged)) {
                merged = scr.damage_rects[i].merge(merged);
                scr.damage_count -= 1;
                scr.damage_rects[i] = scr.damage_rects[scr.damage_count];
                did_merge = true;
            } else {
                i += 1;
            }
        }
    }

    if (scr.damage_count < MAX_DAMAGE_RECTS) {
        scr.damage_rects[scr.damage_count] = merged;
        scr.damage_count += 1;
        return;
    }

    var best_a: usize = 0;
    var best_b: usize = MAX_DAMAGE_RECTS;
    var best_waste: f32 = std.math.inf(f32);
    const new_area = rectArea(merged);

    for (0..MAX_DAMAGE_RECTS) |i| {
        const u = scr.damage_rects[i].merge(merged);
        const waste = rectArea(u) - (rectArea(scr.damage_rects[i]) + new_area);
        if (waste < best_waste) {
            best_waste = waste;
            best_a = i;
            best_b = MAX_DAMAGE_RECTS;
        }
    }

    for (0..MAX_DAMAGE_RECTS) |i| {
        const area_i = rectArea(scr.damage_rects[i]);
        for ((i + 1)..MAX_DAMAGE_RECTS) |j| {
            const u = scr.damage_rects[i].merge(scr.damage_rects[j]);
            const waste = rectArea(u) - (area_i + rectArea(scr.damage_rects[j]));
            if (waste < best_waste) {
                best_waste = waste;
                best_a = i;
                best_b = j;
            }
        }
    }

    if (best_b == MAX_DAMAGE_RECTS) {
        scr.damage_rects[best_a] = scr.damage_rects[best_a].merge(merged);
        coalesceRectAt(scr, best_a);
    } else {
        scr.damage_rects[best_a] = scr.damage_rects[best_a].merge(scr.damage_rects[best_b]);
        scr.damage_rects[best_b] = merged;
        coalesceRectAt(scr, best_a);
        if (best_b < scr.damage_count) {
            coalesceRectAt(scr, best_b);
        }
    }
}

pub fn addOpaqueWidget(screen_idx: usize, handle: WidgetHandle) void {
    if (screen_idx >= MAX_SCREENS or !screens[screen_idx].active) return;
    const scr = &screens[screen_idx];
    if (scr.full_redraw) return;

    if (activeScreenIndex()) |act| {
        if (act == screen_idx) requestRender();
    }

    for (scr.opaque_widgets[0..scr.opaque_count]) |existing| {
        if (existing.index == handle.index and existing.generation == handle.generation) {
            return;
        }
    }

    if (scr.opaque_count < MAX_OPAQUE_WIDGETS) {
        scr.opaque_widgets[scr.opaque_count] = handle;
        scr.opaque_count += 1;
        return;
    }

    if (widget_pool.get(handle)) |w| {
        const dmg = w.damageBounds();
        if (!dmg.isEmpty()) {
            addDamageRect(screen_idx, dmg);
        }
    }
}

pub fn markLayoutDirty(screen_idx: usize) void {
    if (screen_idx >= MAX_SCREENS or !screens[screen_idx].active) return;
    screens[screen_idx].layout_dirty = true;
    if (activeScreenIndex()) |act| {
        if (act == screen_idx) requestRender();
    }
}

// --- Lifecycle & Navigation ---

fn fireLifecycle(cx: *qjs.JSContext, scr: *const Screen, cb: qjs.JSValue, tag: []const u8) void {
    if (!scr.active or !qjs.JS_IsFunction(cx, cb)) return;

    const cb_copy = qjs.JS_DupValue(cx, cb);
    defer qjs.JS_FreeValue(cx, cb_copy);

    var argv = [_]qjs.JSValue{scr.js_screen_obj};
    const res = qjs.JS_Call(cx, cb_copy, scr.js_screen_obj, 1, &argv);
    if (res.tag == qjs.JS_TAG_EXCEPTION) {
        runtime.handleException(cx, tag);
    }
    qjs.JS_FreeValue(cx, res);
}

fn buildScreenControl(cx: *qjs.JSContext, idx: usize) void {
    if (idx >= MAX_SCREENS or !screens[idx].active) return;
    const scr = &screens[idx];

    if (qjs.JS_IsFunction(cx, scr.control_builder)) {
        const cb_copy = qjs.JS_DupValue(cx, scr.control_builder);
        defer qjs.JS_FreeValue(cx, cb_copy);

        var argv = [_]qjs.JSValue{scr.js_control_obj};
        const res = qjs.JS_Call(cx, cb_copy, scr.js_screen_obj, 1, &argv);
        if (res.tag == qjs.JS_TAG_EXCEPTION) {
            runtime.handleException(cx, "<screen-render>");
        }
        qjs.JS_FreeValue(cx, res);
    }

    scr.has_rendered_control = true;
    scr.full_redraw = true;
    scr.layout_dirty = true;
    scr.opaque_count = 0;
    touchScreenLru(scr);
    requestRender();
    fireLifecycle(cx, scr, scr.on_ready, "<screen-onReady>");
}

fn destroyScreenNow(cx: *qjs.JSContext, target_idx: usize) void {
    if (target_idx >= MAX_SCREENS or !screens[target_idx].active) return;

    if (active_transition.active and
        (active_transition.from_idx == target_idx or active_transition.to_idx == target_idx))
    {
        active_transition.active = false;
    }

    const was_top = if (activeScreenIndex()) |top| top == target_idx else false;

    var write_pos: usize = 0;
    for (0..stack_len) |read_pos| {
        if (nav_stack[read_pos] != target_idx) {
            nav_stack[write_pos] = nav_stack[read_pos];
            write_pos += 1;
        }
    }
    stack_len = write_pos;

    const scr = &screens[target_idx];
    fireLifecycle(cx, scr, scr.on_destroyed, "<screen-onDestroyed>");

    if (scr.offscreen) |off| {
        canvas.destroyOffscreen(off);
        scr.offscreen = null;
    }

    if (scr.control_root) |root_h| {
        widget_pool.destroyHandle(root_h, cx);
        scr.control_root = null;
    }

    js_value.free(cx, scr.control_builder);
    js_value.free(cx, scr.on_ready);
    js_value.free(cx, scr.on_resumed);
    js_value.free(cx, scr.on_paused);
    js_value.free(cx, scr.on_destroyed);
    js_value.free(cx, scr.js_control_obj);
    js_value.free(cx, scr.js_screen_obj);

    scr.* = .{};

    if (was_top) {
        requestRender();
        if (activeScreenIndex()) |new_top_idx| {
            const new_top = &screens[new_top_idx];
            touchScreenLru(new_top);
            if (!new_top.has_rendered_control) {
                buildScreenControl(cx, new_top_idx);
            } else {
                fireLifecycle(cx, new_top, new_top.on_resumed, "<screen-onResumed>");
            }
        }
    }
}

fn applyNav(cx: *qjs.JSContext, nav: PendingNav) void {
    switch (nav.op) {
        .push => {
            if (stack_len >= MAX_STACK or !screens[nav.target_idx].active) {
                if (nav.has_props) qjs.JS_FreeValue(cx, nav.props);
                return;
            }
            const prev_opt = activeScreenIndex();
            if (prev_opt) |prev_idx| {
                if (prev_idx != nav.target_idx) {
                    fireLifecycle(cx, &screens[prev_idx], screens[prev_idx].on_paused, "<screen-onPaused>");
                }
            }
            nav_stack[stack_len] = nav.target_idx;
            stack_len += 1;

            const scr = &screens[nav.target_idx];
            const resolved = resolveTransition(nav.transition, scr.transition);
            scr.pushed_with = resolved;

            touchScreenLru(scr);
            requestRender();
            if (nav.has_props) {
                _ = qjs.JS_SetPropertyStr(cx, scr.js_screen_obj, "props", nav.props);
                buildScreenControl(cx, nav.target_idx);
            } else if (!scr.has_rendered_control) {
                buildScreenControl(cx, nav.target_idx);
            } else {
                fireLifecycle(cx, scr, scr.on_resumed, "<screen-onResumed>");
            }

            if (prev_opt) |prev_idx| {
                startTransition(prev_idx, nav.target_idx, resolved);
            }
        },
        .navigate => {
            if (!screens[nav.target_idx].active) {
                if (nav.has_props) qjs.JS_FreeValue(cx, nav.props);
                return;
            }
            const prev_opt = activeScreenIndex();
            if (prev_opt) |prev_idx| {
                if (prev_idx != nav.target_idx) {
                    fireLifecycle(cx, &screens[prev_idx], screens[prev_idx].on_paused, "<screen-onPaused>");
                }
            }
            if (stack_len == 0) {
                nav_stack[0] = nav.target_idx;
                stack_len = 1;
            } else {
                nav_stack[stack_len - 1] = nav.target_idx;
            }

            const scr = &screens[nav.target_idx];
            const resolved = resolveTransition(nav.transition, scr.transition);

            touchScreenLru(scr);
            requestRender();
            if (nav.has_props) {
                _ = qjs.JS_SetPropertyStr(cx, scr.js_screen_obj, "props", nav.props);
                buildScreenControl(cx, nav.target_idx);
            } else if (!scr.has_rendered_control) {
                buildScreenControl(cx, nav.target_idx);
            } else {
                fireLifecycle(cx, scr, scr.on_resumed, "<screen-onResumed>");
            }

            if (prev_opt) |prev_idx| {
                startTransition(prev_idx, nav.target_idx, resolved);
            }
        },
        .pop => {
            if (nav.has_props) qjs.JS_FreeValue(cx, nav.props);
            if (stack_len > 1) {
                const old_top_idx = nav_stack[stack_len - 1];
                const old_pushed = screens[old_top_idx].pushed_with;
                fireLifecycle(cx, &screens[old_top_idx], screens[old_top_idx].on_paused, "<screen-onPaused>");

                stack_len -= 1;
                const prev_idx = nav_stack[stack_len - 1];
                const prev_scr = &screens[prev_idx];

                // Jika pop() tanpa argumen eksplisit, otomatis balik arah transisi push sebelumnya
                var pop_spec = nav.transition;
                if (pop_spec.preset == .inherit and old_pushed.preset != .inherit and old_pushed.preset != .none) {
                    pop_spec = old_pushed;
                    pop_spec.preset = old_pushed.preset.inverse();
                }
                const resolved = resolveTransition(pop_spec, prev_scr.transition);

                touchScreenLru(prev_scr);
                requestRender();
                if (!prev_scr.has_rendered_control) {
                    buildScreenControl(cx, prev_idx);
                } else {
                    fireLifecycle(cx, prev_scr, prev_scr.on_resumed, "<screen-onResumed>");
                }

                startTransition(old_top_idx, prev_idx, resolved);
            }
        },
        .destroy => {
            if (nav.has_props) qjs.JS_FreeValue(cx, nav.props);
            destroyScreenNow(cx, nav.target_idx);
        },
    }
}

fn applyRootNow(cx: *qjs.JSContext, screen_idx: usize, root_handle: WidgetHandle) void {
    const scr = &screens[screen_idx];
    if (scr.control_root) |old_h| {
        if (old_h.index != root_handle.index or old_h.generation != root_handle.generation) {
            widget_pool.destroyHandle(old_h, cx);
        }
    }
    scr.control_root = root_handle;
    if (widget_pool.get(root_handle)) |w| {
        w.attachToScreen(screen_idx);
    }
    scr.full_redraw = true;
    scr.layout_dirty = true;
    scr.damage_count = 0;
    scr.opaque_count = 0;
    if (activeScreenIndex()) |act| {
        if (act == screen_idx) requestRender();
    }
}

pub fn flushPending(cx: *qjs.JSContext) void {
    if (has_pending_root) {
        const idx = pending_root_screen;
        if (pending_root) |h| {
            if (idx < MAX_SCREENS and screens[idx].active) {
                applyRootNow(cx, idx, h);
            } else {
                widget_pool.destroyHandle(h, cx);
            }
        }
        pending_root = null;
        has_pending_root = false;
    }

    while (pending_nav_count > 0) {
        const current = pending_navs[0];
        for (1..pending_nav_count) |i| {
            pending_navs[i - 1] = pending_navs[i];
        }
        pending_nav_count -= 1;
        applyNav(cx, current);
    }
}

pub fn setScreenRoot(cx: *qjs.JSContext, screen_idx: usize, root_handle: WidgetHandle) void {
    if (screen_idx >= MAX_SCREENS or !screens[screen_idx].active) {
        widget_pool.destroyHandle(root_handle, cx);
        return;
    }

    if (is_dispatching) {
        if (has_pending_root) {
            if (pending_root) |old_pending| {
                widget_pool.destroyHandle(old_pending, cx);
            }
        }
        pending_root = root_handle;
        pending_root_screen = screen_idx;
        has_pending_root = true;
        return;
    }

    applyRootNow(cx, screen_idx, root_handle);
}

pub fn setControlBuilder(cx: *qjs.JSContext, screen_idx: usize, cb: qjs.JSValue) void {
    if (screen_idx >= MAX_SCREENS or !screens[screen_idx].active) return;
    const scr = &screens[screen_idx];

    js_value.free(cx, scr.control_builder);
    scr.control_builder = qjs.JS_DupValue(cx, cb);
    scr.has_rendered_control = false;

    if (is_bootstrapped) {
        if (activeScreenIndex()) |act_idx| {
            if (act_idx == screen_idx) {
                buildScreenControl(cx, screen_idx);
            }
        }
    }
}

fn enqueueNav(cx: *qjs.JSContext, nav: PendingNav) void {
    if (is_dispatching) {
        if (pending_nav_count >= MAX_PENDING_NAVS) {
            if (nav.has_props) qjs.JS_FreeValue(cx, nav.props);
            return;
        }
        pending_navs[pending_nav_count] = nav;
        pending_nav_count += 1;
    } else {
        applyNav(cx, nav);
    }
}

fn queueNavigation(
    cx: *qjs.JSContext,
    op: NavOp,
    name_opt: ?[]const u8,
    props_opt: ?qjs.JSValue,
    trans_opt: ?qjs.JSValue,
) void {
    var target_idx: usize = 0;
    if (op != .pop) {
        const name = name_opt orelse return;
        target_idx = findScreenIndex(name) orelse {
            log.errParts("Screen", .{ "Screen ", name, " tidak ditemukan" });
            return;
        };
    }

    var has_props = false;
    var dup_props: qjs.JSValue = runtime.JS_UNDEFINED;
    if (props_opt) |p| {
        if (p.tag != qjs.JS_TAG_UNDEFINED and p.tag != qjs.JS_TAG_NULL) {
            has_props = true;
            dup_props = qjs.JS_DupValue(cx, p);
        }
    }

    const trans_spec = if (trans_opt) |tv| parseTransitionArg(cx, tv) else TransitionSpec{};

    enqueueNav(cx, .{
        .op = op,
        .target_idx = target_idx,
        .has_props = has_props,
        .props = dup_props,
        .transition = trans_spec,
    });
}

fn extractNameAndProps(cx: *qjs.JSContext, argc: c_int, argv: [*c]qjs.JSValue, op: NavOp) void {
    if (op == .pop) {
        const trans_opt: ?qjs.JSValue = if (argc >= 1) argv[0] else null;
        queueNavigation(cx, .pop, null, null, trans_opt);
        return;
    }
    if (argc < 1 or argv[0].tag != qjs.JS_TAG_STRING) {
        _ = qjs.JS_ThrowTypeError(cx, "Nama screen harus berupa string");
        return;
    }
    const name_ptr = qjs.JS_ToCStringLen2(cx, null, argv[0], false) orelse return;
    defer qjs.JS_FreeCString(cx, name_ptr);

    const props_opt: ?qjs.JSValue = if (argc >= 2) argv[1] else null;
    const trans_opt: ?qjs.JSValue = if (argc >= 3) argv[2] else null;
    queueNavigation(cx, op, std.mem.span(name_ptr), props_opt, trans_opt);
}

fn readOwnerScreenIndex(cx: *qjs.JSContext, obj: qjs.JSValue) ?usize {
    const idx_val = qjs.JS_GetPropertyStr(cx, obj, "__screenIndex");
    defer qjs.JS_FreeValue(cx, idx_val);

    var idx: i32 = -1;
    if (qjs.JS_ToInt32(cx, &idx, idx_val) == 0 and idx >= 0) {
        return @intCast(idx);
    }
    return null;
}

fn jsNavNavigate(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    extractNameAndProps(cx, argc, argv, .navigate);
    return runtime.JS_UNDEFINED;
}

fn jsNavPush(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    extractNameAndProps(cx, argc, argv, .push);
    return runtime.JS_UNDEFINED;
}

fn jsNavPop(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    extractNameAndProps(cx, argc, argv, .pop);
    return runtime.JS_UNDEFINED;
}

fn jsNavDestroy(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        const name_ptr = qjs.JS_ToCStringLen2(cx, null, argv[0], false) orelse return runtime.JS_UNDEFINED;
        defer qjs.JS_FreeCString(cx, name_ptr);
        queueNavigation(cx, .destroy, std.mem.span(name_ptr), null, null);
        return runtime.JS_UNDEFINED;
    }

    if (readOwnerScreenIndex(cx, this_val)) |idx| {
        enqueueNav(cx, .{ .op = .destroy, .target_idx = idx });
    } else {
        _ = qjs.JS_ThrowTypeError(cx, "window.screen.destroy() membutuhkan nama screen (string)");
    }
    return runtime.JS_UNDEFINED;
}

fn jsSetTransition(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        const parsed = parseTransitionArg(cx, argv[0]);
        if (readOwnerScreenIndex(cx, this_val)) |idx| {
            if (idx < MAX_SCREENS and screens[idx].active) {
                screens[idx].transition = parsed;
            }
            return qjs.JS_DupValue(cx, this_val);
        } else {
            default_transition = parsed;
        }
    }
    return runtime.JS_UNDEFINED;
}

fn bindScreenLifecycle(comptime field: []const u8) qjs.JSCFunction {
    return struct {
        fn call(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
            const cx = c orelse return runtime.JS_UNDEFINED;
            if (argc >= 1 and qjs.JS_IsFunction(cx, argv[0])) {
                if (readOwnerScreenIndex(cx, this_val)) |idx| {
                    if (idx < MAX_SCREENS and screens[idx].active) {
                        const slot = &@field(screens[idx], field);
                        js_value.free(cx, slot.*);
                        slot.* = qjs.JS_DupValue(cx, argv[0]);
                    }
                }
            }
            return qjs.JS_DupValue(cx, this_val);
        }
    }.call;
}

fn jsScreenRender(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc < 1 or !qjs.JS_IsFunction(cx, argv[0])) {
        return qjs.JS_ThrowTypeError(cx, "screen.render() membutuhkan callback function");
    }
    if (readOwnerScreenIndex(cx, this_val)) |idx| {
        setControlBuilder(cx, idx, argv[0]);
    }
    return qjs.JS_DupValue(cx, this_val);
}

pub fn addScreen(cx: *qjs.JSContext, name: []const u8) qjs.JSValue {
    if (findScreenIndex(name)) |existing_idx| {
        return qjs.JS_DupValue(cx, screens[existing_idx].js_screen_obj);
    }

    for (&screens, 0..) |*scr, idx| {
        if (!scr.active) {
            const copy_len = @min(name.len, scr.name_buf.len - 1);
            @memset(&scr.name_buf, 0);
            @memcpy(scr.name_buf[0..copy_len], name[0..copy_len]);
            scr.name_len = copy_len;
            scr.active = true;
            scr.full_redraw = true;
            scr.layout_dirty = true;
            touchScreenLru(scr);

            const screen_obj = qjs.JS_NewObject(cx);
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "__screenIndex", qjs.JS_NewInt32(cx, @intCast(idx)));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "name", qjs.JS_NewString(cx, @ptrCast(&scr.name_buf)));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "props", qjs.JS_NewObject(cx));

            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "render", runtime.jsNewCFunction(cx, jsScreenRender, "render", 1));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "transition", runtime.jsNewCFunction(cx, jsSetTransition, "transition", 1));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "navigate", runtime.jsNewCFunction(cx, jsNavNavigate, "navigate", 3));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "push", runtime.jsNewCFunction(cx, jsNavPush, "push", 3));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "pop", runtime.jsNewCFunction(cx, jsNavPop, "pop", 1));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "destroy", runtime.jsNewCFunction(cx, jsNavDestroy, "destroy", 1));

            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "onReady", runtime.jsNewCFunction(cx, bindScreenLifecycle("on_ready"), "onReady", 1));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "onResumed", runtime.jsNewCFunction(cx, bindScreenLifecycle("on_resumed"), "onResumed", 1));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "onPaused", runtime.jsNewCFunction(cx, bindScreenLifecycle("on_paused"), "onPaused", 1));
            _ = qjs.JS_SetPropertyStr(cx, screen_obj, "onDestroyed", runtime.jsNewCFunction(cx, bindScreenLifecycle("on_destroyed"), "onDestroyed", 1));

            scr.js_screen_obj = qjs.JS_DupValue(cx, screen_obj);
            scr.js_control_obj = control.createControlObject(cx, @intCast(idx));

            if (stack_len == 0) {
                nav_stack[0] = idx;
                stack_len = 1;
            }
            return screen_obj;
        }
    }

    return qjs.JS_ThrowRangeError(cx, "Batas maksimum screen tercapai");
}

fn jsScreenAdd(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc < 1 or argv[0].tag != qjs.JS_TAG_STRING) {
        return qjs.JS_ThrowTypeError(cx, "window.screen.add() membutuhkan nama screen (string)");
    }
    const name_ptr = qjs.JS_ToCStringLen2(cx, null, argv[0], false) orelse return runtime.JS_UNDEFINED;
    defer qjs.JS_FreeCString(cx, name_ptr);

    return addScreen(cx, std.mem.span(name_ptr));
}

pub fn createScreenNamespace(cx: *qjs.JSContext) qjs.JSValue {
    const obj = qjs.JS_NewObject(cx);
    _ = qjs.JS_SetPropertyStr(cx, obj, "add", runtime.jsNewCFunction(cx, jsScreenAdd, "add", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "transition", runtime.jsNewCFunction(cx, jsSetTransition, "transition", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "navigate", runtime.jsNewCFunction(cx, jsNavNavigate, "navigate", 3));
    _ = qjs.JS_SetPropertyStr(cx, obj, "push", runtime.jsNewCFunction(cx, jsNavPush, "push", 3));
    _ = qjs.JS_SetPropertyStr(cx, obj, "pop", runtime.jsNewCFunction(cx, jsNavPop, "pop", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "destroy", runtime.jsNewCFunction(cx, jsNavDestroy, "destroy", 1));
    return obj;
}

pub fn bootstrap(cx: *qjs.JSContext) void {
    is_bootstrapped = true;
    requestRender();
    if (activeScreenIndex()) |idx| {
        if (!screens[idx].has_rendered_control) {
            buildScreenControl(cx, idx);
        }
    }
    flushPending(cx);
}

pub fn handleEvent(cx: *qjs.JSContext, ev: window.AppEvent) void {
    // Callback JS boleh memutasi tree, tetapi penghancuran widget ditunda
    // sampai traversal event selesai.
    widget_pool.beginDispatch();
    defer widget_pool.endDispatch(cx);

    // Abaikan input pointer/sentuh selama transisi antar-layar berlangsung
    if (active_transition.active) {
        switch (ev) {
            .PointerDown, .PointerMove, .PointerUp, .TouchDown, .TouchMove, .TouchUp, .TouchCancel => return,
            else => {},
        }
    }

    switch (ev) {
        .PointerMove => {},
        else => requestRender(),
    }

    // Popup seleksi berada di atas widget mana pun, jadi ia boleh memakan
    // event lebih dulu. Kalau diketuk di luar popup, popup menyuruh lanjut.
    if (selection_popup.handleEvent(cx, ev)) return;

    const idx = activeScreenIndex() orelse return;
    if (screens[idx].control_root) |root_h| {
        if (widget_pool.get(root_h)) |w| {
            is_dispatching = true;
            _ = w.handleEvent(cx, ev);
            is_dispatching = false;
            flushPending(cx);
        }
    }
}

pub fn update(cx: *qjs.JSContext, dt_ms: f32) void {
    // animation.tickAll memanggil onComplete JS yang bisa menghancurkan widget.
    widget_pool.beginDispatch();
    defer widget_pool.endDispatch(cx);

    animation.tickAll(cx, dt_ms);

    if (active_transition.active) {
        active_transition.elapsed_ms += dt_ms;
        if (active_transition.elapsed_ms >= active_transition.spec.duration_ms) {
            active_transition.active = false;
        }
        requestRender();
    }

    const idx = activeScreenIndex() orelse return;
    if (screens[idx].control_root) |root_h| {
        if (widget_pool.get(root_h)) |w| {
            is_dispatching = true;
            w.update(cx, dt_ms);
            is_dispatching = false;
            flushPending(cx);
        }
    }
}

/// Mengembalikan `false` saat seluruh UI sedang diam sehingga frame GPU bisa dilewati
pub fn needsRender(win_w: i32, win_h: i32) bool {
    if (win_w <= 0 or win_h <= 0) return false;
    if (active_transition.active) return true;
    if (force_present_frames > 0) return true;
    if (selection_popup.isActive()) return true;

    const idx = activeScreenIndex() orelse return false;
    const scr = &screens[idx];

    if (scr.offscreen == null or scr.offscreen_w != win_w or scr.offscreen_h != win_h) return true;
    if (scr.full_redraw or scr.layout_dirty or scr.damage_count > 0 or scr.opaque_count > 0) return true;

    return false;
}

pub fn isIdle(win_w: i32, win_h: i32) bool {
    return !needsRender(win_w, win_h);
}

fn evictLeastRecentlyUsedOffscreen(keep_idx: usize, keep_idx2: ?usize) void {
    var active_surfaces: usize = 0;
    for (screens) |s| {
        if (s.active and s.offscreen != null) {
            active_surfaces += 1;
        }
    }

    while (active_surfaces >= MAX_OFFSCREEN_SURFACES) {
        var victim_idx: ?usize = null;
        var oldest_tick: u64 = std.math.maxInt(u64);

        for (screens, 0..) |s, i| {
            if (i == keep_idx) continue;
            if (keep_idx2) |k2| {
                if (i == k2) continue;
            }
            if (s.active and s.offscreen != null and s.last_used_tick <= oldest_tick) {
                oldest_tick = s.last_used_tick;
                victim_idx = i;
            }
        }

        const v_idx = victim_idx orelse break;
        if (screens[v_idx].offscreen) |off| {
            canvas.destroyOffscreen(off);
        }
        screens[v_idx].offscreen = null;
        screens[v_idx].offscreen_w = 0;
        screens[v_idx].offscreen_h = 0;
        screens[v_idx].full_redraw = true;
        screens[v_idx].damage_count = 0;
        screens[v_idx].opaque_count = 0;
        active_surfaces -= 1;
    }
}

fn ensureOffscreenSurface(scr: *Screen, current_idx: usize, win_w: i32, win_h: i32) ?canvas.OffscreenSurface {
    if (win_w <= 0 or win_h <= 0) return null;
    touchScreenLru(scr);

    if (scr.offscreen != null and scr.offscreen_w == win_w and scr.offscreen_h == win_h) {
        return scr.offscreen;
    }

    if (scr.offscreen) |old| {
        canvas.destroyOffscreen(old);
        scr.offscreen = null;
    }

    const protected_from: ?usize = if (active_transition.active) active_transition.from_idx else null;
    evictLeastRecentlyUsedOffscreen(current_idx, protected_from);

    scr.offscreen = canvas.createOffscreen(win_w, win_h);
    scr.offscreen_w = win_w;
    scr.offscreen_h = win_h;
    scr.full_redraw = true;
    scr.layout_dirty = true;
    scr.damage_count = 0;
    scr.opaque_count = 0;

    return scr.offscreen;
}

fn overlapsAnyDamageRect(scr: *const Screen, r: Rect) bool {
    for (0..scr.damage_count) |i| {
        if (scr.damage_rects[i].intersects(r)) return true;
    }
    return false;
}

fn updateScreenOffscreen(idx: usize, win_w: i32, win_h: i32) ?canvas.OffscreenSurface {
    if (idx >= MAX_SCREENS or !screens[idx].active) return null;
    const scr = &screens[idx];

    const surface = ensureOffscreenSurface(scr, idx, win_w, win_h) orelse return null;
    const root_h = scr.control_root orelse return surface;
    const root_w = widget_pool.get(root_h) orelse return surface;

    const viewport = Rect{
        .x = 0,
        .y = 0,
        .w = @floatFromInt(win_w),
        .h = @floatFromInt(win_h),
    };

    if (scr.layout_dirty) {
        for (0..scr.opaque_count) |i| {
            if (widget_pool.get(scr.opaque_widgets[i])) |w| {
                const dmg = w.damageBounds();
                if (!dmg.isEmpty()) addDamageRect(idx, dmg);
            }
        }
        scr.opaque_count = 0;

        root_w.resolvePercentSize(viewport.w, viewport.h);
        root_w.layout(0, 0, viewport, false);
        scr.layout_dirty = false;
    }

    if (scr.full_redraw) {
        if (canvas.beginOffscreen(surface)) {
            canvas.clearRect(0, 0, viewport.w, viewport.h);
            canvas.save();
            canvas.clipRect(viewport.x, viewport.y, viewport.w, viewport.h);
            root_w.renderClipped(viewport);
            canvas.restore();
            canvas.endOffscreen();
        }
        scr.full_redraw = false;
        scr.damage_count = 0;
        scr.opaque_count = 0;
    } else if (scr.opaque_count > 0 or scr.damage_count > 0) {
        for (0..scr.opaque_count) |i| {
            if (widget_pool.get(scr.opaque_widgets[i])) |w| {
                if (!w.isOpaque()) {
                    const dmg = w.damageBounds();
                    if (!dmg.isEmpty()) addDamageRect(idx, dmg);
                }
            }
        }

        if (canvas.beginOffscreen(surface)) {
            for (0..scr.opaque_count) |i| {
                const w = widget_pool.get(scr.opaque_widgets[i]) orelse continue;
                if (!w.isOpaque()) continue;

                const dmg = w.damageBounds();
                if (dmg.isEmpty() or overlapsAnyDamageRect(scr, dmg)) continue;

                const vis = w.visibleBounds().intersect(viewport);
                if (vis.isEmpty()) continue;

                canvas.save();
                canvas.clipRect(vis.x, vis.y, vis.w, vis.h);
                w.drawOpaqueSelf();
                canvas.restore();
            }

            for (0..scr.damage_count) |i| {
                const r = scr.damage_rects[i].intersect(viewport);
                if (r.isEmpty()) continue;
                canvas.save();
                canvas.clipRect(r.x, r.y, r.w, r.h);
                canvas.clearRect(r.x, r.y, r.w, r.h);
                root_w.renderClipped(r);
                canvas.restore();
            }
            canvas.endOffscreen();
        }
        scr.damage_count = 0;
        scr.opaque_count = 0;
    }

    return surface;
}

fn evalTransitionPair(
    spec: TransitionSpec,
    t: f32,
    w: f32,
    h: f32,
    out_exit: *animation.TransformState,
    out_enter: *animation.TransformState,
) void {
    out_exit.* = .{};
    out_enter.* = .{};

    switch (spec.preset) {
        .none, .inherit => {},
        .fade => {
            out_exit.opacity = 1.0 - t;
            out_enter.opacity = t;
        },
        .slide_left => {
            out_exit.tx = -w * t;
            out_enter.tx = w * (1.0 - t);
        },
        .slide_right => {
            out_exit.tx = w * t;
            out_enter.tx = -w * (1.0 - t);
        },
        .slide_up => {
            out_exit.ty = -h * t;
            out_enter.ty = h * (1.0 - t);
        },
        .slide_down => {
            out_exit.ty = h * t;
            out_enter.ty = -h * (1.0 - t);
        },
        .zoom_in => {
            out_exit.sx = 1.0 + 0.06 * t;
            out_exit.sy = 1.0 + 0.06 * t;
            out_exit.opacity = 1.0 - t;

            out_enter.sx = 0.88 + 0.12 * t;
            out_enter.sy = 0.88 + 0.12 * t;
            out_enter.opacity = t;
        },
        .zoom_out => {
            out_exit.sx = 1.0 - 0.12 * t;
            out_exit.sy = 1.0 - 0.12 * t;
            out_exit.opacity = 1.0 - t;

            out_enter.sx = 1.06 - 0.06 * t;
            out_enter.sy = 1.06 - 0.06 * t;
            out_enter.opacity = t;
        },
        .custom => {
            out_exit.* = spec.exit.evaluate(t);
            out_enter.* = spec.enter.evaluate(t);
        },
    }
}

fn drawOffscreenTransformed(
    surface: canvas.OffscreenSurface,
    win_w: f32,
    win_h: f32,
    tx: animation.TransformState,
) void {
    if (tx.opacity <= 0.001) return;

    if (tx.isIdentity()) {
        canvas.drawOffscreen(surface, 0, 0);
        return;
    }

    // Canvas utama memakai pixel framebuffer; offscreen sudah physical-res.
    // Ubah nilai logis/CSS px ke pixel sebelum transformasi transisi.
    const s = canvas.getContentScale();
    const cx = win_w * 0.5 * s;
    const cy = win_h * 0.5 * s;

    if (tx.opacity < 0.999) {
        const alpha_u8: u8 = @intFromFloat(std.math.clamp(tx.opacity, 0.0, 1.0) * 255.0);
        canvas.saveLayerAlpha(0, 0, win_w * s, win_h * s, alpha_u8);
    } else {
        canvas.save();
    }

    canvas.translate(cx + tx.tx * s, cy + tx.ty * s);
    if (@abs(tx.sx - 1.0) > 0.001 or @abs(tx.sy - 1.0) > 0.001) {
        canvas.scale(tx.sx, tx.sy);
    }
    canvas.translate(-cx, -cy);

    canvas.drawOffscreen(surface, 0, 0);
    canvas.restore();
}

pub fn renderActiveScreen(win_w: i32, win_h: i32) void {
    // Popup digambar terakhir di canvas utama, di atas hasil compose offscreen.
    defer selection_popup.draw();

    if (force_present_frames > 0) {
        force_present_frames -= 1;
    }

    const idx = activeScreenIndex() orelse return;
    const to_surface = updateScreenOffscreen(idx, win_w, win_h) orelse return;

    if (active_transition.active and active_transition.to_idx == idx) {
        const wf: f32 = @floatFromInt(win_w);
        const hf: f32 = @floatFromInt(win_h);
        const dur = @max(1.0, active_transition.spec.duration_ms);
        const raw_t = std.math.clamp(active_transition.elapsed_ms / dur, 0.0, 1.0);
        const eased_t = active_transition.spec.easing.apply(raw_t);

        var exit_tx: animation.TransformState = .{};
        var enter_tx: animation.TransformState = .{};
        evalTransitionPair(active_transition.spec, eased_t, wf, hf, &exit_tx, &enter_tx);

        canvas.clear(style.Color.fromHex(0x000000));

        if (updateScreenOffscreen(active_transition.from_idx, win_w, win_h)) |from_surface| {
            drawOffscreenTransformed(from_surface, wf, hf, exit_tx);
        }
        drawOffscreenTransformed(to_surface, wf, hf, enter_tx);
        return;
    }

    canvas.drawOffscreen(to_surface, 0, 0);
}

pub fn invalidateAllScreens() void {
    for (&screens) |*scr| {
        if (scr.active) {
            scr.full_redraw = true;
            scr.layout_dirty = true;
            scr.damage_count = 0;
            scr.opaque_count = 0;
        }
    }
    requestRender();
}

/// Dipanggil saat content scale berubah: offscreen perlu dibuat ulang dengan
/// resolusi pixel baru meskipun ukuran logis window tidak berubah.
pub fn invalidateOffscreenSizes() void {
    for (&screens) |*scr| {
        if (scr.offscreen != null) {
            scr.offscreen_w = 0;
            scr.offscreen_h = 0;
            scr.full_redraw = true;
        }
    }
    requestRender();
}

pub fn deinitAll(cx: ?*qjs.JSContext) void {
    active_transition = .{};
    default_transition = .{ .preset = .none, .duration_ms = 280.0, .easing = .ease_out };

    if (has_pending_root) {
        if (pending_root) |h| widget_pool.destroyHandle(h, cx);
        pending_root = null;
        has_pending_root = false;
    }

    for (0..pending_nav_count) |i| {
        if (pending_navs[i].has_props) {
            if (cx) |c| qjs.JS_FreeValue(c, pending_navs[i].props);
        }
    }
    pending_nav_count = 0;

    for (&screens) |*scr| {
        if (!scr.active) continue;

        if (cx) |c| {
            fireLifecycle(c, scr, scr.on_destroyed, "<screen-onDestroyed>");
        }

        if (scr.offscreen) |off| {
            canvas.destroyOffscreen(off);
            scr.offscreen = null;
        }

        if (scr.control_root) |root_h| {
            widget_pool.destroyHandle(root_h, cx);
            scr.control_root = null;
        }

        if (cx) |c| {
            js_value.free(c, scr.control_builder);
            js_value.free(c, scr.on_ready);
            js_value.free(c, scr.on_resumed);
            js_value.free(c, scr.on_paused);
            js_value.free(c, scr.on_destroyed);
            js_value.free(c, scr.js_control_obj);
            js_value.free(c, scr.js_screen_obj);
        }

        scr.* = .{};
    }

    animation.destroyAll(cx);
    widget_pool.destroyAll(cx);
    stack_len = 0;
    force_present_frames = 3;
    is_bootstrapped = false;
    is_dispatching = false;
}
