const std = @import("std");
const qjs = @import("qjs");
const sdl = @import("sdl3");
const log = @import("logger.zig");

const allocator = std.heap.page_allocator;
const MAX_WORKERS = 8;

pub const VTable = struct {
    /// Dijalankan di background worker thread (DILARANG menyentuh QuickJS / UI!)
    work: *const fn (payload: *anyopaque) void,
    /// Dijalankan di main thread saat `poll(cx)` dipanggil setelah `work` selesai
    complete: *const fn (cx: *qjs.JSContext, payload: *anyopaque) void,
    /// Dijalankan di main thread jika task dibatalkan saat `shutdown(cx)`
    cancel: *const fn (cx: ?*qjs.JSContext, payload: *anyopaque) void,
};

const TaskNode = struct {
    vtable: *const VTable,
    payload: *anyopaque,
    next: ?*TaskNode = null,
};

var mutex: ?*sdl.SDL_Mutex = null;
var cond: ?*sdl.SDL_Condition = null;

var pending_head: ?*TaskNode = null;
var pending_tail: ?*TaskNode = null;

var completed_head: ?*TaskNode = null;
var completed_tail: ?*TaskNode = null;

var workers: [MAX_WORKERS]?std.Thread = @splat(null);
var worker_count: usize = 0;
var initialized: bool = false;
var shutting_down: bool = false;

fn wakeMainLoop() void {
    var ev: sdl.SDL_Event = std.mem.zeroes(sdl.SDL_Event);
    ev.type = sdl.SDL_EVENT_USER;
    _ = sdl.SDL_PushEvent(&ev);
}

fn pushPending(node: *TaskNode) void {
    node.next = null;
    if (pending_tail) |tail| {
        tail.next = node;
    } else {
        pending_head = node;
    }
    pending_tail = node;
}

fn popPendingLocked() ?*TaskNode {
    const node = pending_head orelse return null;
    pending_head = node.next;
    if (pending_head == null) {
        pending_tail = null;
    }
    node.next = null;
    return node;
}

fn pushCompleted(node: *TaskNode) void {
    node.next = null;
    const mtx = mutex orelse return;
    sdl.SDL_LockMutex(mtx);
    if (completed_tail) |tail| {
        tail.next = node;
    } else {
        completed_head = node;
    }
    completed_tail = node;
    sdl.SDL_UnlockMutex(mtx);

    wakeMainLoop();
}

fn workerLoop() void {
    const mtx = mutex orelse return;
    const cnd = cond orelse return;

    while (true) {
        sdl.SDL_LockMutex(mtx);
        while (pending_head == null and !shutting_down) {
            sdl.SDL_WaitCondition(cnd, mtx);
        }

        if (shutting_down) {
            sdl.SDL_UnlockMutex(mtx);
            return;
        }

        const task = popPendingLocked();
        sdl.SDL_UnlockMutex(mtx);

        if (task) |node| {
            node.vtable.work(node.payload);
            pushCompleted(node);
        }
    }
}

/// Inisialisasi worker pool (`requested_threads == 0` memilih 2..4 worker otomatis)
pub fn init(requested_threads: usize) !void {
    if (initialized) return;

    const mtx = sdl.SDL_CreateMutex() orelse return error.MutexInitFailed;
    errdefer sdl.SDL_DestroyMutex(mtx);

    const cnd = sdl.SDL_CreateCondition() orelse return error.ConditionInitFailed;
    errdefer sdl.SDL_DestroyCondition(cnd);

    mutex = mtx;
    cond = cnd;

    const target_count: usize = if (requested_threads > 0)
        @min(requested_threads, MAX_WORKERS)
    else blk: {
        const cpu_count = std.Thread.getCpuCount() catch 2;
        break :blk std.math.clamp(cpu_count, 2, 4);
    };

    shutting_down = false;
    worker_count = 0;

    for (0..target_count) |i| {
        workers[i] = std.Thread.spawn(.{}, workerLoop, .{}) catch |err| {
            if (i == 0) {
                mutex = null;
                cond = null;
                return err;
            }
            log.warnParts("AsyncTask", .{ "Sebagian worker gagal dibuat: ", @errorName(err) });
            break;
        };
        worker_count += 1;
    }

    initialized = true;
    log.infoParts("AsyncTask", .{ "Worker pool siap (", worker_count, " thread)" });
}

/// Jadwalkan tugas baru ke antrean background thread
pub fn spawn(vtable: *const VTable, payload: *anyopaque) !void {
    if (!initialized) {
        try init(0);
    }

    const mtx = mutex orelse return error.NotInitialized;
    const cnd = cond orelse return error.NotInitialized;

    const node = try allocator.create(TaskNode);
    node.* = .{
        .vtable = vtable,
        .payload = payload,
        .next = null,
    };

    sdl.SDL_LockMutex(mtx);
    if (shutting_down) {
        sdl.SDL_UnlockMutex(mtx);
        allocator.destroy(node);
        return error.ShuttingDown;
    }
    pushPending(node);
    sdl.SDL_SignalCondition(cnd);
    sdl.SDL_UnlockMutex(mtx);
}

/// Dipanggil dari main thread (`runtime.tick`) untuk mengeksekusi callback hasil task
pub fn poll(cx: *qjs.JSContext) usize {
    const mtx = mutex orelse return 0;

    sdl.SDL_LockMutex(mtx);
    var batch = completed_head;
    completed_head = null;
    completed_tail = null;
    sdl.SDL_UnlockMutex(mtx);

    var processed: usize = 0;
    while (batch) |node| {
        const next = node.next;
        node.vtable.complete(cx, node.payload);
        allocator.destroy(node);
        batch = next;
        processed += 1;
    }
    return processed;
}

/// Hentikan seluruh worker dan bersihkan sisa task sebelum `JS_FreeContext`
pub fn shutdown(cx: ?*qjs.JSContext) void {
    if (!initialized) return;

    const mtx = mutex orelse return;
    const cnd = cond orelse return;

    sdl.SDL_LockMutex(mtx);
    shutting_down = true;
    sdl.SDL_BroadcastCondition(cnd);
    sdl.SDL_UnlockMutex(mtx);

    for (0..worker_count) |i| {
        if (workers[i]) |t| {
            t.join();
            workers[i] = null;
        }
    }
    worker_count = 0;

    sdl.SDL_LockMutex(mtx);
    var rem_pending = pending_head;
    pending_head = null;
    pending_tail = null;

    var rem_completed = completed_head;
    completed_head = null;
    completed_tail = null;
    sdl.SDL_UnlockMutex(mtx);

    while (rem_pending) |node| {
        const next = node.next;
        node.vtable.cancel(cx, node.payload);
        allocator.destroy(node);
        rem_pending = next;
    }

    while (rem_completed) |node| {
        const next = node.next;
        node.vtable.cancel(cx, node.payload);
        allocator.destroy(node);
        rem_completed = next;
    }

    sdl.SDL_DestroyCondition(cnd);
    sdl.SDL_DestroyMutex(mtx);
    cond = null;
    mutex = null;

    initialized = false;
    shutting_down = false;
    log.info("AsyncTask", "Worker pool dihentikan");
}
