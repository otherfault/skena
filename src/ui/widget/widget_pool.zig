const std = @import("std");
const qjs = @import("qjs");
const Widget = @import("widget.zig").Widget;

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

    if (slot.widget) |w| {
        w.deinitChildrenAndCallbacks(allocator, cx);
        allocator.destroy(w);
    }

    slot.in_use = false;
    slot.widget = null;
    slot.generation +%= 1;
    if (slot.generation == 0) slot.generation = 1;
}

pub fn destroyAll(cx: ?*qjs.JSContext) void {
    for (&slots) |*slot| {
        if (slot.in_use) {
            if (slot.widget) |w| {
                w.deinitChildrenAndCallbacks(allocator, cx);
                allocator.destroy(w);
            }
            slot.in_use = false;
            slot.widget = null;
            slot.generation +%= 1;
            if (slot.generation == 0) slot.generation = 1;
        }
    }
}
