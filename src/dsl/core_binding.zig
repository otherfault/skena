const std = @import("std");
const qjs = @import("qjs");
const log = @import("../logger.zig");
const window = @import("../platform/window.zig");
const runtime = @import("runtime.zig");
const js_value = @import("js_value.zig");
const control = @import("control_binding.zig");
const screen_manager = @import("../ui/screen_manager.zig");
const fetch_binding = @import("fetch_binding.zig");

const LogLevel = enum { info, warn, err };

fn logJsArgs(c: *qjs.JSContext, level: LogLevel, argc: c_int, argv: [*c]qjs.JSValue) void {
    var buf: [4096]u8 = undefined;
    var pos: usize = 0;

    const count: usize = @intCast(@max(0, argc));
    for (0..count) |i| {
        if (i > 0 and pos < buf.len) {
            buf[pos] = ' ';
            pos += 1;
        }
        if (runtime.jsToCString(c, argv[i])) |str_ptr| {
            defer qjs.JS_FreeCString(c, str_ptr);
            const slice = std.mem.span(str_ptr);
            const copy_len = @min(slice.len, buf.len - pos);
            @memcpy(buf[pos .. pos + copy_len], slice[0..copy_len]);
            pos += copy_len;
        }
    }

    const msg = buf[0..pos];
    switch (level) {
        .info => log.info("JS", msg),
        .warn => log.warn("JS", msg),
        .err => log.err("JS", msg),
    }
}

fn jsConsoleLog(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (c) |cx| logJsArgs(cx, .info, argc, argv);
    return runtime.JS_UNDEFINED;
}

fn jsConsoleWarn(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (c) |cx| logJsArgs(cx, .warn, argc, argv);
    return runtime.JS_UNDEFINED;
}

fn jsConsoleError(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    if (c) |cx| logJsArgs(cx, .err, argc, argv);
    return runtime.JS_UNDEFINED;
}

fn jsWindowWidth(c: ?*qjs.JSContext, _: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    return qjs.JS_NewInt32(cx, window.getWidth());
}

fn jsWindowHeight(c: ?*qjs.JSContext, _: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    return qjs.JS_NewInt32(cx, window.getHeight());
}

fn jsWindowSetTitle(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc >= 1) {
        if (runtime.jsToCString(cx, argv[0])) |title_ptr| {
            window.setTitle(title_ptr);
            qjs.JS_FreeCString(cx, title_ptr);
        }
    }
    return runtime.JS_UNDEFINED;
}

fn jsWindowQuit(_: ?*qjs.JSContext, _: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    window.quit();
    return runtime.JS_UNDEFINED;
}

const MAX_TIMERS = 128;
const MAX_TIMER_ARGS = 8;

const TimerSlot = struct {
    active: bool = false,
    id: i32 = 0,
    remaining_ms: f32 = 0,
    interval_ms: f32 = 0,
    repeat: bool = false,
    callback: qjs.JSValue = runtime.JS_UNDEFINED,
    args: [MAX_TIMER_ARGS]qjs.JSValue = @splat(runtime.JS_UNDEFINED),
    arg_count: usize = 0,
};

var timers: [MAX_TIMERS]TimerSlot = @splat(.{});
var next_timer_id: i32 = 1;

fn freeTimerSlot(c: *qjs.JSContext, slot: *TimerSlot) void {
    if (!slot.active) return;
    qjs.JS_FreeValue(c, slot.callback);
    slot.callback = runtime.JS_UNDEFINED;

    for (0..slot.arg_count) |i| {
        qjs.JS_FreeValue(c, slot.args[i]);
        slot.args[i] = runtime.JS_UNDEFINED;
    }
    slot.arg_count = 0;
    slot.active = false;
}

fn scheduleTimer(c: *qjs.JSContext, argc: c_int, argv: [*c]qjs.JSValue, repeat: bool) qjs.JSValue {
    if (argc < 1 or !qjs.JS_IsFunction(c, argv[0])) {
        return qjs.JS_ThrowTypeError(c, "Timer membutuhkan callback function");
    }

    var delay_f64: f64 = 0.0;
    if (argc >= 2 and argv[1].tag != qjs.JS_TAG_UNDEFINED and argv[1].tag != qjs.JS_TAG_NULL) {
        if (qjs.JS_ToFloat64(c, &delay_f64, argv[1]) < 0 or std.math.isNan(delay_f64)) {
            delay_f64 = 0.0;
        }
    }
    const delay_ms: f32 = @max(0.0, @as(f32, @floatCast(delay_f64)));

    for (&timers) |*slot| {
        if (!slot.active) {
            const id = next_timer_id;
            next_timer_id += 1;
            if (next_timer_id <= 0) next_timer_id = 1;

            slot.active = true;
            slot.id = id;
            slot.remaining_ms = delay_ms;
            slot.interval_ms = delay_ms;
            slot.repeat = repeat;
            slot.callback = qjs.JS_DupValue(c, argv[0]);

            const total_args: usize = @intCast(@max(0, argc));
            const extra_count = if (total_args > 2) @min(total_args - 2, MAX_TIMER_ARGS) else 0;
            slot.arg_count = extra_count;
            for (0..extra_count) |i| {
                slot.args[i] = qjs.JS_DupValue(c, argv[i + 2]);
            }

            return qjs.JS_NewInt32(c, id);
        }
    }

    return qjs.JS_ThrowRangeError(c, "Batas maksimum timer tercapai");
}

fn jsSetTimeout(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    return scheduleTimer(cx, argc, argv, false);
}

fn jsSetInterval(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    return scheduleTimer(cx, argc, argv, true);
}

fn jsClearTimer(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc < 1 or argv[0].tag == qjs.JS_TAG_UNDEFINED or argv[0].tag == qjs.JS_TAG_NULL) {
        return runtime.JS_UNDEFINED;
    }

    var target_id: i32 = 0;
    if (qjs.JS_ToInt32(cx, &target_id, argv[0]) < 0) return runtime.JS_UNDEFINED;

    for (&timers) |*slot| {
        if (slot.active and slot.id == target_id) {
            freeTimerSlot(cx, slot);
            break;
        }
    }
    return runtime.JS_UNDEFINED;
}

pub fn tickTimers(c: *qjs.JSContext, dt_ms: f32) void {
    for (&timers) |*slot| {
        if (!slot.active) continue;

        slot.remaining_ms -= dt_ms;
        if (slot.remaining_ms <= 0.0) {
            // Salin callback & argumen sebelum JS_Call agar aman jika callback memanggil clearTimeout/setTimeout
            const cb_copy = qjs.JS_DupValue(c, slot.callback);
            const arg_count = slot.arg_count;
            var args_copy: [MAX_TIMER_ARGS]qjs.JSValue = @splat(runtime.JS_UNDEFINED);
            for (0..arg_count) |i| {
                args_copy[i] = qjs.JS_DupValue(c, slot.args[i]);
            }

            if (slot.repeat) {
                const step = @max(1.0, slot.interval_ms);
                slot.remaining_ms = @rem(slot.remaining_ms, step) + step;
            } else {
                freeTimerSlot(c, slot);
            }

            const res = qjs.JS_Call(
                c,
                cb_copy,
                runtime.JS_UNDEFINED,
                @intCast(arg_count),
                if (arg_count > 0) &args_copy else null,
            );
            if (res.tag == qjs.JS_TAG_EXCEPTION) {
                runtime.handleException(c, "<timer>");
            }
            qjs.JS_FreeValue(c, res);

            for (0..arg_count) |i| {
                qjs.JS_FreeValue(c, args_copy[i]);
            }
            qjs.JS_FreeValue(c, cb_copy);
        }
    }
}

pub fn clearAllTimers(c: *qjs.JSContext) void {
    for (&timers) |*slot| {
        freeTimerSlot(c, slot);
    }
}

fn jsRender(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, args: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;

    if (argc < 1 or !qjs.JS_IsFunction(cx, args[0])) {
        _ = qjs.JS_ThrowTypeError(cx, "window.render() membutuhkan callback function");
        return runtime.JS_UNDEFINED;
    }

    const screen_obj = qjs.JS_NewObject(cx);
    defer qjs.JS_FreeValue(cx, screen_obj);

    _ = qjs.JS_SetPropertyStr(cx, screen_obj, "width", qjs.JS_NewInt32(cx, window.getWidth()));
    _ = qjs.JS_SetPropertyStr(cx, screen_obj, "height", qjs.JS_NewInt32(cx, window.getHeight()));
    _ = qjs.JS_SetPropertyStr(cx, screen_obj, "control", control.createControlObject(cx));

    var argv = [_]qjs.JSValue{screen_obj};
    const res = qjs.JS_Call(cx, args[0], runtime.JS_UNDEFINED, 1, &argv);
    defer qjs.JS_FreeValue(cx, res);

    if (res.tag == qjs.JS_TAG_EXCEPTION) {
        runtime.handleException(cx, "<screen>");
    }

    return runtime.JS_UNDEFINED;
}

pub fn register(c: *qjs.JSContext) void {
    const global = qjs.JS_GetGlobalObject(c);
    defer js_value.free(c, global);

    const console_obj = qjs.JS_NewObject(c);
    _ = qjs.JS_SetPropertyStr(c, console_obj, "log", runtime.jsNewCFunction(c, jsConsoleLog, "log", 1));
    _ = qjs.JS_SetPropertyStr(c, console_obj, "warn", runtime.jsNewCFunction(c, jsConsoleWarn, "warn", 1));
    _ = qjs.JS_SetPropertyStr(c, console_obj, "error", runtime.jsNewCFunction(c, jsConsoleError, "error", 1));
    _ = qjs.JS_SetPropertyStr(c, global, "console", console_obj);

    const win_obj = qjs.JS_NewObject(c);
    _ = qjs.JS_SetPropertyStr(c, win_obj, "width", runtime.jsNewCFunction(c, jsWindowWidth, "width", 0));
    _ = qjs.JS_SetPropertyStr(c, win_obj, "height", runtime.jsNewCFunction(c, jsWindowHeight, "height", 0));
    _ = qjs.JS_SetPropertyStr(c, win_obj, "setTitle", runtime.jsNewCFunction(c, jsWindowSetTitle, "setTitle", 1));
    _ = qjs.JS_SetPropertyStr(c, win_obj, "quit", runtime.jsNewCFunction(c, jsWindowQuit, "quit", 0));
    _ = qjs.JS_SetPropertyStr(c, win_obj, "screen", screen_manager.createScreenNamespace(c));
    _ = qjs.JS_SetPropertyStr(c, global, "window", win_obj);

    _ = qjs.JS_SetPropertyStr(c, global, "fetch", runtime.jsNewCFunction(c, fetch_binding.jsFetch, "fetch", 2));

    _ = qjs.JS_SetPropertyStr(c, global, "setTimeout", runtime.jsNewCFunction(c, jsSetTimeout, "setTimeout", 2));
    _ = qjs.JS_SetPropertyStr(c, global, "setTimeOut", runtime.jsNewCFunction(c, jsSetTimeout, "setTimeOut", 2));
    _ = qjs.JS_SetPropertyStr(c, global, "setInterval", runtime.jsNewCFunction(c, jsSetInterval, "setInterval", 2));
    _ = qjs.JS_SetPropertyStr(c, global, "clearTimeout", runtime.jsNewCFunction(c, jsClearTimer, "clearTimeout", 1));
    _ = qjs.JS_SetPropertyStr(c, global, "clearInterval", runtime.jsNewCFunction(c, jsClearTimer, "clearInterval", 1));
}
