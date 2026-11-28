const std = @import("std");
const qjs = @import("qjs");
const Widget = @import("widget.zig").Widget;
const input_widget = @import("input_widget.zig");

const MAX_WIDGETS = 4096;
const allocator = std.heap.page_allocator;

pub const WidgetHandle = struct {
    index: u32,
    generation: u32,
};

const Slot = struct {
    in_use: bool = false,
    generation: u32 = 1,
    widget: ?*Widget = null,
};

var slots: [MAX_WIDGETS]Slot = @splat(.{});

/// Saat callback JS berjalan, widget boleh dihancurkan tetapi tidak boleh
/// benar-benar di-free sampai traversal selesai. Ini mencegah `self` dan
/// slice children menjadi dangling di dalam loop update/event.
var dispatch_depth: usize = 0;
var pending_destroy: [MAX_WIDGETS]WidgetHandle = undefined;
var pending_flags: [MAX_WIDGETS]bool = @splat(false);
var pending_count: usize = 0;

pub fn beginDispatch() void {
    dispatch_depth += 1;
}

pub fn endDispatch(cx: ?*qjs.JSContext) void {
    if (dispatch_depth == 0) return;
    dispatch_depth -= 1;
    if (dispatch_depth == 0) flushPending(cx);
}

fn enqueueDestroy(handle: WidgetHandle) void {
    if (handle.index >= MAX_WIDGETS or pending_flags[handle.index]) return;
    if (pending_count >= pending_destroy.len) return;
    pending_destroy[pending_count] = handle;
    pending_flags[handle.index] = true;
    pending_count += 1;
}

fn flushPending(cx: ?*qjs.JSContext) void {
    var i: usize = 0;
    while (i < pending_count) : (i += 1) {
        const h = pending_destroy[i];
        pending_flags[h.index] = false;
        destroyNow(h, cx);
    }
    pending_count = 0;
}

pub fn create(initial: Widget) ?WidgetHandle {
    for (&slots, 0..) |*slot, idx| {
        if (!slot.in_use) {
            const ptr = allocator.create(Widget) catch return null;
            ptr.* = initial;
            ptr.handle = .{
                .index = @intCast(idx),
                .generation = slot.generation,
            };

            slot.in_use = true;
            slot.widget = ptr;
            return ptr.handle;
        }
    }
    return null;
}

pub fn get(handle: WidgetHandle) ?*Widget {
    if (handle.index >= MAX_WIDGETS) return null;
    const slot = &slots[handle.index];
    if (!slot.in_use or slot.generation != handle.generation) return null;
    return slot.widget;
}

pub fn destroyHandle(handle: WidgetHandle, cx: ?*qjs.JSContext) void {
    if (handle.index >= MAX_WIDGETS) return;
    const slot = &slots[handle.index];
    if (!slot.in_use or slot.generation != handle.generation) return;

    if (dispatch_depth > 0) {
        enqueueDestroy(handle);
        return;
    }
    destroyNow(handle, cx);
}

fn destroyNow(handle: WidgetHandle, cx: ?*qjs.JSContext) void {
    if (handle.index >= MAX_WIDGETS) return;
    const slot = &slots[handle.index];
    if (!slot.in_use or slot.generation != handle.generation) return;

    if (slot.widget) |w| {
        // Hentikan text input SDL sebelum callback Input di-free.
        input_widget.clearFocusForHandle(handle, cx);
        w.deinitChildrenAndCallbacks(allocator, cx);
        allocator.destroy(w);
    }

    pending_flags[handle.index] = false;
    slot.in_use = false;
    slot.widget = null;
    slot.generation +%= 1;
    if (slot.generation == 0) slot.generation = 1;
}

pub fn destroyAll(cx: ?*qjs.JSContext) void {
    for (&slots, 0..) |*slot, idx| {
        if (slot.in_use) {
            destroyNow(.{ .index = @intCast(idx), .generation = slot.generation }, cx);
        }
    }
    pending_count = 0;
    @memset(&pending_flags, false);
}
