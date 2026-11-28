const std = @import("std");
const qjs = @import("qjs");
const sdl = @import("sdl3");
const log = @import("../logger.zig");
const error_tracker = @import("../error_tracker.zig");
const js_value = @import("js_value.zig");
const core_binding = @import("core_binding.zig");
const async_task = @import("../async_task.zig");

var rt: ?*qjs.JSRuntime = null;
var ctx: ?*qjs.JSContext = null;

pub const JS_UNDEFINED = qjs.JSValue{
    .u = std.mem.zeroes(qjs.JSValueUnion),
    .tag = qjs.JS_TAG_UNDEFINED,
};

pub const JS_NULL = qjs.JSValue{
    .u = std.mem.zeroes(qjs.JSValueUnion),
    .tag = qjs.JS_TAG_NULL,
};

pub fn jsIsException(val: qjs.JSValue) bool {
    return val.tag == qjs.JS_TAG_EXCEPTION;
}

pub fn jsNewCFunction(c: *qjs.JSContext, func: qjs.JSCFunction, name: [*:0]const u8, length: c_int) qjs.JSValue {
    return qjs.JS_NewCFunction2(c, func, name, length, qjs.JS_CFUNC_generic, 0);
}

pub fn jsToCString(c: *qjs.JSContext, val: qjs.JSValue) ?[*:0]const u8 {
    return qjs.JS_ToCStringLen2(c, null, val, false);
}

// --- Ekstraksi Lokasi & Pelacakan Error JS ---

fn parseLocationFromLine(line: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, line, " \t\r");
    if (trimmed.len == 0) return null;

    if (std.mem.indexOfScalar(u8, trimmed, '(')) |open_idx| {
        if (std.mem.lastIndexOfScalar(u8, trimmed, ')')) |close_idx| {
            if (close_idx > open_idx + 1) {
                const inside = trimmed[open_idx + 1 .. close_idx];
                if (std.mem.indexOfScalar(u8, inside, ':') != null) {
                    return inside;
                }
            }
        }
    }

    if (std.mem.startsWith(u8, trimmed, "at ") and trimmed.len > 3) {
        const after_at = std.mem.trim(u8, trimmed[3..], " \t");
        if (std.mem.indexOfScalar(u8, after_at, ':') != null) {
            return after_at;
        }
    }

    return null;
}

/// Mengambil "file:baris:kolom" dari frame valid teratas pada stack trace QuickJS
pub fn extractTopLocation(stack_slice: []const u8) ?[]const u8 {
    if (stack_slice.len == 0) return null;

    var lines = std.mem.tokenizeScalar(u8, stack_slice, '\n');
    while (lines.next()) |line| {
        if (parseLocationFromLine(line)) |loc| {
            return loc;
        }
    }
    return null;
}

fn appendCauseChain(c: *qjs.JSContext, root_err: qjs.JSValue, builder: *error_tracker.EntryBuilder) void {
    if (root_err.tag != qjs.JS_TAG_OBJECT) return;

    var current_err = qjs.JS_GetPropertyStr(c, root_err, "cause");
    var depth: usize = 0;
    while (depth < 8 and current_err.tag != qjs.JS_TAG_UNDEFINED and current_err.tag != qjs.JS_TAG_NULL) : (depth += 1) {
        // Tangkap nilai iterasi ini: `defer` dievaluasi saat scope keluar,
        // jadi jika memakai `current_err` langsung, nilai `cause` berikutnya
        // yang akan di-free (use-after-free pada iterasi berikutnya).
        const err = current_err;
        defer js_value.free(c, err);

        if (jsToCString(c, err)) |cause_msg_ptr| {
            defer qjs.JS_FreeCString(c, cause_msg_ptr);
            builder.appendTrace("Caused by: ");
            builder.appendTrace(std.mem.span(cause_msg_ptr));
            builder.appendTrace("\n");
        }

        if (err.tag == qjs.JS_TAG_OBJECT) {
            const cause_stack = qjs.JS_GetPropertyStr(c, err, "stack");
            defer js_value.free(c, cause_stack);
            if (cause_stack.tag != qjs.JS_TAG_UNDEFINED and cause_stack.tag != qjs.JS_TAG_NULL) {
                if (jsToCString(c, cause_stack)) |cs_ptr| {
                    defer qjs.JS_FreeCString(c, cs_ptr);
                    builder.appendTraceLines(std.mem.span(cs_ptr));
                }
            }
            current_err = qjs.JS_GetPropertyStr(c, err, "cause");
        } else {
            current_err = JS_UNDEFINED;
        }
    }
}

fn setFallbackLocation(
    c: *qjs.JSContext,
    err_val: qjs.JSValue,
    fallback_file: []const u8,
    builder: *error_tracker.EntryBuilder,
) void {
    var file_slice: []const u8 = fallback_file;
    var file_ptr_opt: ?[*:0]const u8 = null;
    defer if (file_ptr_opt) |p| qjs.JS_FreeCString(c, p);

    const file_val = qjs.JS_GetPropertyStr(c, err_val, "fileName");
    defer qjs.JS_FreeValue(c, file_val);
    if (file_val.tag != qjs.JS_TAG_UNDEFINED and file_val.tag != qjs.JS_TAG_NULL) {
        if (jsToCString(c, file_val)) |fp| {
            file_ptr_opt = fp;
            file_slice = std.mem.span(fp);
        }
    }

    var line_num: i32 = 0;
    const line_val = qjs.JS_GetPropertyStr(c, err_val, "lineNumber");
    defer qjs.JS_FreeValue(c, line_val);
    if (line_val.tag != qjs.JS_TAG_UNDEFINED and line_val.tag != qjs.JS_TAG_NULL) {
        _ = qjs.JS_ToInt32(c, &line_num, line_val);
    }

    if (file_slice.len > 0 and line_num > 0) {
        builder.setLocationWithLine(file_slice, line_num);
    } else {
        builder.setLocation(file_slice);
    }
}

pub fn trackJsErrorValue(c: *qjs.JSContext, err_val: qjs.JSValue, fallback_file: []const u8) void {
    var msg_slice: []const u8 = "(Unknown JS Error)";
    var msg_ptr_opt: ?[*:0]const u8 = null;
    defer if (msg_ptr_opt) |p| qjs.JS_FreeCString(c, p);

    if (jsToCString(c, err_val)) |mp| {
        msg_ptr_opt = mp;
        msg_slice = std.mem.span(mp);
    }

    var builder = error_tracker.begin(.script, msg_slice);

    var stack_ptr_opt: ?[*:0]const u8 = null;
    defer if (stack_ptr_opt) |p| qjs.JS_FreeCString(c, p);

    var stack_slice: []const u8 = "";
    const stack_val = qjs.JS_GetPropertyStr(c, err_val, "stack");
    defer qjs.JS_FreeValue(c, stack_val);
    if (stack_val.tag != qjs.JS_TAG_UNDEFINED and stack_val.tag != qjs.JS_TAG_NULL) {
        if (jsToCString(c, stack_val)) |sp| {
            stack_ptr_opt = sp;
            stack_slice = std.mem.span(sp);
        }
    }

    builder.appendTraceLines(stack_slice);
    appendCauseChain(c, err_val, &builder);

    if (extractTopLocation(stack_slice)) |loc| {
        builder.setLocation(loc);
    } else {
        setFallbackLocation(c, err_val, fallback_file, &builder);
    }

    builder.commit();
}

pub fn handleException(c: *qjs.JSContext, fallback_file: []const u8) void {
    const exc = qjs.JS_GetException(c);
    defer qjs.JS_FreeValue(c, exc);
    trackJsErrorValue(c, exc, fallback_file);
}

// --- ES Module Loader (`import` & `export`) ---

fn loadScriptBytes(path: [*:0]const u8, out_size: *usize) ?*anyopaque {
    if (sdl.SDL_LoadFile(path, out_size)) |ptr| {
        return ptr;
    }

    const slice = std.mem.span(path);
    if (!std.mem.endsWith(u8, slice, ".js") and slice.len + 4 <= 512) {
        var buf: [512]u8 = undefined;
        @memcpy(buf[0..slice.len], slice);
        @memcpy(buf[slice.len .. slice.len + 3], ".js");
        buf[slice.len + 3] = 0;
        const alt_path: [*:0]const u8 = buf[0 .. slice.len + 3 :0];
        return sdl.SDL_LoadFile(alt_path, out_size);
    }

    return null;
}

fn esModuleLoader(c: ?*qjs.JSContext, module_name: [*c]const u8, _: ?*anyopaque) callconv(.c) ?*qjs.JSModuleDef {
    const cx = c orelse return null;
    const mod_path: [*:0]const u8 = @ptrCast(module_name);

    var size: usize = 0;
    const ptr = loadScriptBytes(mod_path, &size) orelse {
        _ = qjs.JS_ThrowReferenceError(cx, "Modul tidak ditemukan: %s", mod_path);
        return null;
    };
    defer sdl.SDL_free(ptr);

    const raw_ptr: [*:0]const u8 = @ptrCast(ptr);
    const flags = qjs.JS_EVAL_TYPE_MODULE | qjs.JS_EVAL_FLAG_COMPILE_ONLY;
    const func_val = qjs.JS_Eval(cx, raw_ptr, size, mod_path, flags);
    if (jsIsException(func_val)) {
        return null;
    }

    const mod_def: ?*qjs.JSModuleDef = @ptrCast(func_val.u.ptr);
    qjs.JS_FreeValue(cx, func_val);
    return mod_def;
}

pub fn promiseRejectionTracker(
    c: ?*qjs.JSContext,
    _: qjs.JSValue,
    reason: qjs.JSValue,
    is_handled: bool,
    _: ?*anyopaque,
) callconv(.c) void {
    if (is_handled) return;
    if (c) |cx| {
        trackJsErrorValue(cx, reason, "<promise>");
    }
}

// --- Public API ---

pub fn init() !void {
    if (ctx != null) return;

    rt = qjs.JS_NewRuntime() orelse {
        error_tracker.record(.system, "runtime.zig", "Gagal membuat JSRuntime!");
        return error.JSRuntimeInitFailed;
    };
    errdefer {
        if (rt) |r| qjs.JS_FreeRuntime(r);
        rt = null;
    }

    qjs.JS_SetModuleLoaderFunc(rt.?, null, &esModuleLoader, null);
    qjs.JS_SetHostPromiseRejectionTracker(rt.?, &promiseRejectionTracker, null);

    ctx = qjs.JS_NewContext(rt) orelse {
        error_tracker.record(.system, "runtime.zig", "Gagal membuat JSContext!");
        return error.JSContextInitFailed;
    };

    core_binding.register(ctx.?);
    try async_task.init(0);
    log.info("QuickJS", "VM JavaScript siap");
}

pub fn evalScript(code: [:0]const u8, filename: [*:0]const u8) void {
    const c = ctx orelse return;
    const res = qjs.JS_Eval(c, code.ptr, code.len, filename, qjs.JS_EVAL_TYPE_GLOBAL);
    defer qjs.JS_FreeValue(c, res);

    if (jsIsException(res)) {
        handleException(c, std.mem.span(filename));
        return;
    }

    tick(0.0);
}

pub fn evalFile(path: [*:0]const u8) void {
    const c = ctx orelse return;
    const path_slice = std.mem.span(path);

    var size: usize = 0;
    const ptr = loadScriptBytes(path, &size) orelse {
        error_tracker.record(.script, path_slice, "File skrip tidak ditemukan");
        return;
    };
    defer sdl.SDL_free(ptr);

    const raw_ptr: [*:0]const u8 = @ptrCast(ptr);
    const res = qjs.JS_Eval(c, raw_ptr, size, path, qjs.JS_EVAL_TYPE_MODULE);
    defer qjs.JS_FreeValue(c, res);

    if (jsIsException(res)) {
        handleException(c, path_slice);
        return;
    }

    tick(0.0);
}

pub fn tick(dt_ms: f32) void {
    const r = rt orelse return;
    const c = ctx orelse return;

    // 1. Majukan timer (setTimeout / setInterval)
    core_binding.tickTimers(c, dt_ms);

    _ = async_task.poll(c);

    // 2. Jalankan seluruh Promise microtasks (resume `async` / `await`)
    var pending_ctx: ?*qjs.JSContext = null;
    while (qjs.JS_ExecutePendingJob(r, &pending_ctx) > 0) {}
}

pub fn getContext() ?*qjs.JSContext {
    return ctx;
}

pub fn destroy() void {
    if (ctx) |c| {
        async_task.shutdown(c);
        core_binding.clearAllTimers(c);
        qjs.JS_FreeContext(c);
        ctx = null;
    } else {
        async_task.shutdown(null);
    }
    if (rt) |r| {
        qjs.JS_FreeRuntime(r);
        rt = null;
    }
    log.info("QuickJS", "VM JavaScript dihancurkan");
}
