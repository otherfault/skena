const std = @import("std");
const qjs = @import("qjs");
const widget = @import("widget/widget.zig");
const list_widget = @import("widget/list_widget.zig");
const style = @import("../graphics/style.zig");
const error_tracker = @import("../error_tracker.zig");

const allocator = std.heap.page_allocator;

fn getIntProp(c: *qjs.JSContext, obj: qjs.JSValue, key: [*:0]const u8, fallback: i32) i32 {
    const val = qjs.JS_GetPropertyStr(c, obj, key);
    defer qjs.JS_FreeValue(c, val);

    if (val.tag == qjs.JS_TAG_UNDEFINED or val.tag == qjs.JS_TAG_NULL) return fallback;

    var out: i32 = fallback;
    if (qjs.JS_ToInt32(c, &out, val) < 0) return fallback;
    return out;
}

fn parseHexColor(hex_str: []const u8) ?style.Color {
    if (hex_str.len == 7 and hex_str[0] == '#') {
        const val = std.fmt.parseInt(u32, hex_str[1..7], 16) catch return null;
        return style.Color.fromHex(val);
    }
    return null;
}

fn getStyleProp(c: *qjs.JSContext, obj: qjs.JSValue) ?style.Style {
    const bg_val = qjs.JS_GetPropertyStr(c, obj, "__background");
    defer qjs.JS_FreeValue(c, bg_val);

    if (bg_val.tag == qjs.JS_TAG_UNDEFINED or bg_val.tag == qjs.JS_TAG_NULL) return null;

    var st = style.Style{};
    if (bg_val.tag == qjs.JS_TAG_STRING) {
        if (qjs.JS_ToCStringLen2(c, null, bg_val, false)) |ptr| {
            defer qjs.JS_FreeCString(c, ptr);
            if (parseHexColor(std.mem.span(ptr))) |col| {
                st.fill_color = col;
            }
        }
    } else if (bg_val.tag == qjs.JS_TAG_INT or bg_val.tag == qjs.JS_TAG_FLOAT64) {
        var num: i64 = 0;
        if (qjs.JS_ToInt64(c, &num, bg_val) == 0 and num >= 0) {
            st.fill_color = style.Color.fromHex(@intCast(num));
        }
    }
    return st;
}

fn getCallbackProp(c: *qjs.JSContext, obj: qjs.JSValue, key: [*:0]const u8) ?qjs.JSValue {
    const val = qjs.JS_GetPropertyStr(c, obj, key);
    if (qjs.JS_IsFunction(c, val)) {
        return val;
    }
    qjs.JS_FreeValue(c, val);
    return null;
}

fn getDirectionProp(c: *qjs.JSContext, obj: qjs.JSValue) list_widget.Direction {
    const dir_val = qjs.JS_GetPropertyStr(c, obj, "__direction");
    defer qjs.JS_FreeValue(c, dir_val);

    if (dir_val.tag == qjs.JS_TAG_STRING) {
        if (qjs.JS_ToCStringLen2(c, null, dir_val, false)) |ptr| {
            defer qjs.JS_FreeCString(c, ptr);
            const slice = std.mem.span(ptr);
            if (std.mem.eql(u8, slice, "horizontal") or std.mem.eql(u8, slice, "row")) {
                return .horizontal;
            }
        }
    }
    return .vertical;
}

fn parseListKind(c: *qjs.JSContext, obj: qjs.JSValue) list_widget.List {
    var list_data = list_widget.List{
        .gap = getIntProp(c, obj, "__gap", 0),
        .direction = getDirectionProp(c, obj),
    };

    const children_val = qjs.JS_GetPropertyStr(c, obj, "__children");
    defer qjs.JS_FreeValue(c, children_val);

    if (children_val.tag != qjs.JS_TAG_OBJECT) return list_data;

    const len_val = qjs.JS_GetPropertyStr(c, children_val, "length");
    defer qjs.JS_FreeValue(c, len_val);

    if (len_val.tag == qjs.JS_TAG_UNDEFINED or len_val.tag == qjs.JS_TAG_NULL) return list_data;

    var len: i32 = 0;
    if (qjs.JS_ToInt32(c, &len, len_val) < 0 or len <= 0) return list_data;

    const count: usize = @intCast(len);
    for (0..count) |i| {
        const item_val = qjs.JS_GetPropertyUint32(c, children_val, @intCast(i));
        defer qjs.JS_FreeValue(c, item_val);

        if (item_val.tag != qjs.JS_TAG_OBJECT) continue;

        const child_widget = parseWidget(c, item_val);
        list_data.addChild(allocator, child_widget) catch {
            error_tracker.record(.ui, "parser.zig", "Gagal mengalokasikan child ke List");
            break;
        };
    }

    return list_data;
}

fn isListType(c: *qjs.JSContext, obj: qjs.JSValue) bool {
    const type_val = qjs.JS_GetPropertyStr(c, obj, "type");
    defer qjs.JS_FreeValue(c, type_val);

    if (type_val.tag == qjs.JS_TAG_STRING) {
        if (qjs.JS_ToCStringLen2(c, null, type_val, false)) |ptr| {
            defer qjs.JS_FreeCString(c, ptr);
            return std.mem.eql(u8, std.mem.span(ptr), "list");
        }
    }
    return false;
}

pub fn parseWidget(c: *qjs.JSContext, obj: qjs.JSValue) widget.Widget {
    if (obj.tag != qjs.JS_TAG_OBJECT) {
        error_tracker.record(.ui, "parser.zig", "Objek widget tidak valid");
        return .{};
    }

    const kind: widget.WidgetKind = if (isListType(c, obj))
        .{ .list = parseListKind(c, obj) }
    else
        .{ .empty = {} };

    return .{
        .width = getIntProp(c, obj, "__width", 0),
        .height = getIntProp(c, obj, "__height", 0),
        .style = getStyleProp(c, obj),
        .kind = kind,
        .on_update = getCallbackProp(c, obj, "__onUpdate"),
        .on_pointer_down = getCallbackProp(c, obj, "__onPointerDown"),
        .on_pointer_move = getCallbackProp(c, obj, "__onPointerMove"),
        .on_pointer_up = getCallbackProp(c, obj, "__onPointerUp"),
        .on_touch_down = getCallbackProp(c, obj, "__onTouchDown"),
        .on_touch_move = getCallbackProp(c, obj, "__onTouchMove"),
        .on_touch_up = getCallbackProp(c, obj, "__onTouchUp"),
    };
}
