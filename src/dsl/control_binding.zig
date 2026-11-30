const std = @import("std");
const qjs = @import("qjs");
const runtime = @import("runtime.zig");
const style = @import("../graphics/style.zig");
const screen_manager = @import("../ui/screen_manager.zig");
const widget_pool = @import("../ui/widget/widget_pool.zig");
const widget_mod = @import("../ui/widget/widget.zig");
const Widget = widget_mod.Widget;
const list_widget = @import("../ui/widget/list_widget.zig");
const TextWidget = @import("../ui/widget/text_widget.zig").TextWidget;
const input_widget = @import("../ui/widget/input_widget.zig");
const InputWidget = input_widget.InputWidget;
const anim_binding = @import("animation_binding.zig");
const Relative = @import("../ui/widget/relative_widget.zig").Relative;

const DimensionValue = struct {
    px: i32 = 0,
    percent: ?f32 = null,
    is_auto: bool = false,
};

const allocator = std.heap.page_allocator;

fn parseDimensionVal(cx: *qjs.JSContext, val: qjs.JSValue) ?DimensionValue {
    if (val.tag == qjs.JS_TAG_UNDEFINED or val.tag == qjs.JS_TAG_NULL) {
        return .{ .is_auto = true };
    }
    if (val.tag == qjs.JS_TAG_STRING) {
        const ptr = qjs.JS_ToCStringLen2(cx, null, val, false) orelse return null;
        defer qjs.JS_FreeCString(cx, ptr);
        const trimmed = std.mem.trim(u8, std.mem.span(ptr), " \t\r\n");
        if (trimmed.len == 0 or std.mem.eql(u8, trimmed, "auto")) {
            return .{ .is_auto = true };
        }
        if (std.mem.endsWith(u8, trimmed, "%")) {
            const num_str = std.mem.trim(u8, trimmed[0 .. trimmed.len - 1], " \t\r\n");
            const pct = std.fmt.parseFloat(f64, num_str) catch return null;
            if (!std.math.isFinite(pct)) return null;
            return .{ .percent = @floatCast(@max(0.0, pct / 100.0)) };
        }
        const px_str = if (std.mem.endsWith(u8, trimmed, "px"))
            std.mem.trim(u8, trimmed[0 .. trimmed.len - 2], " \t\r\n")
        else
            trimmed;
        const num = std.fmt.parseFloat(f64, px_str) catch return null;
        if (!std.math.isFinite(num)) return null;
        return .{ .px = @intFromFloat(@round(@max(0.0, num))) };
    }

    var num: f64 = 0;
    if (qjs.JS_ToFloat64(cx, &num, val) == 0 and std.math.isFinite(num)) {
        return .{ .px = @intFromFloat(@round(@max(0.0, num))) };
    }
    return null;
}

const OffsetValue = struct {
    value: f32 = 0.0,
    is_percent: bool = false,
    is_clear: bool = false,
};

fn parseOffsetVal(cx: *qjs.JSContext, val: qjs.JSValue) ?OffsetValue {
    if (val.tag == qjs.JS_TAG_UNDEFINED or val.tag == qjs.JS_TAG_NULL) {
        return .{ .is_clear = true };
    }
    if (val.tag == qjs.JS_TAG_STRING) {
        const ptr = qjs.JS_ToCStringLen2(cx, null, val, false) orelse return null;
        defer qjs.JS_FreeCString(cx, ptr);
        const trimmed = std.mem.trim(u8, std.mem.span(ptr), " \t\r\n");
        if (trimmed.len == 0 or std.mem.eql(u8, trimmed, "auto")) {
            return .{ .is_clear = true };
        }
        if (std.mem.endsWith(u8, trimmed, "%")) {
            const num_str = std.mem.trim(u8, trimmed[0 .. trimmed.len - 1], " \t\r\n");
            const pct = std.fmt.parseFloat(f64, num_str) catch return null;
            if (!std.math.isFinite(pct)) return null;
            return .{ .value = @floatCast(pct / 100.0), .is_percent = true };
        }
        const px_str = if (std.mem.endsWith(u8, trimmed, "px"))
            std.mem.trim(u8, trimmed[0 .. trimmed.len - 2], " \t\r\n")
        else
            trimmed;
        const num = std.fmt.parseFloat(f64, px_str) catch return null;
        if (!std.math.isFinite(num)) return null;
        return .{ .value = @floatCast(num), .is_percent = false };
    }

    var num: f64 = 0;
    if (qjs.JS_ToFloat64(cx, &num, val) == 0 and std.math.isFinite(num)) {
        return .{ .value = @floatCast(num), .is_percent = false };
    }
    return null;
}

fn applyWidgetWidth(w: *Widget, dim: DimensionValue) void {
    const is_explicit = !dim.is_auto;
    w.width_percent = if (dim.is_auto) null else dim.percent;
    if (!dim.is_auto and dim.percent == null) {
        w.width = dim.px;
    }
    w.explicit_width = is_explicit;
    switch (w.kind) {
        .list => |*l| l.explicit_width = is_explicit,
        .relative => |*r| r.explicit_width = is_explicit,
        .text => |*t| t.explicit_width = is_explicit,
        .input => |*i| i.explicit_width = is_explicit,
        else => {},
    }
    w.markLayoutDirty();
}

fn applyWidgetHeight(w: *Widget, dim: DimensionValue) void {
    const is_explicit = !dim.is_auto;
    w.height_percent = if (dim.is_auto) null else dim.percent;
    if (!dim.is_auto and dim.percent == null) {
        w.height = dim.px;
    }
    w.explicit_height = is_explicit;
    switch (w.kind) {
        .list => |*l| l.explicit_height = is_explicit,
        .relative => |*r| r.explicit_height = is_explicit,
        .text => |*t| t.explicit_height = is_explicit,
        .input => |*i| i.explicit_height = is_explicit,
        else => {},
    }
    w.markLayoutDirty();
}

fn parseHexColor(hex_str: []const u8) ?style.Color {
    if (hex_str.len == 7 and hex_str[0] == '#') {
        const val = std.fmt.parseInt(u32, hex_str[1..7], 16) catch return null;
        return style.Color.fromHex(val);
    }
    if (hex_str.len == 9 and hex_str[0] == '#') {
        const rgb = std.fmt.parseInt(u32, hex_str[1..7], 16) catch return null;
        const alpha = std.fmt.parseInt(u8, hex_str[7..9], 16) catch return null;
        var col = style.Color.fromHex(rgb);
        col.a = alpha;
        return col;
    }
    return null;
}

fn parseColorVal(cx: *qjs.JSContext, val: qjs.JSValue) ?style.Color {
    if (val.tag == qjs.JS_TAG_STRING) {
        if (qjs.JS_ToCStringLen2(cx, null, val, false)) |ptr| {
            defer qjs.JS_FreeCString(cx, ptr);
            return parseHexColor(std.mem.span(ptr));
        }
    } else if (val.tag == qjs.JS_TAG_INT or val.tag == qjs.JS_TAG_FLOAT64) {
        var num: i64 = 0;
        if (qjs.JS_ToInt64(cx, &num, val) == 0 and num >= 0) {
            return style.Color.fromHex(@intCast(num));
        }
    }
    return null;
}

fn getWidgetFromJs(cx: *qjs.JSContext, obj: qjs.JSValue) ?*Widget {
    if (obj.tag != qjs.JS_TAG_OBJECT) return null;

    const idx_val = qjs.JS_GetPropertyStr(cx, obj, "__wid");
    defer qjs.JS_FreeValue(cx, idx_val);
    const gen_val = qjs.JS_GetPropertyStr(cx, obj, "__wgen");
    defer qjs.JS_FreeValue(cx, gen_val);

    var idx: u32 = 0;
    var gen: u32 = 0;
    if (qjs.JS_ToUint32(cx, &idx, idx_val) < 0) return null;
    if (qjs.JS_ToUint32(cx, &gen, gen_val) < 0) return null;

    return widget_pool.get(.{ .index = idx, .generation = gen });
}

fn jsWidgetWidth(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (argc >= 1) {
        if (parseDimensionVal(cx, argv[0])) |dim| {
            applyWidgetWidth(w, dim);
            // Mendukung urutan .wrap(true).width(300) maupun .width(300).wrap(true)
            if (w.kind == .text and w.kind.text.wrap and !dim.is_auto and dim.percent == null) {
                const inner_w = @max(1.0, @as(f32, @floatFromInt(w.width)) - w.padding.horizontalTotal());
                w.kind.text.syncLinesForWidth(inner_w);
                syncTextAutoBounds(w, &w.kind.text);
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsWidgetHeight(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (argc >= 1) {
        if (parseDimensionVal(cx, argv[0])) |dim| {
            applyWidgetHeight(w, dim);
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsWidgetSize(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (argc >= 1) {
        if (parseDimensionVal(cx, argv[0])) |dim_w| {
            applyWidgetWidth(w, dim_w);
            if (argc >= 2) {
                if (parseDimensionVal(cx, argv[1])) |dim_h| {
                    applyWidgetHeight(w, dim_h);
                }
            } else {
                applyWidgetHeight(w, dim_w);
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn bindRelativeEdge(comptime edge: enum { left, top, right, bottom }) qjs.JSCFunction {
    return struct {
        fn call(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
            const cx = c orelse return runtime.JS_UNDEFINED;
            const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
            if (argc >= 1) {
                if (parseOffsetVal(cx, argv[0])) |off| {
                    switch (edge) {
                        .left => {
                            w.placement.left = if (off.is_clear) null else off.value;
                            w.placement.left_is_percent = off.is_percent;
                        },
                        .top => {
                            w.placement.top = if (off.is_clear) null else off.value;
                            w.placement.top_is_percent = off.is_percent;
                        },
                        .right => {
                            w.placement.right = if (off.is_clear) null else off.value;
                            w.placement.right_is_percent = off.is_percent;
                        },
                        .bottom => {
                            w.placement.bottom = if (off.is_clear) null else off.value;
                            w.placement.bottom_is_percent = off.is_percent;
                        },
                    }
                    w.markLayoutDirty();
                }
            }
            return qjs.JS_DupValue(cx, this_val);
        }
    }.call;
}

fn parseRelativeAlignName(s: []const u8) widget_mod.RelativeAlign {
    if (std.mem.eql(u8, s, "topLeft") or std.mem.eql(u8, s, "top-left")) return .top_left;
    if (std.mem.eql(u8, s, "topCenter") or std.mem.eql(u8, s, "top-center")) return .top_center;
    if (std.mem.eql(u8, s, "topRight") or std.mem.eql(u8, s, "top-right")) return .top_right;
    if (std.mem.eql(u8, s, "centerLeft") or std.mem.eql(u8, s, "center-left")) return .center_left;
    if (std.mem.eql(u8, s, "center")) return .center;
    if (std.mem.eql(u8, s, "centerRight") or std.mem.eql(u8, s, "center-right")) return .center_right;
    if (std.mem.eql(u8, s, "bottomLeft") or std.mem.eql(u8, s, "bottom-left")) return .bottom_left;
    if (std.mem.eql(u8, s, "bottomCenter") or std.mem.eql(u8, s, "bottom-center")) return .bottom_center;
    if (std.mem.eql(u8, s, "bottomRight") or std.mem.eql(u8, s, "bottom-right")) return .bottom_right;
    return .none;
}

fn jsWidgetAlign(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
            defer qjs.JS_FreeCString(cx, ptr);
            w.placement.alignment = parseRelativeAlignName(std.mem.span(ptr));
            w.markLayoutDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsWidgetCenter(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    const enabled = if (argc >= 1 and argv[0].tag == qjs.JS_TAG_BOOL) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
    w.placement.center_x = enabled;
    w.placement.center_y = enabled;
    w.markLayoutDirty();
    return qjs.JS_DupValue(cx, this_val);
}

fn jsWidgetCenterX(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    w.placement.center_x = if (argc >= 1 and argv[0].tag == qjs.JS_TAG_BOOL) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
    w.markLayoutDirty();
    return qjs.JS_DupValue(cx, this_val);
}

fn jsWidgetCenterY(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    w.placement.center_y = if (argc >= 1 and argv[0].tag == qjs.JS_TAG_BOOL) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
    w.markLayoutDirty();
    return qjs.JS_DupValue(cx, this_val);
}

fn jsWidgetZIndex(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (argc >= 1) {
        var z: i32 = 0;
        if (qjs.JS_ToInt32(cx, &z, argv[0]) == 0) {
            w.placement.z_index = z;
            w.markLayoutDirty();
            w.markPaintDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsSetBackground(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (parseColorVal(cx, argv[0])) |col| {
                var st = w.style orelse style.Style{};
                st.fill_color = col;
                w.style = st;
                w.markPaintDirty();
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsSetVisible(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            const next_vis = qjs.JS_ToBool(cx, argv[0]) > 0;
            if (w.visible != next_vis) {
                if (!next_vis) {
                    if (w.owner_screen_idx) |scr_idx| {
                        const dmg = w.damageBounds();
                        if (!dmg.isEmpty()) {
                            screen_manager.addDamageRect(scr_idx, dmg);
                        }
                    }
                    w.visible = false;
                    w.paint_dirty = false;
                } else {
                    w.visible = true;
                    w.markPaintDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsLoadFont(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const canvas_mod = @import("../graphics/canvas.zig");

    if (argc >= 2 and argv[0].tag == qjs.JS_TAG_STRING and argv[1].tag == qjs.JS_TAG_STRING) {
        const name_ptr = qjs.JS_ToCStringLen2(cx, null, argv[0], false) orelse return runtime.JS_UNDEFINED;
        defer qjs.JS_FreeCString(cx, name_ptr);
        const path_ptr = qjs.JS_ToCStringLen2(cx, null, argv[1], false) orelse return runtime.JS_UNDEFINED;
        defer qjs.JS_FreeCString(cx, path_ptr);

        const loaded = canvas_mod.loadFont(std.mem.span(name_ptr), std.mem.span(path_ptr));
        if (loaded) screen_manager.invalidateAllScreens();
        return qjs.JS_NewBool(cx, loaded);
    }

    if (argc == 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        const path_ptr = qjs.JS_ToCStringLen2(cx, null, argv[0], false) orelse return runtime.JS_UNDEFINED;
        defer qjs.JS_FreeCString(cx, path_ptr);

        const loaded = canvas_mod.loadDefaultFont(std.mem.span(path_ptr));
        if (loaded) screen_manager.invalidateAllScreens();
        return qjs.JS_NewBool(cx, loaded);
    }

    return qjs.JS_ThrowTypeError(cx, "loadFont() membutuhkan (name, path) atau (path)");
}

fn parseEdgeInsets(cx: *qjs.JSContext, argc: c_int, argv: [*c]qjs.JSValue) ?style.EdgeInsets {
    if (argc < 1) return null;

    if (argc >= 4) {
        var top: f64 = 0;
        var right: f64 = 0;
        var bottom: f64 = 0;
        var left: f64 = 0;
        if (qjs.JS_ToFloat64(cx, &top, argv[0]) == 0 and
            qjs.JS_ToFloat64(cx, &right, argv[1]) == 0 and
            qjs.JS_ToFloat64(cx, &bottom, argv[2]) == 0 and
            qjs.JS_ToFloat64(cx, &left, argv[3]) == 0)
        {
            return .{
                .top = @floatCast(@max(0.0, top)),
                .right = @floatCast(@max(0.0, right)),
                .bottom = @floatCast(@max(0.0, bottom)),
                .left = @floatCast(@max(0.0, left)),
            };
        }
    }

    if (argc == 2) {
        var v: f64 = 0;
        var h: f64 = 0;
        if (qjs.JS_ToFloat64(cx, &v, argv[0]) == 0 and qjs.JS_ToFloat64(cx, &h, argv[1]) == 0) {
            return style.EdgeInsets.symmetric(@floatCast(@max(0.0, v)), @floatCast(@max(0.0, h)));
        }
    }

    if (argv[0].tag == qjs.JS_TAG_OBJECT) {
        var res = style.EdgeInsets{};
        const keys = [_][]const u8{ "top", "right", "bottom", "left", "vertical", "horizontal", "all" };
        for (keys) |k| {
            const prop = qjs.JS_GetPropertyStr(cx, argv[0], k.ptr);
            defer qjs.JS_FreeValue(cx, prop);
            if (prop.tag != qjs.JS_TAG_UNDEFINED and prop.tag != qjs.JS_TAG_NULL) {
                var num: f64 = 0;
                if (qjs.JS_ToFloat64(cx, &num, prop) == 0) {
                    const f: f32 = @floatCast(@max(0.0, num));
                    if (std.mem.eql(u8, k, "all")) {
                        res = style.EdgeInsets.all(f);
                    } else if (std.mem.eql(u8, k, "vertical")) {
                        res.top = f;
                        res.bottom = f;
                    } else if (std.mem.eql(u8, k, "horizontal")) {
                        res.left = f;
                        res.right = f;
                    } else if (std.mem.eql(u8, k, "top")) {
                        res.top = f;
                    } else if (std.mem.eql(u8, k, "right")) {
                        res.right = f;
                    } else if (std.mem.eql(u8, k, "bottom")) {
                        res.bottom = f;
                    } else if (std.mem.eql(u8, k, "left")) {
                        res.left = f;
                    }
                }
            }
        }
        return res;
    }

    var all_v: f64 = 0;
    if (qjs.JS_ToFloat64(cx, &all_v, argv[0]) == 0) {
        return style.EdgeInsets.all(@floatCast(@max(0.0, all_v)));
    }
    return null;
}

fn jsSetPadding(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (parseEdgeInsets(cx, argc, argv)) |insets| {
            w.padding = insets;
            if (w.kind == .input and !w.kind.input.explicit_height) {
                w.height = w.kind.input.measureDefaultHeight(w);
            }
            w.markLayoutDirty();
            w.markPaintDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsSetMargin(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (parseEdgeInsets(cx, argc, argv)) |insets| {
            w.margin = insets;
            w.markLayoutDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsSetBorderRadius(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            var st = w.style orelse style.Style{};
            if (argc >= 4) {
                var tl: f64 = 0;
                var tr: f64 = 0;
                var br: f64 = 0;
                var bl: f64 = 0;
                if (qjs.JS_ToFloat64(cx, &tl, argv[0]) == 0 and
                    qjs.JS_ToFloat64(cx, &tr, argv[1]) == 0 and
                    qjs.JS_ToFloat64(cx, &br, argv[2]) == 0 and
                    qjs.JS_ToFloat64(cx, &bl, argv[3]) == 0)
                {
                    st.border_radius = .{
                        .top_left = @floatCast(@max(0.0, tl)),
                        .top_right = @floatCast(@max(0.0, tr)),
                        .bottom_right = @floatCast(@max(0.0, br)),
                        .bottom_left = @floatCast(@max(0.0, bl)),
                    };
                    w.style = st;
                    w.markPaintDirty();
                }
            } else {
                var r: f64 = 0;
                if (qjs.JS_ToFloat64(cx, &r, argv[0]) == 0) {
                    st.border_radius = style.BorderRadius.all(@floatCast(@max(0.0, r)));
                    w.style = st;
                    w.markPaintDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsSetBorder(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            var bw: f64 = 0;
            if (qjs.JS_ToFloat64(cx, &bw, argv[0]) == 0) {
                var st = w.style orelse style.Style{};
                st.border_width = @floatCast(@max(0.0, bw));
                if (argc >= 2) {
                    if (parseColorVal(cx, argv[1])) |col| {
                        st.border_color = col;
                    }
                } else if (st.border_width > 0.0 and st.border_color.a == 0) {
                    st.border_color = style.Color.fromHex(0xFFFFFF);
                }
                w.style = st;
                w.markPaintDirty();
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListAlignItems(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .list => |*list| {
                    if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
                        defer qjs.JS_FreeCString(cx, ptr);
                        const s = std.mem.span(ptr);
                        const next: list_widget.AlignItems = if (std.mem.eql(u8, s, "center"))
                            .center
                        else if (std.mem.eql(u8, s, "end") or std.mem.eql(u8, s, "flex-end"))
                            .end
                        else if (std.mem.eql(u8, s, "stretch"))
                            .stretch
                        else
                            .start;
                        if (list.align_items != next) {
                            list.align_items = next;
                            w.markLayoutDirty();
                        }
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListJustifyContent(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .list => |*list| {
                    if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
                        defer qjs.JS_FreeCString(cx, ptr);
                        const s = std.mem.span(ptr);
                        const next: list_widget.JustifyContent = if (std.mem.eql(u8, s, "center"))
                            .center
                        else if (std.mem.eql(u8, s, "end") or std.mem.eql(u8, s, "flex-end"))
                            .end
                        else if (std.mem.eql(u8, s, "space-between"))
                            .space_between
                        else if (std.mem.eql(u8, s, "space-around"))
                            .space_around
                        else if (std.mem.eql(u8, s, "space-evenly"))
                            .space_evenly
                        else
                            .start;
                        if (list.justify_content != next) {
                            list.justify_content = next;
                            w.markLayoutDirty();
                        }
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn bindEventField(comptime field_name: []const u8) qjs.JSCFunction {
    return struct {
        fn call(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
            const cx = c orelse return runtime.JS_UNDEFINED;
            if (argc >= 1 and qjs.JS_IsFunction(cx, argv[0])) {
                if (getWidgetFromJs(cx, this_val)) |w| {
                    const slot = &@field(w, field_name);
                    if (slot.*) |old_fn| qjs.JS_FreeValue(cx, old_fn);
                    slot.* = qjs.JS_DupValue(cx, argv[0]);
                }
            }
            return qjs.JS_DupValue(cx, this_val);
        }
    }.call;
}

fn sameHandle(a: widget_pool.WidgetHandle, b: widget_pool.WidgetHandle) bool {
    return a.index == b.index and a.generation == b.generation;
}

/// Lepaskan child dari induk lama supaya satu widget hanya memiliki satu induk.
fn detachChildFromParent(child: *Widget) void {
    const old_handle = child.parent_handle orelse return;
    child.parent_handle = null;

    if (widget_pool.get(old_handle)) |old| {
        const removed = switch (old.kind) {
            .list => |*list| list.removeChild(child.handle),
            .relative => |*rel| rel.removeChild(child.handle),
            else => false,
        };
        if (removed) old.markLayoutDirty();
    }
}

/// Satu child hanya boleh masuk satu parent. Kalau sudah terpasang di parent
/// yang sama, operasi diabaikan (mencegah handle ganda saat cleanup).
fn attachChildToParent(parent: *Widget, child: *Widget) bool {
    if (sameHandle(parent.handle, child.handle)) return false;
    if (child.parent_handle) |ph| {
        if (sameHandle(ph, parent.handle)) return false;
        detachChildFromParent(child);
    }

    const added = switch (parent.kind) {
        .list => |*list| list.addChild(allocator, child.handle) catch return false,
        .relative => |*rel| rel.addChild(allocator, child.handle) catch return false,
        else => return false,
    };
    _ = added;
    child.parent_handle = parent.handle;

    if (parent.owner_screen_idx) |scr_idx| {
        child.attachToScreen(scr_idx);
    }
    parent.markLayoutDirty();
    return true;
}

fn jsContainerAddChild(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        const parent = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
        const child = getWidgetFromJs(cx, argv[0]) orelse return qjs.JS_DupValue(cx, this_val);
        _ = attachChildToParent(parent, child);
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsContainerRemoveChild(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        const parent = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
        const child = getWidgetFromJs(cx, argv[0]) orelse return qjs.JS_DupValue(cx, this_val);

        const removed = switch (parent.kind) {
            .list => |*list| list.removeChild(child.handle),
            .relative => |*rel| rel.removeChild(child.handle),
            else => false,
        };

        if (removed) {
            child.parent_handle = null;
            if (child.visible) {
                if (parent.owner_screen_idx) |scr_idx| {
                    const dmg = child.damageBounds();
                    if (!dmg.isEmpty()) {
                        screen_manager.addDamageRect(scr_idx, dmg);
                    }
                }
            }
            child.attachToScreen(null);
            parent.markLayoutDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsContainerClearChildren(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const parent = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);

    switch (parent.kind) {
        .list => |*list| {
            for (list.children.items) |h| {
                if (widget_pool.get(h)) |child| child.parent_handle = null;
                widget_pool.destroyHandle(h, cx);
            }
            list.children.clearRetainingCapacity();
        },
        .relative => |*rel| {
            rel.clearChildren(cx);
        },
        else => return qjs.JS_DupValue(cx, this_val),
    }

    if (parent.visible) {
        if (parent.owner_screen_idx) |scr_idx| {
            const dmg = parent.damageBounds();
            if (!dmg.isEmpty()) {
                screen_manager.addDamageRect(scr_idx, dmg);
            }
        }
    }
    parent.markLayoutDirty();
    return qjs.JS_DupValue(cx, this_val);
}

fn jsContainerChildren(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc < 1 or argv[0].tag != qjs.JS_TAG_OBJECT) return qjs.JS_DupValue(cx, this_val);

    const parent = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (parent.kind != .list and parent.kind != .relative) return qjs.JS_DupValue(cx, this_val);

    const len_val = qjs.JS_GetPropertyStr(cx, argv[0], "length");
    defer qjs.JS_FreeValue(cx, len_val);

    var len: i32 = 0;
    if (qjs.JS_ToInt32(cx, &len, len_val) == 0 and len > 0) {
        const count: usize = @intCast(len);
        for (0..count) |i| {
            const item_val = qjs.JS_GetPropertyUint32(cx, argv[0], @intCast(i));
            defer qjs.JS_FreeValue(cx, item_val);
            if (getWidgetFromJs(cx, item_val)) |child| {
                _ = attachChildToParent(parent, child);
            }
        }
        parent.markLayoutDirty();
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListGap(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .list => |*list| {
                    var gap_val: i32 = 0;
                    if (qjs.JS_ToInt32(cx, &gap_val, argv[0]) == 0 and list.gap != gap_val) {
                        list.gap = gap_val;
                        w.markLayoutDirty();
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListDirection(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .list => |*list| {
                    if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
                        defer qjs.JS_FreeCString(cx, ptr);
                        const slice = std.mem.span(ptr);
                        const new_dir: list_widget.Direction = if (std.mem.eql(u8, slice, "horizontal") or std.mem.eql(u8, slice, "row"))
                            .horizontal
                        else
                            .vertical;
                        if (list.direction != new_dir) {
                            list.direction = new_dir;
                            w.markLayoutDirty();
                        }
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListScrollable(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .list => |*list| {
                    const next = qjs.JS_ToBool(cx, argv[0]) > 0;
                    if (list.scrollable != next) {
                        list.scrollable = next;
                        if (!next) {
                            list.scroll_offset = 0.0;
                            list.scroll_dirty = true;
                        }
                        w.markLayoutDirty();
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn parseScrollbarVisibility(s: []const u8) list_widget.ScrollbarVisibility {
    if (std.mem.eql(u8, s, "always") or std.mem.eql(u8, s, "true")) return .always;
    if (std.mem.eql(u8, s, "never") or std.mem.eql(u8, s, "false") or std.mem.eql(u8, s, "none")) return .never;
    return .auto;
}

fn readPropFloat(cx: *qjs.JSContext, obj: qjs.JSValue, key: [*:0]const u8, out: *f32) bool {
    const val = qjs.JS_GetPropertyStr(cx, obj, key);
    defer qjs.JS_FreeValue(cx, val);
    if (val.tag == qjs.JS_TAG_UNDEFINED or val.tag == qjs.JS_TAG_NULL) return false;
    var num: f64 = 0;
    if (qjs.JS_ToFloat64(cx, &num, val) == 0 and std.math.isFinite(num)) {
        out.* = @floatCast(num);
        return true;
    }
    return false;
}

fn readPropColor(cx: *qjs.JSContext, obj: qjs.JSValue, key: [*:0]const u8, out: *style.Color) bool {
    const val = qjs.JS_GetPropertyStr(cx, obj, key);
    defer qjs.JS_FreeValue(cx, val);
    if (parseColorVal(cx, val)) |col| {
        out.* = col;
        return true;
    }
    return false;
}

fn jsListScrollbar(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (w.kind != .list or argc < 1) return qjs.JS_DupValue(cx, this_val);

    const list = &w.kind.list;
    const arg = argv[0];

    if (arg.tag == qjs.JS_TAG_BOOL) {
        list.scrollbar.mode = if (qjs.JS_ToBool(cx, arg) > 0) .auto else .never;
    } else if (arg.tag == qjs.JS_TAG_STRING) {
        if (qjs.JS_ToCStringLen2(cx, null, arg, false)) |ptr| {
            defer qjs.JS_FreeCString(cx, ptr);
            list.scrollbar.mode = parseScrollbarVisibility(std.mem.span(ptr));
        }
    } else if (arg.tag == qjs.JS_TAG_OBJECT) {
        const show_val = qjs.JS_GetPropertyStr(cx, arg, "show");
        defer qjs.JS_FreeValue(cx, show_val);
        if (show_val.tag == qjs.JS_TAG_BOOL) {
            list.scrollbar.mode = if (qjs.JS_ToBool(cx, show_val) > 0) .auto else .never;
        } else if (show_val.tag == qjs.JS_TAG_STRING) {
            if (qjs.JS_ToCStringLen2(cx, null, show_val, false)) |ptr| {
                defer qjs.JS_FreeCString(cx, ptr);
                list.scrollbar.mode = parseScrollbarVisibility(std.mem.span(ptr));
            }
        }

        const vis_val = qjs.JS_GetPropertyStr(cx, arg, "visibility");
        defer qjs.JS_FreeValue(cx, vis_val);
        if (vis_val.tag == qjs.JS_TAG_STRING) {
            if (qjs.JS_ToCStringLen2(cx, null, vis_val, false)) |ptr| {
                defer qjs.JS_FreeCString(cx, ptr);
                list.scrollbar.mode = parseScrollbarVisibility(std.mem.span(ptr));
            }
        }

        var thick: f32 = list.scrollbar.thickness;
        if (readPropFloat(cx, arg, "thickness", &thick) or
            readPropFloat(cx, arg, "width", &thick) or
            readPropFloat(cx, arg, "size", &thick))
        {
            list.scrollbar.thickness = @max(2.0, thick);
            list.scrollbar.radius = list.scrollbar.thickness * 0.5;
        }

        var min_len: f32 = list.scrollbar.min_length;
        if (readPropFloat(cx, arg, "minLength", &min_len)) {
            list.scrollbar.min_length = @max(8.0, min_len);
        }

        var margin: f32 = list.scrollbar.margin;
        if (readPropFloat(cx, arg, "margin", &margin)) {
            list.scrollbar.margin = @max(0.0, margin);
        }

        var radius: f32 = list.scrollbar.radius;
        if (readPropFloat(cx, arg, "radius", &radius) or readPropFloat(cx, arg, "borderRadius", &radius)) {
            list.scrollbar.radius = @max(0.0, radius);
        }

        var hide_delay: f32 = list.scrollbar.hide_delay_ms;
        if (readPropFloat(cx, arg, "hideDelay", &hide_delay)) {
            list.scrollbar.hide_delay_ms = @max(0.0, hide_delay);
        }

        _ = readPropColor(cx, arg, "color", &list.scrollbar.color);
        _ = readPropColor(cx, arg, "thumbColor", &list.scrollbar.color);
        _ = readPropColor(cx, arg, "activeColor", &list.scrollbar.active_color);
        _ = readPropColor(cx, arg, "trackColor", &list.scrollbar.track_color);

        const inter_val = qjs.JS_GetPropertyStr(cx, arg, "interactive");
        defer qjs.JS_FreeValue(cx, inter_val);
        if (inter_val.tag == qjs.JS_TAG_BOOL) {
            list.scrollbar.interactive = qjs.JS_ToBool(cx, inter_val) > 0;
        }
    }

    if (list.scrollbar.mode == .always) {
        list.scrollbar_alpha = 1.0;
    } else if (list.scrollbar.mode == .never) {
        list.scrollbar_alpha = 0.0;
    } else {
        list.wakeScrollbar();
    }
    w.markPaintDirty();
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListInertia(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (w.kind != .list or argc < 1) return qjs.JS_DupValue(cx, this_val);

    const list = &w.kind.list;
    const arg = argv[0];

    if (arg.tag == qjs.JS_TAG_BOOL) {
        list.inertia_enabled = qjs.JS_ToBool(cx, arg) > 0;
    } else if (arg.tag == qjs.JS_TAG_OBJECT) {
        const en_val = qjs.JS_GetPropertyStr(cx, arg, "enabled");
        defer qjs.JS_FreeValue(cx, en_val);
        if (en_val.tag == qjs.JS_TAG_BOOL) {
            list.inertia_enabled = qjs.JS_ToBool(cx, en_val) > 0;
        }

        var friction: f32 = list.inertia_friction;
        if (readPropFloat(cx, arg, "friction", &friction)) {
            list.inertia_friction = std.math.clamp(friction, 0.5, 30.0);
        }
    }

    if (!list.inertia_enabled) {
        list.velocity = 0.0;
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListScrollTo(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (w.kind == .list and argc >= 1) {
        var offset: f64 = 0;
        if (qjs.JS_ToFloat64(cx, &offset, argv[0]) == 0 and std.math.isFinite(offset)) {
            w.kind.list.velocity = 0.0;
            _ = w.kind.list.scrollTo(w, @floatCast(offset));
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListScrollBy(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
    if (w.kind == .list and argc >= 1) {
        var delta: f64 = 0;
        if (qjs.JS_ToFloat64(cx, &delta, argv[0]) == 0 and std.math.isFinite(delta)) {
            _ = w.kind.list.scrollBy(w, @floatCast(delta));
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsListGetScrollOffset(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        switch (w.kind) {
            .list => |*list| return qjs.JS_NewFloat64(cx, list.scroll_offset),
            else => {},
        }
    }
    return qjs.JS_NewFloat64(cx, 0.0);
}

fn jsListWheelSpeed(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .list => |*list| {
                    var speed: f64 = 40.0;
                    if (qjs.JS_ToFloat64(cx, &speed, argv[0]) == 0 and speed > 0) {
                        list.wheel_speed = @floatCast(speed);
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

// --- TextWidget Methods ---

fn syncTextAutoBounds(w: *Widget, txt: *TextWidget) void {
    var size_changed = false;
    if (!txt.explicit_width) {
        const mw = txt.measureWidth() + @as(i32, @intFromFloat(@ceil(w.padding.horizontalTotal())));
        if (w.width != mw) {
            w.width = mw;
            size_changed = true;
        }
    }
    if (!txt.explicit_height) {
        const mh = txt.measureHeight() + @as(i32, @intFromFloat(@ceil(w.padding.verticalTotal())));
        if (w.height != mh) {
            w.height = mh;
            size_changed = true;
        }
    }

    if (size_changed) {
        w.markLayoutDirty();
    } else {
        w.markPaintDirty();
    }
}

fn jsTextSetText(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .text => |*txt| {
                    if (runtime.jsToCString(cx, argv[0])) |ptr| {
                        defer qjs.JS_FreeCString(cx, ptr);
                        const before = txt.selectionKey();
                        txt.setText(std.mem.span(ptr));
                        txt.emitSelectionIfChanged(cx, before);
                        if (txt.wrap and w.width > 0) {
                            const inner_w = @max(1.0, @as(f32, @floatFromInt(w.width)) - w.padding.horizontalTotal());
                            txt.syncLinesForWidth(inner_w);
                        }
                        syncTextAutoBounds(w, txt);
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsTextSetFontSize(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .text => |*txt| {
                    var sz: f64 = 16.0;
                    if (qjs.JS_ToFloat64(cx, &sz, argv[0]) == 0 and sz > 0) {
                        txt.setFontSize(@floatCast(sz));
                        if (txt.wrap and w.width > 0) {
                            const inner_w = @max(1.0, @as(f32, @floatFromInt(w.width)) - w.padding.horizontalTotal());
                            txt.syncLinesForWidth(inner_w);
                        }
                        syncTextAutoBounds(w, txt);
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsTextSetTypeface(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .text => |*txt| {
                    if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
                        defer qjs.JS_FreeCString(cx, ptr);
                        txt.setTypeface(std.mem.span(ptr));
                        if (txt.wrap and w.width > 0) {
                            const inner_w = @max(1.0, @as(f32, @floatFromInt(w.width)) - w.padding.horizontalTotal());
                            txt.syncLinesForWidth(inner_w);
                        }
                        syncTextAutoBounds(w, txt);
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsTextSetColor(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            switch (w.kind) {
                .text => |*txt| {
                    if (parseColorVal(cx, argv[0])) |col| {
                        txt.color = col;
                        w.markPaintDirty();
                    }
                },
                else => {},
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsTextSetSelectionColor(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .text) {
                if (parseColorVal(cx, argv[0])) |col| {
                    w.kind.text.selection_color = col;
                    w.markPaintDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsTextSetWrap(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .text) {
            const enabled = if (argc >= 1) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
            w.kind.text.setWrap(enabled);
            if (enabled and w.width > 0) {
                const inner_w = @max(1.0, @as(f32, @floatFromInt(w.width)) - w.padding.horizontalTotal());
                w.kind.text.syncLinesForWidth(inner_w);
            }
            syncTextAutoBounds(w, &w.kind.text);
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsTextSetSelectable(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .text) {
            const enabled = if (argc >= 1) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
            const before = w.kind.text.selectionKey();
            w.kind.text.setSelectable(enabled);
            w.kind.text.emitSelectionIfChanged(cx, before);
            w.markPaintDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn bindTextEvent(comptime field_name: []const u8) qjs.JSCFunction {
    return struct {
        fn call(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
            const cx = c orelse return runtime.JS_UNDEFINED;
            if (argc >= 1 and qjs.JS_IsFunction(cx, argv[0])) {
                if (getWidgetFromJs(cx, this_val)) |w| {
                    if (w.kind == .text) {
                        const slot = &@field(w.kind.text, field_name);
                        if (slot.*) |old_fn| qjs.JS_FreeValue(cx, old_fn);
                        slot.* = qjs.JS_DupValue(cx, argv[0]);
                    }
                }
            }
            return qjs.JS_DupValue(cx, this_val);
        }
    }.call;
}

// --- InputWidget Methods ---

fn jsInputValue(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const w = getWidgetFromJs(cx, this_val) orelse return runtime.JS_UNDEFINED;
    if (w.kind != .input) return runtime.JS_UNDEFINED;

    // Jika dipanggil tanpa argumen: input.value() -> kembalikan string saat ini
    if (argc == 0 or argv[0].tag == qjs.JS_TAG_UNDEFINED) {
        const val = w.kind.input.valueSlice();
        return qjs.JS_NewStringLen(cx, val.ptr, val.len);
    }

    // Jika dipanggil dengan argumen: input.value("...") -> update & chainable
    if (runtime.jsToCString(cx, argv[0])) |ptr| {
        defer qjs.JS_FreeCString(cx, ptr);
        const before = w.kind.input.selectionKey();
        w.kind.input.setValue(allocator, std.mem.span(ptr));
        w.kind.input.measureAndSyncOwner(w);
        w.kind.input.emitSelectionIfChanged(cx, before);
        w.markPaintDirty();
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputPlaceholder(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (runtime.jsToCString(cx, argv[0])) |ptr| {
                    defer qjs.JS_FreeCString(cx, ptr);
                    w.kind.input.setPlaceholder(allocator, std.mem.span(ptr));
                    w.markPaintDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputFontSize(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                var sz: f64 = 15.0;
                if (qjs.JS_ToFloat64(cx, &sz, argv[0]) == 0 and sz > 0) {
                    w.kind.input.setFontSize(@floatCast(sz));
                    if (!w.kind.input.explicit_height) {
                        w.height = w.kind.input.measureDefaultHeight(w);
                        w.markLayoutDirty();
                    } else {
                        w.markPaintDirty();
                    }
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputColor(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (parseColorVal(cx, argv[0])) |col| {
                    w.kind.input.color = col;
                    w.markPaintDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputPlaceholderColor(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (parseColorVal(cx, argv[0])) |col| {
                    w.kind.input.placeholder_color = col;
                    w.markPaintDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputCaretColor(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (parseColorVal(cx, argv[0])) |col| {
                    w.kind.input.caret_color = col;
                    w.markPaintDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputSelectionColor(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (parseColorVal(cx, argv[0])) |col| {
                    w.kind.input.selection_color = col;
                    w.markPaintDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputFocusBorderColor(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (argv[0].tag == qjs.JS_TAG_NULL or argv[0].tag == qjs.JS_TAG_UNDEFINED) {
                    w.kind.input.focus_border_color = null;
                } else if (parseColorVal(cx, argv[0])) |col| {
                    w.kind.input.focus_border_color = col;
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputTypeface(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
                    defer qjs.JS_FreeCString(cx, ptr);
                    w.kind.input.setTypeface(std.mem.span(ptr));
                    w.markLayoutDirty();
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputPassword(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .input) {
            const enabled = if (argc >= 1) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
            w.kind.input.setPassword(enabled);
            if (!w.kind.input.explicit_height) {
                w.height = w.kind.input.measureDefaultHeight(w);
                w.markLayoutDirty();
            }
            w.markPaintDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputImeType(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
                    defer qjs.JS_FreeCString(cx, ptr);
                    const name = std.mem.span(ptr);
                    const kind: input_widget.ImeType = if (std.mem.eql(u8, name, "name"))
                        .name
                    else if (std.mem.eql(u8, name, "email"))
                        .email
                    else if (std.mem.eql(u8, name, "username"))
                        .username
                    else if (std.mem.eql(u8, name, "password"))
                        .password
                    else if (std.mem.eql(u8, name, "number") or std.mem.eql(u8, name, "numeric"))
                        .number
                    else
                        .text;
                    w.kind.input.setImeType(kind);
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputImeCapitalize(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
                    defer qjs.JS_FreeCString(cx, ptr);
                    const name = std.mem.span(ptr);
                    const value: input_widget.ImeCapitalization = if (std.mem.eql(u8, name, "sentences"))
                        .sentences
                    else if (std.mem.eql(u8, name, "words"))
                        .words
                    else if (std.mem.eql(u8, name, "letters") or std.mem.eql(u8, name, "characters"))
                        .letters
                    else
                        .none;
                    w.kind.input.setImeCapitalization(value);
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputAutocorrect(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .input) {
            const enabled = if (argc >= 1) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
            w.kind.input.setImeAutocorrect(enabled);
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputSetMultiline(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .input) {
            const enabled = if (argc >= 1) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
            w.kind.input.setMultiline(enabled);
            if (!w.kind.input.explicit_height) {
                w.height = w.kind.input.measureDefaultHeight(w);
            }
            w.markLayoutDirty();
            w.markPaintDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn inputLineCountArg(cx: *qjs.JSContext, argc: c_int, argv: [*c]qjs.JSValue) ?usize {
    if (argc < 1) return null;
    var value: i32 = 0;
    if (qjs.JS_ToInt32(cx, &value, argv[0]) != 0 or value <= 0) return null;
    return @intCast(value);
}

fn applyInputLineChange(w: *Widget) void {
    if (!w.kind.input.explicit_height) {
        w.height = w.kind.input.measureDefaultHeight(w);
    }
    w.markLayoutDirty();
    w.markPaintDirty();
}

fn jsInputSetLines(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (inputLineCountArg(cx, argc, argv)) |n| {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                w.kind.input.setLines(n);
                applyInputLineChange(w);
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputSetMinLines(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (inputLineCountArg(cx, argc, argv)) |n| {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                w.kind.input.setMinLines(n);
                applyInputLineChange(w);
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputSetMaxLines(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (inputLineCountArg(cx, argc, argv)) |n| {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                w.kind.input.setMaxLines(n);
                applyInputLineChange(w);
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputMaxLength(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getWidgetFromJs(cx, this_val)) |w| {
            if (w.kind == .input) {
                var max_v: i32 = 0;
                if (qjs.JS_ToInt32(cx, &max_v, argv[0]) == 0 and max_v > 0) {
                    w.kind.input.max_length = @intCast(max_v);
                } else {
                    w.kind.input.max_length = null;
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputDisabled(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .input) {
            const dis = if (argc >= 1) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
            w.kind.input.disabled = dis;
            if (dis) {
                const before = w.kind.input.selectionKey();
                w.kind.input.blur(w, cx);
                w.kind.input.emitSelectionIfChanged(cx, before);
            }
            w.markPaintDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputReadOnly(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .input) {
            const ro = if (argc >= 1) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
            w.kind.input.read_only = ro;
            w.markPaintDirty();
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputFocus(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .input) {
            w.kind.input.focus(w, cx);
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsInputBlur(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getWidgetFromJs(cx, this_val)) |w| {
        if (w.kind == .input) {
            const before = w.kind.input.selectionKey();
            w.kind.input.blur(w, cx);
            w.kind.input.emitSelectionIfChanged(cx, before);
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn bindInputEvent(comptime field_name: []const u8) qjs.JSCFunction {
    return struct {
        fn call(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
            const cx = c orelse return runtime.JS_UNDEFINED;
            if (argc >= 1 and qjs.JS_IsFunction(cx, argv[0])) {
                if (getWidgetFromJs(cx, this_val)) |w| {
                    if (w.kind == .input) {
                        const slot = &@field(w.kind.input, field_name);
                        if (slot.*) |old_fn| qjs.JS_FreeValue(cx, old_fn);
                        slot.* = qjs.JS_DupValue(cx, argv[0]);
                    }
                }
            }
            return qjs.JS_DupValue(cx, this_val);
        }
    }.call;
}

fn jsWidgetInput(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    var inp_data = InputWidget{};

    if (argc >= 1 and argv[0].tag != qjs.JS_TAG_UNDEFINED and argv[0].tag != qjs.JS_TAG_NULL) {
        if (runtime.jsToCString(cx, argv[0])) |ptr| {
            defer qjs.JS_FreeCString(cx, ptr);
            inp_data.setPlaceholder(allocator, std.mem.span(ptr));
        }
    }

    const handle = widget_pool.create(.{
        .width = 220,
        .height = 42,
        .padding = style.EdgeInsets.symmetric(10, 14),
        .style = .{
            .fill_color = style.Color.fromHex(0x1E293B),
            .border_width = 1.0,
            .border_color = style.Color.fromHex(0x334155),
            .border_radius = style.BorderRadius.all(8.0),
        },
        .kind = .{ .input = inp_data },
    }) orelse return runtime.JS_UNDEFINED;

    const obj = qjs.JS_NewObject(cx);
    attachBaseMethods(cx, obj, handle);
    _ = qjs.JS_SetPropertyStr(cx, obj, "value", runtime.jsNewCFunction(cx, jsInputValue, "value", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setValue", runtime.jsNewCFunction(cx, jsInputValue, "setValue", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "placeholder", runtime.jsNewCFunction(cx, jsInputPlaceholder, "placeholder", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setPlaceholder", runtime.jsNewCFunction(cx, jsInputPlaceholder, "setPlaceholder", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "fontSize", runtime.jsNewCFunction(cx, jsInputFontSize, "fontSize", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "color", runtime.jsNewCFunction(cx, jsInputColor, "color", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "placeholderColor", runtime.jsNewCFunction(cx, jsInputPlaceholderColor, "placeholderColor", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "caretColor", runtime.jsNewCFunction(cx, jsInputCaretColor, "caretColor", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "selectionColor", runtime.jsNewCFunction(cx, jsInputSelectionColor, "selectionColor", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "focusBorderColor", runtime.jsNewCFunction(cx, jsInputFocusBorderColor, "focusBorderColor", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "typeface", runtime.jsNewCFunction(cx, jsInputTypeface, "typeface", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "password", runtime.jsNewCFunction(cx, jsInputPassword, "password", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "imeType", runtime.jsNewCFunction(cx, jsInputImeType, "imeType", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "capitalize", runtime.jsNewCFunction(cx, jsInputImeCapitalize, "capitalize", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "autocorrect", runtime.jsNewCFunction(cx, jsInputAutocorrect, "autocorrect", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "multiline", runtime.jsNewCFunction(cx, jsInputSetMultiline, "multiline", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setMultiline", runtime.jsNewCFunction(cx, jsInputSetMultiline, "setMultiline", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "lines", runtime.jsNewCFunction(cx, jsInputSetLines, "lines", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setLines", runtime.jsNewCFunction(cx, jsInputSetLines, "setLines", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "minLines", runtime.jsNewCFunction(cx, jsInputSetMinLines, "minLines", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setMinLines", runtime.jsNewCFunction(cx, jsInputSetMinLines, "setMinLines", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "maxLines", runtime.jsNewCFunction(cx, jsInputSetMaxLines, "maxLines", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setMaxLines", runtime.jsNewCFunction(cx, jsInputSetMaxLines, "setMaxLines", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "maxLength", runtime.jsNewCFunction(cx, jsInputMaxLength, "maxLength", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "disabled", runtime.jsNewCFunction(cx, jsInputDisabled, "disabled", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "readOnly", runtime.jsNewCFunction(cx, jsInputReadOnly, "readOnly", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "focus", runtime.jsNewCFunction(cx, jsInputFocus, "focus", 0));
    _ = qjs.JS_SetPropertyStr(cx, obj, "blur", runtime.jsNewCFunction(cx, jsInputBlur, "blur", 0));

    _ = qjs.JS_SetPropertyStr(cx, obj, "onChange", runtime.jsNewCFunction(cx, bindInputEvent("on_change"), "onChange", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onSelect", runtime.jsNewCFunction(cx, bindInputEvent("on_select"), "onSelect", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onSubmit", runtime.jsNewCFunction(cx, bindInputEvent("on_submit"), "onSubmit", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onFocus", runtime.jsNewCFunction(cx, bindInputEvent("on_focus"), "onFocus", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onBlur", runtime.jsNewCFunction(cx, bindInputEvent("on_blur"), "onBlur", 1));
    return obj;
}

fn attachBaseMethods(cx: *qjs.JSContext, obj: qjs.JSValue, handle: widget_pool.WidgetHandle) void {
    _ = qjs.JS_SetPropertyStr(cx, obj, "__wid", qjs.JS_NewUint32(cx, handle.index));
    _ = qjs.JS_SetPropertyStr(cx, obj, "__wgen", qjs.JS_NewUint32(cx, handle.generation));

    _ = qjs.JS_SetPropertyStr(cx, obj, "width", runtime.jsNewCFunction(cx, jsWidgetWidth, "width", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "height", runtime.jsNewCFunction(cx, jsWidgetHeight, "height", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "size", runtime.jsNewCFunction(cx, jsWidgetSize, "size", 2));
    _ = qjs.JS_SetPropertyStr(cx, obj, "x", runtime.jsNewCFunction(cx, bindRelativeEdge(.left), "x", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "y", runtime.jsNewCFunction(cx, bindRelativeEdge(.top), "y", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "left", runtime.jsNewCFunction(cx, bindRelativeEdge(.left), "left", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "top", runtime.jsNewCFunction(cx, bindRelativeEdge(.top), "top", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "right", runtime.jsNewCFunction(cx, bindRelativeEdge(.right), "right", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "bottom", runtime.jsNewCFunction(cx, bindRelativeEdge(.bottom), "bottom", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "align", runtime.jsNewCFunction(cx, jsWidgetAlign, "align", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "center", runtime.jsNewCFunction(cx, jsWidgetCenter, "center", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "centerX", runtime.jsNewCFunction(cx, jsWidgetCenterX, "centerX", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "centerY", runtime.jsNewCFunction(cx, jsWidgetCenterY, "centerY", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "zIndex", runtime.jsNewCFunction(cx, jsWidgetZIndex, "zIndex", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "background", runtime.jsNewCFunction(cx, jsSetBackground, "background", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setBackground", runtime.jsNewCFunction(cx, jsSetBackground, "setBackground", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "visible", runtime.jsNewCFunction(cx, jsSetVisible, "visible", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setVisible", runtime.jsNewCFunction(cx, jsSetVisible, "setVisible", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "animation", runtime.jsNewCFunction(cx, anim_binding.jsWidgetSetAnimation, "animation", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setAnimation", runtime.jsNewCFunction(cx, anim_binding.jsWidgetSetAnimation, "setAnimation", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "padding", runtime.jsNewCFunction(cx, jsSetPadding, "padding", 4));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setPadding", runtime.jsNewCFunction(cx, jsSetPadding, "setPadding", 4));
    _ = qjs.JS_SetPropertyStr(cx, obj, "margin", runtime.jsNewCFunction(cx, jsSetMargin, "margin", 4));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setMargin", runtime.jsNewCFunction(cx, jsSetMargin, "setMargin", 4));
    _ = qjs.JS_SetPropertyStr(cx, obj, "borderRadius", runtime.jsNewCFunction(cx, jsSetBorderRadius, "borderRadius", 4));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setBorderRadius", runtime.jsNewCFunction(cx, jsSetBorderRadius, "setBorderRadius", 4));
    _ = qjs.JS_SetPropertyStr(cx, obj, "border", runtime.jsNewCFunction(cx, jsSetBorder, "border", 2));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setBorder", runtime.jsNewCFunction(cx, jsSetBorder, "setBorder", 2));

    _ = qjs.JS_SetPropertyStr(cx, obj, "onUpdate", runtime.jsNewCFunction(cx, bindEventField("on_update"), "onUpdate", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onPointerDown", runtime.jsNewCFunction(cx, bindEventField("on_pointer_down"), "onPointerDown", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onPointerMove", runtime.jsNewCFunction(cx, bindEventField("on_pointer_move"), "onPointerMove", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onPointerUp", runtime.jsNewCFunction(cx, bindEventField("on_pointer_up"), "onPointerUp", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onTouchDown", runtime.jsNewCFunction(cx, bindEventField("on_touch_down"), "onTouchDown", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onTouchMove", runtime.jsNewCFunction(cx, bindEventField("on_touch_move"), "onTouchMove", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onTouchUp", runtime.jsNewCFunction(cx, bindEventField("on_touch_up"), "onTouchUp", 1));
}

fn jsWidgetEmpty(c: ?*qjs.JSContext, _: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const handle = widget_pool.create(.{ .kind = .{ .empty = {} } }) orelse return runtime.JS_UNDEFINED;

    const obj = qjs.JS_NewObject(cx);
    attachBaseMethods(cx, obj, handle);
    return obj;
}

fn jsWidgetList(c: ?*qjs.JSContext, _: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const handle = widget_pool.create(.{ .kind = .{ .list = .{} } }) orelse return runtime.JS_UNDEFINED;

    const obj = qjs.JS_NewObject(cx);
    attachBaseMethods(cx, obj, handle);
    _ = qjs.JS_SetPropertyStr(cx, obj, "children", runtime.jsNewCFunction(cx, jsContainerChildren, "children", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "addChild", runtime.jsNewCFunction(cx, jsContainerAddChild, "addChild", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "removeChild", runtime.jsNewCFunction(cx, jsContainerRemoveChild, "removeChild", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "clearChildren", runtime.jsNewCFunction(cx, jsContainerClearChildren, "clearChildren", 0));
    _ = qjs.JS_SetPropertyStr(cx, obj, "gap", runtime.jsNewCFunction(cx, jsListGap, "gap", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "direction", runtime.jsNewCFunction(cx, jsListDirection, "direction", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "scrollable", runtime.jsNewCFunction(cx, jsListScrollable, "scrollable", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setScrollable", runtime.jsNewCFunction(cx, jsListScrollable, "setScrollable", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "scrollbar", runtime.jsNewCFunction(cx, jsListScrollbar, "scrollbar", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "inertia", runtime.jsNewCFunction(cx, jsListInertia, "inertia", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "scrollTo", runtime.jsNewCFunction(cx, jsListScrollTo, "scrollTo", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "scrollBy", runtime.jsNewCFunction(cx, jsListScrollBy, "scrollBy", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "getScrollOffset", runtime.jsNewCFunction(cx, jsListGetScrollOffset, "getScrollOffset", 0));
    _ = qjs.JS_SetPropertyStr(cx, obj, "wheelSpeed", runtime.jsNewCFunction(cx, jsListWheelSpeed, "wheelSpeed", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "alignItems", runtime.jsNewCFunction(cx, jsListAlignItems, "alignItems", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "justifyContent", runtime.jsNewCFunction(cx, jsListJustifyContent, "justifyContent", 1));
    return obj;
}

fn jsWidgetRelative(c: ?*qjs.JSContext, _: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const handle = widget_pool.create(.{ .kind = .{ .relative = .{} } }) orelse return runtime.JS_UNDEFINED;

    const obj = qjs.JS_NewObject(cx);
    attachBaseMethods(cx, obj, handle);
    _ = qjs.JS_SetPropertyStr(cx, obj, "children", runtime.jsNewCFunction(cx, jsContainerChildren, "children", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "addChild", runtime.jsNewCFunction(cx, jsContainerAddChild, "addChild", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "removeChild", runtime.jsNewCFunction(cx, jsContainerRemoveChild, "removeChild", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "clearChildren", runtime.jsNewCFunction(cx, jsContainerClearChildren, "clearChildren", 0));
    return obj;
}

fn jsWidgetText(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    var txt_data = TextWidget{};
    if (argc >= 1 and argv[0].tag != qjs.JS_TAG_UNDEFINED and argv[0].tag != qjs.JS_TAG_NULL) {
        if (runtime.jsToCString(cx, argv[0])) |ptr| {
            defer qjs.JS_FreeCString(cx, ptr);
            txt_data.setText(std.mem.span(ptr));
        }
    }

    const handle = widget_pool.create(.{
        .width = txt_data.measureWidth(),
        .height = txt_data.measureHeight(),
        .kind = .{ .text = txt_data },
    }) orelse return runtime.JS_UNDEFINED;

    const obj = qjs.JS_NewObject(cx);
    attachBaseMethods(cx, obj, handle);
    _ = qjs.JS_SetPropertyStr(cx, obj, "text", runtime.jsNewCFunction(cx, jsTextSetText, "text", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setText", runtime.jsNewCFunction(cx, jsTextSetText, "setText", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "fontSize", runtime.jsNewCFunction(cx, jsTextSetFontSize, "fontSize", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setFontSize", runtime.jsNewCFunction(cx, jsTextSetFontSize, "setFontSize", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "typeface", runtime.jsNewCFunction(cx, jsTextSetTypeface, "typeface", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setTypeface", runtime.jsNewCFunction(cx, jsTextSetTypeface, "setTypeface", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "color", runtime.jsNewCFunction(cx, jsTextSetColor, "color", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setColor", runtime.jsNewCFunction(cx, jsTextSetColor, "setColor", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "selectionColor", runtime.jsNewCFunction(cx, jsTextSetSelectionColor, "selectionColor", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "wrap", runtime.jsNewCFunction(cx, jsTextSetWrap, "wrap", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setWrap", runtime.jsNewCFunction(cx, jsTextSetWrap, "setWrap", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "selectable", runtime.jsNewCFunction(cx, jsTextSetSelectable, "selectable", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "setSelectable", runtime.jsNewCFunction(cx, jsTextSetSelectable, "setSelectable", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onSelect", runtime.jsNewCFunction(cx, bindTextEvent("on_select"), "onSelect", 1));
    return obj;
}

fn readScreenIndex(cx: *qjs.JSContext, ctrl_obj: qjs.JSValue) ?usize {
    const idx_val = qjs.JS_GetPropertyStr(cx, ctrl_obj, "__screenIndex");
    defer qjs.JS_FreeValue(cx, idx_val);

    var idx: i32 = -1;
    if (qjs.JS_ToInt32(cx, &idx, idx_val) == 0 and idx >= 0) {
        return @intCast(idx);
    }
    return null;
}

fn jsSetRoot(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc < 1) return runtime.JS_UNDEFINED;

    if (readScreenIndex(cx, this_val)) |screen_idx| {
        if (getWidgetFromJs(cx, argv[0])) |w| {
            screen_manager.setScreenRoot(cx, screen_idx, w.handle);
        }
    }
    return runtime.JS_UNDEFINED;
}

pub fn createControlObject(cx: *qjs.JSContext, screen_idx: i32) qjs.JSValue {
    const ctrl_obj = qjs.JS_NewObject(cx);
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "__screenIndex", qjs.JS_NewInt32(cx, screen_idx));
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "setRoot", runtime.jsNewCFunction(cx, jsSetRoot, "setRoot", 1));
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "loadFont", runtime.jsNewCFunction(cx, jsLoadFont, "loadFont", 2));
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "Animation", anim_binding.createAnimationNamespace(cx));
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "Empty", runtime.jsNewCFunction(cx, jsWidgetEmpty, "Empty", 0));
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "List", runtime.jsNewCFunction(cx, jsWidgetList, "List", 0));
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "Relative", runtime.jsNewCFunction(cx, jsWidgetRelative, "Relative", 0));
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "Text", runtime.jsNewCFunction(cx, jsWidgetText, "Text", 1));
    _ = qjs.JS_SetPropertyStr(cx, ctrl_obj, "Input", runtime.jsNewCFunction(cx, jsWidgetInput, "Input", 1));
    return ctrl_obj;
}
