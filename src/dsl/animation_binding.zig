const std = @import("std");
const qjs = @import("qjs");
const runtime = @import("runtime.zig");
const animation = @import("../ui/animation.zig");
const widget_pool = @import("../ui/widget/widget_pool.zig");
const Widget = @import("../ui/widget/widget.zig").Widget;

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

pub fn getAnimationFromJs(cx: *qjs.JSContext, obj: qjs.JSValue) ?animation.AnimationHandle {
    if (obj.tag != qjs.JS_TAG_OBJECT) return null;
    const idx_val = qjs.JS_GetPropertyStr(cx, obj, "__aid");
    defer qjs.JS_FreeValue(cx, idx_val);
    const gen_val = qjs.JS_GetPropertyStr(cx, obj, "__agen");
    defer qjs.JS_FreeValue(cx, gen_val);

    var idx: u32 = 0;
    var gen: u32 = 0;
    if (qjs.JS_ToUint32(cx, &idx, idx_val) < 0) return null;
    if (qjs.JS_ToUint32(cx, &gen, gen_val) < 0) return null;
    return .{ .index = idx, .generation = gen };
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

fn parseVec2Value(cx: *qjs.JSContext, v: qjs.JSValue, out_x: *f32, out_y: *f32) bool {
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

fn readVec2Field(cx: *qjs.JSContext, obj: qjs.JSValue, key: [*:0]const u8, out_x: *f32, out_y: *f32) bool {
    const v = qjs.JS_GetPropertyStr(cx, obj, key);
    defer qjs.JS_FreeValue(cx, v);
    return parseVec2Value(cx, v, out_x, out_y);
}

fn readFloatField(cx: *qjs.JSContext, obj: qjs.JSValue, key: [*:0]const u8, out: *f32) bool {
    const v = qjs.JS_GetPropertyStr(cx, obj, key);
    defer qjs.JS_FreeValue(cx, v);
    return readFiniteFloat(cx, v, out);
}

fn parseEasingName(s: []const u8) animation.Easing {
    if (std.mem.eql(u8, s, "linear")) return .linear;
    if (std.mem.eql(u8, s, "ease-in") or std.mem.eql(u8, s, "easeIn")) return .ease_in;
    if (std.mem.eql(u8, s, "ease-in-out") or std.mem.eql(u8, s, "easeInOut")) return .ease_in_out;
    if (std.mem.eql(u8, s, "back-out") or std.mem.eql(u8, s, "backOut")) return .back_out;
    return .ease_out;
}

fn jsAnimDuration(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getAnimationFromJs(cx, this_val)) |ah| {
            if (animation.getSpec(ah)) |spec| {
                var ms: f32 = 300;
                if (readFiniteFloat(cx, argv[0], &ms) and ms > 0) {
                    spec.duration_ms = ms;
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsAnimDelay(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getAnimationFromJs(cx, this_val)) |ah| {
            if (animation.getSpec(ah)) |spec| {
                var ms: f32 = 0;
                if (readFiniteFloat(cx, argv[0], &ms) and ms >= 0) {
                    spec.delay_ms = ms;
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsAnimEasing(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_STRING) {
        if (getAnimationFromJs(cx, this_val)) |ah| {
            if (animation.getSpec(ah)) |spec| {
                if (qjs.JS_ToCStringLen2(cx, null, argv[0], false)) |ptr| {
                    defer qjs.JS_FreeCString(cx, ptr);
                    spec.easing = parseEasingName(std.mem.span(ptr));
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsAnimYoyo(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getAnimationFromJs(cx, this_val)) |ah| {
        if (animation.getSpec(ah)) |spec| {
            spec.yoyo = if (argc >= 1) qjs.JS_ToBool(cx, argv[0]) > 0 else true;
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsAnimLoop(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getAnimationFromJs(cx, this_val)) |ah| {
        if (animation.getSpec(ah)) |spec| {
            if (argc < 1) {
                spec.max_cycles = -1;
            } else if (argv[0].tag == qjs.JS_TAG_BOOL) {
                spec.max_cycles = if (qjs.JS_ToBool(cx, argv[0]) > 0) -1 else 1;
            } else {
                var count: i32 = 1;
                if (qjs.JS_ToInt32(cx, &count, argv[0]) == 0) {
                    spec.max_cycles = if (count < 0) -1 else @max(1, count);
                }
            }
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsAnimOnComplete(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (getAnimationFromJs(cx, this_val)) |ah| {
            animation.setOnComplete(cx, ah, argv[0]);
        }
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsAnimPlay(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getAnimationFromJs(cx, this_val)) |ah| {
        animation.play(ah);
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsAnimStop(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getAnimationFromJs(cx, this_val)) |ah| {
        animation.stop(ah);
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn jsAnimPause(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (getAnimationFromJs(cx, this_val)) |ah| {
        animation.pause(ah);
    }
    return qjs.JS_DupValue(cx, this_val);
}

fn wrapAnimationHandle(cx: *qjs.JSContext, handle: animation.AnimationHandle) qjs.JSValue {
    const obj = qjs.JS_NewObject(cx);
    _ = qjs.JS_SetPropertyStr(cx, obj, "__aid", qjs.JS_NewUint32(cx, handle.index));
    _ = qjs.JS_SetPropertyStr(cx, obj, "__agen", qjs.JS_NewUint32(cx, handle.generation));

    _ = qjs.JS_SetPropertyStr(cx, obj, "duration", runtime.jsNewCFunction(cx, jsAnimDuration, "duration", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "delay", runtime.jsNewCFunction(cx, jsAnimDelay, "delay", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "easing", runtime.jsNewCFunction(cx, jsAnimEasing, "easing", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "yoyo", runtime.jsNewCFunction(cx, jsAnimYoyo, "yoyo", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "loop", runtime.jsNewCFunction(cx, jsAnimLoop, "loop", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "onComplete", runtime.jsNewCFunction(cx, jsAnimOnComplete, "onComplete", 1));
    _ = qjs.JS_SetPropertyStr(cx, obj, "play", runtime.jsNewCFunction(cx, jsAnimPlay, "play", 0));
    _ = qjs.JS_SetPropertyStr(cx, obj, "stop", runtime.jsNewCFunction(cx, jsAnimStop, "stop", 0));
    _ = qjs.JS_SetPropertyStr(cx, obj, "pause", runtime.jsNewCFunction(cx, jsAnimPause, "pause", 0));
    return obj;
}

fn parseCommonSpecFields(cx: *qjs.JSContext, cfg: qjs.JSValue, spec: *animation.AnimationSpec) void {
    _ = readFloatField(cx, cfg, "duration", &spec.duration_ms);
    _ = readFloatField(cx, cfg, "delay", &spec.delay_ms);

    const easing_val = qjs.JS_GetPropertyStr(cx, cfg, "easing");
    defer qjs.JS_FreeValue(cx, easing_val);
    if (easing_val.tag == qjs.JS_TAG_STRING) {
        if (qjs.JS_ToCStringLen2(cx, null, easing_val, false)) |ptr| {
            defer qjs.JS_FreeCString(cx, ptr);
            spec.easing = parseEasingName(std.mem.span(ptr));
        }
    }

    const yoyo_val = qjs.JS_GetPropertyStr(cx, cfg, "yoyo");
    defer qjs.JS_FreeValue(cx, yoyo_val);
    if (yoyo_val.tag == qjs.JS_TAG_BOOL) {
        spec.yoyo = qjs.JS_ToBool(cx, yoyo_val) > 0;
    }

    const loop_val = qjs.JS_GetPropertyStr(cx, cfg, "loop");
    defer qjs.JS_FreeValue(cx, loop_val);
    if (loop_val.tag == qjs.JS_TAG_BOOL) {
        spec.max_cycles = if (qjs.JS_ToBool(cx, loop_val) > 0) -1 else 1;
    } else if (loop_val.tag != qjs.JS_TAG_UNDEFINED and loop_val.tag != qjs.JS_TAG_NULL) {
        var count: i32 = 1;
        if (qjs.JS_ToInt32(cx, &count, loop_val) == 0) {
            spec.max_cycles = if (count < 0) -1 else @max(1, count);
        }
    }

    const cb_val = qjs.JS_GetPropertyStr(cx, cfg, "onComplete");
    defer qjs.JS_FreeValue(cx, cb_val);
    if (qjs.JS_IsFunction(cx, cb_val)) {
        spec.on_complete = qjs.JS_DupValue(cx, cb_val);
    }
}

fn jsAnimationCreate(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    var spec = animation.AnimationSpec{};

    if (argc >= 1 and argv[0].tag == qjs.JS_TAG_OBJECT) {
        const cfg = argv[0];

        const tr_obj = qjs.JS_GetPropertyStr(cx, cfg, "translate");
        defer qjs.JS_FreeValue(cx, tr_obj);
        if (tr_obj.tag != qjs.JS_TAG_UNDEFINED and tr_obj.tag != qjs.JS_TAG_NULL) {
            spec.translate.active = true;
            const has_from = readVec2Field(cx, tr_obj, "from", &spec.translate.from_x, &spec.translate.from_y);
            const has_to = readVec2Field(cx, tr_obj, "to", &spec.translate.to_x, &spec.translate.to_y);
            if (!has_from and !has_to) {
                _ = parseVec2Value(cx, tr_obj, &spec.translate.to_x, &spec.translate.to_y);
            }
        }

        const sc_obj = qjs.JS_GetPropertyStr(cx, cfg, "scale");
        defer qjs.JS_FreeValue(cx, sc_obj);
        if (sc_obj.tag != qjs.JS_TAG_UNDEFINED and sc_obj.tag != qjs.JS_TAG_NULL) {
            spec.scale.active = true;
            const has_from = readVec2Field(cx, sc_obj, "from", &spec.scale.from_x, &spec.scale.from_y);
            const has_to = readVec2Field(cx, sc_obj, "to", &spec.scale.to_x, &spec.scale.to_y);
            if (!has_from and !has_to) {
                _ = parseVec2Value(cx, sc_obj, &spec.scale.to_x, &spec.scale.to_y);
            }
        }

        const op_obj = qjs.JS_GetPropertyStr(cx, cfg, "opacity");
        defer qjs.JS_FreeValue(cx, op_obj);
        if (op_obj.tag != qjs.JS_TAG_UNDEFINED and op_obj.tag != qjs.JS_TAG_NULL) {
            spec.opacity.active = true;
            const has_from = readFloatField(cx, op_obj, "from", &spec.opacity.from);
            const has_to = readFloatField(cx, op_obj, "to", &spec.opacity.to);
            if (!has_from and !has_to) {
                _ = readFiniteFloat(cx, op_obj, &spec.opacity.to);
            }
        }

        const rot_obj = qjs.JS_GetPropertyStr(cx, cfg, "rotate");
        defer qjs.JS_FreeValue(cx, rot_obj);
        if (rot_obj.tag != qjs.JS_TAG_UNDEFINED and rot_obj.tag != qjs.JS_TAG_NULL) {
            spec.rotate.active = true;
            const has_from = readFloatField(cx, rot_obj, "from", &spec.rotate.from);
            const has_to = readFloatField(cx, rot_obj, "to", &spec.rotate.to);
            if (!has_from and !has_to) {
                _ = readFiniteFloat(cx, rot_obj, &spec.rotate.to);
            }
        }

        parseCommonSpecFields(cx, cfg, &spec);
    }

    const handle = animation.create(spec) orelse {
        if (spec.on_complete.tag >= 0) qjs.JS_FreeValue(cx, spec.on_complete);
        return qjs.JS_ThrowRangeError(cx, "Batas maksimum animasi tercapai");
    };
    return wrapAnimationHandle(cx, handle);
}

fn jsAnimationSequence(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc < 1 or !qjs.JS_IsArray(argv[0])) {
        return qjs.JS_ThrowTypeError(cx, "control.Animation.sequence() membutuhkan array animasi");
    }

    const arr = argv[0];
    const len_val = qjs.JS_GetPropertyStr(cx, arr, "length");
    defer qjs.JS_FreeValue(cx, len_val);

    var arr_len: u32 = 0;
    _ = qjs.JS_ToUint32(cx, &arr_len, len_val);

    var step_handles: [animation.MAX_SEQUENCE_STEPS]animation.AnimationHandle = undefined;
    var count: usize = 0;

    for (0..arr_len) |i| {
        if (count >= animation.MAX_SEQUENCE_STEPS) break;
        const elem = qjs.JS_GetPropertyUint32(cx, arr, @intCast(i));
        defer qjs.JS_FreeValue(cx, elem);

        if (getAnimationFromJs(cx, elem)) |ah| {
            step_handles[count] = ah;
            count += 1;
        }
    }

    var spec = animation.AnimationSpec{};
    if (argc >= 2 and argv[1].tag == qjs.JS_TAG_OBJECT) {
        parseCommonSpecFields(cx, argv[1], &spec);
    }

    const handle = animation.createSequence(step_handles[0..count], spec) orelse {
        if (spec.on_complete.tag >= 0) qjs.JS_FreeValue(cx, spec.on_complete);
        return qjs.JS_ThrowRangeError(cx, "Batas maksimum animasi tercapai");
    };
    return wrapAnimationHandle(cx, handle);
}

fn makePresetGetter(comptime spec_init: animation.AnimationSpec) qjs.JSCFunction {
    return struct {
        fn call(c: ?*qjs.JSContext, _: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
            const cx = c orelse return runtime.JS_UNDEFINED;
            var spec = spec_init;
            spec.auto_play = true;
            const handle = animation.create(spec) orelse return runtime.JS_UNDEFINED;
            return wrapAnimationHandle(cx, handle);
        }
    }.call;
}

fn definePresetProperty(cx: *qjs.JSContext, anim_ns: qjs.JSValue, name: [*:0]const u8, comptime spec: animation.AnimationSpec) void {
    const atom = qjs.JS_NewAtom(cx, name);
    defer qjs.JS_FreeAtom(cx, atom);
    const getter = runtime.jsNewCFunction(cx, makePresetGetter(spec), name, 0);
    _ = qjs.JS_DefinePropertyGetSet(cx, anim_ns, atom, getter, runtime.JS_UNDEFINED, qjs.JS_PROP_CONFIGURABLE);
}

pub fn createAnimationNamespace(cx: *qjs.JSContext) qjs.JSValue {
    const anim_ns = qjs.JS_NewObject(cx);
    _ = qjs.JS_SetPropertyStr(cx, anim_ns, "create", runtime.jsNewCFunction(cx, jsAnimationCreate, "create", 1));
    _ = qjs.JS_SetPropertyStr(cx, anim_ns, "sequence", runtime.jsNewCFunction(cx, jsAnimationSequence, "sequence", 2));

    definePresetProperty(cx, anim_ns, "zoomIn", .{
        .scale = .{ .active = true, .from_x = 0.6, .from_y = 0.6, .to_x = 1.0, .to_y = 1.0 },
        .opacity = .{ .active = true, .from = 0.0, .to = 1.0 },
        .duration_ms = 320.0,
        .easing = .back_out,
    });
    definePresetProperty(cx, anim_ns, "zoomOut", .{
        .scale = .{ .active = true, .from_x = 1.0, .from_y = 1.0, .to_x = 0.6, .to_y = 0.6 },
        .opacity = .{ .active = true, .from = 1.0, .to = 0.0 },
        .duration_ms = 260.0,
        .easing = .ease_in,
    });
    definePresetProperty(cx, anim_ns, "fadeIn", .{
        .opacity = .{ .active = true, .from = 0.0, .to = 1.0 },
        .duration_ms = 300.0,
        .easing = .ease_out,
    });
    definePresetProperty(cx, anim_ns, "fadeOut", .{
        .opacity = .{ .active = true, .from = 1.0, .to = 0.0 },
        .duration_ms = 250.0,
        .easing = .ease_in,
    });
    definePresetProperty(cx, anim_ns, "slideUp", .{
        .translate = .{ .active = true, .from_x = 0.0, .from_y = 24.0, .to_x = 0.0, .to_y = 0.0 },
        .opacity = .{ .active = true, .from = 0.0, .to = 1.0 },
        .duration_ms = 320.0,
        .easing = .ease_out,
    });
    definePresetProperty(cx, anim_ns, "slideDown", .{
        .translate = .{ .active = true, .from_x = 0.0, .from_y = -24.0, .to_x = 0.0, .to_y = 0.0 },
        .opacity = .{ .active = true, .from = 0.0, .to = 1.0 },
        .duration_ms = 320.0,
        .easing = .ease_out,
    });
    definePresetProperty(cx, anim_ns, "bounce", .{
        .translate = .{ .active = true, .from_x = 0.0, .from_y = 0.0, .to_x = 0.0, .to_y = -12.0 },
        .duration_ms = 350.0,
        .easing = .ease_in_out,
        .yoyo = true,
        .max_cycles = -1,
    });
    definePresetProperty(cx, anim_ns, "pulse", .{
        .scale = .{ .active = true, .from_x = 1.0, .from_y = 1.0, .to_x = 1.08, .to_y = 1.08 },
        .duration_ms = 500.0,
        .easing = .ease_in_out,
        .yoyo = true,
        .max_cycles = -1,
    });

    return anim_ns;
}

pub fn jsWidgetSetAnimation(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        const w = getWidgetFromJs(cx, this_val) orelse return qjs.JS_DupValue(cx, this_val);
        const ah = getAnimationFromJs(cx, argv[0]) orelse return qjs.JS_DupValue(cx, this_val);

        if (w.anim_handle) |old_ah| {
            if (old_ah.index != ah.index or old_ah.generation != ah.generation) {
                animation.destroy(cx, old_ah);
            }
        }
        w.anim_handle = ah;
        animation.attachTarget(ah, w.handle, false);
    }
    return qjs.JS_DupValue(cx, this_val);
}
