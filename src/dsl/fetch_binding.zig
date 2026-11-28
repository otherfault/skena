const std = @import("std");
const qjs = @import("qjs");
const runtime = @import("runtime.zig");
const async_task = @import("../async_task.zig");
const http = @import("../network/http.zig");

const allocator = std.heap.page_allocator;

fn freeHeaders(headers: []std.http.Header) void {
    for (headers) |h| {
        allocator.free(h.name);
        allocator.free(h.value);
    }
    if (headers.len > 0) allocator.free(headers);
}

/// Buffer native yang dikumpulkan saat parsing opsi fetch. Satu pemilik saja:
/// di-free oleh parseFetchOptions saat error, atau dipindah ke FetchJob.
const FetchOptions = struct {
    url: []u8 = &.{},
    method: []u8 = &.{},
    headers: []std.http.Header = &.{},
    body: ?[]u8 = null,
    max_response_bytes: usize = 16 * 1024 * 1024,

    fn deinit(self: *FetchOptions) void {
        if (self.url.len > 0) allocator.free(self.url);
        if (self.method.len > 0) allocator.free(self.method);
        freeHeaders(self.headers);
        if (self.body) |b| allocator.free(b);
        self.* = .{};
    }

    /// Pindahkan kepemilikan ke FetchJob tanpa menyalin.
    fn disown(self: *FetchOptions) FetchOptions {
        const owned = self.*;
        self.* = .{};
        return owned;
    }
};

const FetchJob = struct {
    url: []u8,
    method: []u8,
    headers: []std.http.Header,
    body: ?[]u8,
    max_response_bytes: usize,

    resolve_fn: qjs.JSValue,
    reject_fn: qjs.JSValue,

    response: http.ResponseData = .{},

    fn freeRequestData(self: *FetchJob) void {
        if (self.url.len > 0) allocator.free(self.url);
        if (self.method.len > 0) allocator.free(self.method);
        freeHeaders(self.headers);
        if (self.body) |b| allocator.free(b);
    }

    fn destroy(self: *FetchJob, cx: ?*qjs.JSContext) void {
        if (cx) |c| {
            qjs.JS_FreeValue(c, self.resolve_fn);
            qjs.JS_FreeValue(c, self.reject_fn);
        }
        self.response.deinit(allocator);
        self.freeRequestData();
        allocator.destroy(self);
    }
};

const fetch_vtable = async_task.VTable{
    .work = &fetchWork,
    .complete = &fetchComplete,
    .cancel = &fetchCancel,
};

fn fetchWork(payload: *anyopaque) void {
    const job: *FetchJob = @ptrCast(@alignCast(payload));
    job.response = http.send(allocator, .{
        .url = job.url,
        .method = job.method,
        .headers = job.headers,
        .body = job.body,
        .max_response_bytes = job.max_response_bytes,
    });
}

fn fetchCancel(cx: ?*qjs.JSContext, payload: *anyopaque) void {
    const job: *FetchJob = @ptrCast(@alignCast(payload));
    job.destroy(cx);
}

fn makeResolvedPromise(cx: *qjs.JSContext, value: qjs.JSValue) qjs.JSValue {
    var funcs: [2]qjs.JSValue = .{ runtime.JS_UNDEFINED, runtime.JS_UNDEFINED };
    const promise = qjs.JS_NewPromiseCapability(cx, &funcs);
    if (runtime.jsIsException(promise)) {
        qjs.JS_FreeValue(cx, value);
        return promise;
    }

    var argv = [_]qjs.JSValue{value};
    const res = qjs.JS_Call(cx, funcs[0], runtime.JS_UNDEFINED, 1, &argv);
    qjs.JS_FreeValue(cx, res);
    qjs.JS_FreeValue(cx, value);
    qjs.JS_FreeValue(cx, funcs[0]);
    qjs.JS_FreeValue(cx, funcs[1]);
    return promise;
}

fn makeRejectedErrorPromise(cx: *qjs.JSContext, msg: []const u8) qjs.JSValue {
    var funcs: [2]qjs.JSValue = .{ runtime.JS_UNDEFINED, runtime.JS_UNDEFINED };
    const promise = qjs.JS_NewPromiseCapability(cx, &funcs);
    if (runtime.jsIsException(promise)) return promise;

    const err_obj = qjs.JS_NewError(cx);
    _ = qjs.JS_SetPropertyStr(cx, err_obj, "message", qjs.JS_NewStringLen(cx, msg.ptr, msg.len));

    var argv = [_]qjs.JSValue{err_obj};
    const res = qjs.JS_Call(cx, funcs[1], runtime.JS_UNDEFINED, 1, &argv);
    qjs.JS_FreeValue(cx, res);
    qjs.JS_FreeValue(cx, err_obj);
    qjs.JS_FreeValue(cx, funcs[0]);
    qjs.JS_FreeValue(cx, funcs[1]);
    return promise;
}

fn getResponseRawSlice(cx: *qjs.JSContext, this_val: qjs.JSValue) ?[]const u8 {
    const raw_val = qjs.JS_GetPropertyStr(cx, this_val, "__rawBytes");
    defer qjs.JS_FreeValue(cx, raw_val);

    const len_val = qjs.JS_GetPropertyStr(cx, this_val, "__rawLen");
    defer qjs.JS_FreeValue(cx, len_val);

    var logical_len_i64: i64 = 0;
    if (qjs.JS_ToInt64(cx, &logical_len_i64, len_val) < 0 or logical_len_i64 < 0) {
        return null;
    }
    const logical_len: usize = @intCast(logical_len_i64);

    var buf_size: usize = 0;
    const ptr = qjs.JS_GetArrayBuffer(cx, &buf_size, raw_val) orelse return null;
    if (logical_len > buf_size) return null;

    const bytes: [*]const u8 = @ptrCast(ptr);
    return bytes[0..logical_len];
}

fn jsResponseText(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const slice = getResponseRawSlice(cx, this_val) orelse {
        return makeRejectedErrorPromise(cx, "Body response tidak tersedia");
    };
    const str_val = qjs.JS_NewStringLen(cx, slice.ptr, slice.len);
    return makeResolvedPromise(cx, str_val);
}

fn jsResponseJson(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const slice = getResponseRawSlice(cx, this_val) orelse {
        return makeRejectedErrorPromise(cx, "Body response tidak tersedia");
    };

    // Buffer `__rawBytes` dialokasikan dengan 1 byte null-terminator di akhir
    const z_ptr: [*:0]const u8 = @ptrCast(slice.ptr);
    const parsed = qjs.JS_ParseJSON(cx, z_ptr, slice.len, "<fetch-json>");
    if (runtime.jsIsException(parsed)) {
        const exc = qjs.JS_GetException(cx);
        var funcs: [2]qjs.JSValue = .{ runtime.JS_UNDEFINED, runtime.JS_UNDEFINED };
        const promise = qjs.JS_NewPromiseCapability(cx, &funcs);
        var argv = [_]qjs.JSValue{exc};
        const call_res = qjs.JS_Call(cx, funcs[1], runtime.JS_UNDEFINED, 1, &argv);
        qjs.JS_FreeValue(cx, call_res);
        qjs.JS_FreeValue(cx, exc);
        qjs.JS_FreeValue(cx, funcs[0]);
        qjs.JS_FreeValue(cx, funcs[1]);
        return promise;
    }

    return makeResolvedPromise(cx, parsed);
}

fn jsResponseArrayBuffer(c: ?*qjs.JSContext, this_val: qjs.JSValue, _: c_int, _: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const slice = getResponseRawSlice(cx, this_val) orelse {
        return makeRejectedErrorPromise(cx, "Body response tidak tersedia");
    };
    const ab = qjs.JS_NewArrayBufferCopy(cx, slice.ptr, slice.len);
    return makeResolvedPromise(cx, ab);
}

fn jsHeadersGet(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    if (argc < 1) return runtime.JS_NULL;

    const name_ptr = runtime.jsToCString(cx, argv[0]) orelse return runtime.JS_NULL;
    defer qjs.JS_FreeCString(cx, name_ptr);
    const name_slice = std.mem.span(name_ptr);

    var lower_buf: [256]u8 = undefined;
    if (name_slice.len >= lower_buf.len) return runtime.JS_NULL;
    for (name_slice, 0..) |ch, i| {
        lower_buf[i] = std.ascii.toLower(ch);
    }
    lower_buf[name_slice.len] = 0;
    const lower_z: [*:0]const u8 = lower_buf[0..name_slice.len :0];

    const raw_map = qjs.JS_GetPropertyStr(cx, this_val, "raw");
    defer qjs.JS_FreeValue(cx, raw_map);
    if (raw_map.tag != qjs.JS_TAG_OBJECT) return runtime.JS_NULL;

    const val = qjs.JS_GetPropertyStr(cx, raw_map, lower_z);
    if (val.tag == qjs.JS_TAG_UNDEFINED) {
        qjs.JS_FreeValue(cx, val);
        return runtime.JS_NULL;
    }
    return val;
}

fn jsHeadersHas(c: ?*qjs.JSContext, this_val: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;
    const val = jsHeadersGet(cx, this_val, argc, argv);
    const exists = val.tag != qjs.JS_TAG_NULL and val.tag != qjs.JS_TAG_UNDEFINED;
    qjs.JS_FreeValue(cx, val);
    return qjs.JS_NewBool(cx, exists);
}

fn buildJsResponse(cx: *qjs.JSContext, job: *FetchJob) qjs.JSValue {
    const resp_obj = qjs.JS_NewObject(cx);
    const status = job.response.status;
    const is_ok = status >= 200 and status <= 299;

    _ = qjs.JS_SetPropertyStr(cx, resp_obj, "status", qjs.JS_NewInt32(cx, status));
    _ = qjs.JS_SetPropertyStr(cx, resp_obj, "ok", qjs.JS_NewBool(cx, is_ok));
    _ = qjs.JS_SetPropertyStr(
        cx,
        resp_obj,
        "statusText",
        qjs.JS_NewStringLen(cx, job.response.status_text.ptr, job.response.status_text.len),
    );
    _ = qjs.JS_SetPropertyStr(cx, resp_obj, "url", qjs.JS_NewStringLen(cx, job.url.ptr, job.url.len));

    // Susun object headers + helper `.get()` & `.has()`
    const headers_obj = qjs.JS_NewObject(cx);
    const raw_headers_obj = qjs.JS_NewObject(cx);
    var lower_buf: [256]u8 = undefined;

    for (job.response.headers) |hdr| {
        if (hdr.name.len < lower_buf.len) {
            for (hdr.name, 0..) |ch, i| {
                lower_buf[i] = std.ascii.toLower(ch);
            }
            lower_buf[hdr.name.len] = 0;
            const key_z: [*:0]const u8 = lower_buf[0..hdr.name.len :0];
            _ = qjs.JS_SetPropertyStr(
                cx,
                raw_headers_obj,
                key_z,
                qjs.JS_NewStringLen(cx, hdr.value.ptr, hdr.value.len),
            );
        }
    }
    _ = qjs.JS_SetPropertyStr(cx, headers_obj, "raw", raw_headers_obj);
    _ = qjs.JS_SetPropertyStr(cx, headers_obj, "get", runtime.jsNewCFunction(cx, jsHeadersGet, "get", 1));
    _ = qjs.JS_SetPropertyStr(cx, headers_obj, "has", runtime.jsNewCFunction(cx, jsHeadersHas, "has", 1));
    _ = qjs.JS_SetPropertyStr(cx, resp_obj, "headers", headers_obj);

    // Simpan salinan body + null terminator agar aman untuk `JS_ParseJSON` dan dikelola GC QuickJS
    const body_len = job.response.body.len;
    if (allocator.alloc(u8, body_len + 1)) |z_buf| {
        defer allocator.free(z_buf);
        if (body_len > 0) {
            @memcpy(z_buf[0..body_len], job.response.body);
        }
        z_buf[body_len] = 0;
        _ = qjs.JS_SetPropertyStr(
            cx,
            resp_obj,
            "__rawBytes",
            qjs.JS_NewArrayBufferCopy(cx, z_buf.ptr, z_buf.len),
        );
    } else |_| {
        var empty_z = [_]u8{0};
        _ = qjs.JS_SetPropertyStr(
            cx,
            resp_obj,
            "__rawBytes",
            qjs.JS_NewArrayBufferCopy(cx, &empty_z, 1),
        );
    }
    _ = qjs.JS_SetPropertyStr(cx, resp_obj, "__rawLen", qjs.JS_NewInt64(cx, @intCast(body_len)));

    _ = qjs.JS_SetPropertyStr(cx, resp_obj, "text", runtime.jsNewCFunction(cx, jsResponseText, "text", 0));
    _ = qjs.JS_SetPropertyStr(cx, resp_obj, "json", runtime.jsNewCFunction(cx, jsResponseJson, "json", 0));
    _ = qjs.JS_SetPropertyStr(cx, resp_obj, "arrayBuffer", runtime.jsNewCFunction(cx, jsResponseArrayBuffer, "arrayBuffer", 0));

    return resp_obj;
}

fn fetchComplete(cx: *qjs.JSContext, payload: *anyopaque) void {
    const job: *FetchJob = @ptrCast(@alignCast(payload));
    defer job.destroy(cx);

    if (job.response.error_message) |err_msg| {
        const err_obj = qjs.JS_NewError(cx);
        _ = qjs.JS_SetPropertyStr(cx, err_obj, "message", qjs.JS_NewStringLen(cx, err_msg.ptr, err_msg.len));

        var argv = [_]qjs.JSValue{err_obj};
        const call_res = qjs.JS_Call(cx, job.reject_fn, runtime.JS_UNDEFINED, 1, &argv);
        if (runtime.jsIsException(call_res)) {
            runtime.handleException(cx, "<fetch-reject>");
        }
        qjs.JS_FreeValue(cx, call_res);
        qjs.JS_FreeValue(cx, err_obj);
        return;
    }

    const resp_obj = buildJsResponse(cx, job);
    var argv = [_]qjs.JSValue{resp_obj};
    const call_res = qjs.JS_Call(cx, job.resolve_fn, runtime.JS_UNDEFINED, 1, &argv);
    if (runtime.jsIsException(call_res)) {
        runtime.handleException(cx, "<fetch-resolve>");
    }
    qjs.JS_FreeValue(cx, call_res);
    qjs.JS_FreeValue(cx, resp_obj);
}

fn extractHeadersFromObject(cx: *qjs.JSContext, obj: qjs.JSValue) ![]std.http.Header {
    var list: std.ArrayList(std.http.Header) = .empty;
    errdefer {
        for (list.items) |h| {
            allocator.free(h.name);
            allocator.free(h.value);
        }
        list.deinit(allocator);
    }

    var ptab: [*c]qjs.JSPropertyEnum = null;
    var plen: u32 = 0;
    const flags = qjs.JS_GPN_STRING_MASK | qjs.JS_GPN_ENUM_ONLY;
    if (qjs.JS_GetOwnPropertyNames(cx, &ptab, &plen, obj, flags) < 0) {
        return try list.toOwnedSlice(allocator);
    }
    defer {
        for (0..plen) |i| {
            qjs.JS_FreeAtom(cx, ptab[i].atom);
        }
        qjs.js_free(cx, ptab);
    }

    for (0..plen) |i| {
        const atom = ptab[i].atom;
        const key_ptr = qjs.JS_AtomToCString(cx, atom) orelse continue;
        defer qjs.JS_FreeCString(cx, key_ptr);

        const val = qjs.JS_GetProperty(cx, obj, atom);
        defer qjs.JS_FreeValue(cx, val);
        if (val.tag == qjs.JS_TAG_UNDEFINED or val.tag == qjs.JS_TAG_NULL) continue;

        const val_ptr = runtime.jsToCString(cx, val) orelse continue;
        defer qjs.JS_FreeCString(cx, val_ptr);

        const name_dup = try allocator.dupe(u8, std.mem.span(key_ptr));
        errdefer allocator.free(name_dup);
        const val_dup = try allocator.dupe(u8, std.mem.span(val_ptr));
        errdefer allocator.free(val_dup);

        try list.append(allocator, .{
            .name = name_dup,
            .value = val_dup,
        });
    }

    return try list.toOwnedSlice(allocator);
}

fn extractBodyBytes(cx: *qjs.JSContext, body_val: qjs.JSValue) !?[]u8 {
    if (body_val.tag == qjs.JS_TAG_UNDEFINED or body_val.tag == qjs.JS_TAG_NULL) {
        return null;
    }

    // 1. Cek jika body berupa ArrayBuffer
    var ab_len: usize = 0;
    if (qjs.JS_GetArrayBuffer(cx, &ab_len, body_val)) |ab_ptr| {
        const bytes: [*]const u8 = @ptrCast(ab_ptr);
        return try allocator.dupe(u8, bytes[0..ab_len]);
    }

    // 2. Cek jika body berupa TypedArray (mis. Uint8Array)
    var byte_offset: usize = 0;
    var byte_len: usize = 0;
    var bytes_per_el: usize = 0;
    const view_ab = qjs.JS_GetTypedArrayBuffer(cx, body_val, &byte_offset, &byte_len, &bytes_per_el);
    if (!runtime.jsIsException(view_ab)) {
        defer qjs.JS_FreeValue(cx, view_ab);
        var backing_len: usize = 0;
        if (qjs.JS_GetArrayBuffer(cx, &backing_len, view_ab)) |ab_ptr| {
            const bytes: [*]const u8 = @ptrCast(ab_ptr);
            return try allocator.dupe(u8, bytes[byte_offset .. byte_offset + byte_len]);
        }
    } else {
        // Bersihkan exception internal JS_GetTypedArrayBuffer saat body bukan TypedArray
        const ignored = qjs.JS_GetException(cx);
        qjs.JS_FreeValue(cx, ignored);
    }

    // 3. Fallback konversi ke String (UTF-8)
    const str_ptr = runtime.jsToCString(cx, body_val) orelse return null;
    defer qjs.JS_FreeCString(cx, str_ptr);
    return try allocator.dupe(u8, std.mem.span(str_ptr));
}

const FetchParseError = error{
    MissingUrl,
    InvalidUrl,
    InvalidHeaders,
    InvalidBody,
    OutOfMemory,
};

fn fetchErrorMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.MissingUrl => "fetch() membutuhkan URL",
        error.InvalidUrl => "URL tidak valid",
        error.InvalidHeaders => "Gagal membaca headers",
        error.InvalidBody => "Gagal membaca body",
        error.OutOfMemory => "OutOfMemory",
        else => "Gagal memproses fetch",
    };
}

/// Parsing berada di fungsi error-union agar `errdefer` benar-benar jalan.
/// Di jsFetch sebelumnya errdefer tidak pernah aktif karena fungsi
/// mengembalikan JSValue, bukan error union.
fn parseFetchOptions(cx: *qjs.JSContext, argc: c_int, argv: [*c]qjs.JSValue) !FetchOptions {
    if (argc < 1 or argv[0].tag == qjs.JS_TAG_UNDEFINED or argv[0].tag == qjs.JS_TAG_NULL) {
        return error.MissingUrl;
    }

    const url_ptr = runtime.jsToCString(cx, argv[0]) orelse return error.InvalidUrl;
    defer qjs.JS_FreeCString(cx, url_ptr);

    var opts = FetchOptions{};
    errdefer opts.deinit();

    opts.url = try allocator.dupe(u8, std.mem.span(url_ptr));
    opts.method = try allocator.dupe(u8, "GET");

    var method_ptr_opt: ?[*:0]const u8 = null;
    defer if (method_ptr_opt) |p| qjs.JS_FreeCString(cx, p);

    if (argc >= 2 and argv[1].tag == qjs.JS_TAG_OBJECT) {
        const js_opts = argv[1];

        const method_val = qjs.JS_GetPropertyStr(cx, js_opts, "method");
        defer qjs.JS_FreeValue(cx, method_val);
        if (method_val.tag != qjs.JS_TAG_UNDEFINED and method_val.tag != qjs.JS_TAG_NULL) {
            if (runtime.jsToCString(cx, method_val)) |mp| {
                method_ptr_opt = mp;
                const new_method = try allocator.dupe(u8, std.mem.span(mp));
                allocator.free(opts.method);
                opts.method = new_method;
            }
        }

        const headers_val = qjs.JS_GetPropertyStr(cx, js_opts, "headers");
        defer qjs.JS_FreeValue(cx, headers_val);
        if (headers_val.tag == qjs.JS_TAG_OBJECT) {
            opts.headers = extractHeadersFromObject(cx, headers_val) catch return error.InvalidHeaders;
        }

        const body_val = qjs.JS_GetPropertyStr(cx, js_opts, "body");
        defer qjs.JS_FreeValue(cx, body_val);
        opts.body = extractBodyBytes(cx, body_val) catch return error.InvalidBody;

        const max_val = qjs.JS_GetPropertyStr(cx, js_opts, "maxBytes");
        defer qjs.JS_FreeValue(cx, max_val);
        if (max_val.tag != qjs.JS_TAG_UNDEFINED and max_val.tag != qjs.JS_TAG_NULL) {
            var mb_i64: i64 = 0;
            if (qjs.JS_ToInt64(cx, &mb_i64, max_val) == 0 and mb_i64 > 0) {
                opts.max_response_bytes = @intCast(mb_i64);
            }
        }
    }

    return opts;
}

pub fn jsFetch(c: ?*qjs.JSContext, _: qjs.JSValue, argc: c_int, argv: [*c]qjs.JSValue) callconv(.c) qjs.JSValue {
    const cx = c orelse return runtime.JS_UNDEFINED;

    var opts = parseFetchOptions(cx, argc, argv) catch |err| {
        return makeRejectedErrorPromise(cx, fetchErrorMessage(err));
    };
    defer opts.deinit();

    var resolving_funcs: [2]qjs.JSValue = .{ runtime.JS_UNDEFINED, runtime.JS_UNDEFINED };
    const promise = qjs.JS_NewPromiseCapability(cx, &resolving_funcs);
    if (runtime.jsIsException(promise)) {
        return promise;
    }

    const job = allocator.create(FetchJob) catch {
        qjs.JS_FreeValue(cx, resolving_funcs[0]);
        qjs.JS_FreeValue(cx, resolving_funcs[1]);
        qjs.JS_FreeValue(cx, promise);
        return makeRejectedErrorPromise(cx, "OutOfMemory");
    };

    const owned = opts.disown();
    job.* = .{
        .url = owned.url,
        .method = owned.method,
        .headers = owned.headers,
        .body = owned.body,
        .max_response_bytes = owned.max_response_bytes,
        .resolve_fn = resolving_funcs[0],
        .reject_fn = resolving_funcs[1],
    };

    async_task.spawn(&fetch_vtable, job) catch {
        job.destroy(cx);
        qjs.JS_FreeValue(cx, promise);
        return makeRejectedErrorPromise(cx, "Gagal menjadwalkan async task");
    };

    return promise;
}
