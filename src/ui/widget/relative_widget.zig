const std = @import("std");
const qjs = @import("qjs");
const window = @import("../../platform/window.zig");
const widget_pool = @import("widget_pool.zig");
const Rect = @import("widget.zig").Rect;
const Widget = @import("widget.zig").Widget;
const WidgetHandle = widget_pool.WidgetHandle;

const MAX_Z_SORT_STACK = 256;

pub const Relative = struct {
    children: std.ArrayList(WidgetHandle) = .empty,
    explicit_width: bool = false,
    explicit_height: bool = false,

    pub fn addChild(self: *Relative, allocator: std.mem.Allocator, child: WidgetHandle) !void {
        try self.children.append(allocator, child);
    }

    pub fn removeChild(self: *Relative, child: WidgetHandle) bool {
        for (self.children.items, 0..) |item, idx| {
            if (item.index == child.index and item.generation == child.generation) {
                _ = self.children.orderedRemove(idx);
                return true;
            }
        }
        return false;
    }

    pub fn clearChildren(self: *Relative, cx: ?*qjs.JSContext) void {
        for (self.children.items) |h| {
            if (widget_pool.get(h)) |child| child.parent_handle = null;
            widget_pool.destroyHandle(h, cx);
        }
        self.children.clearRetainingCapacity();
    }

    pub fn attachToScreen(self: *Relative, screen_idx: ?usize) void {
        for (self.children.items) |h| {
            if (widget_pool.get(h)) |child| {
                child.attachToScreen(screen_idx);
            }
        }
    }

    fn computeChildPlacement(
        child: *Widget,
        inner_w: f32,
        inner_h: f32,
        has_known_w: bool,
        has_known_h: bool,
    ) struct { rel_x: f32, rel_y: f32 } {
        if (has_known_w or has_known_h) {
            child.resolvePercentSize(
                if (has_known_w) inner_w else 0.0,
                if (has_known_h) inner_h else 0.0,
            );
        }

        const p = child.placement;
        const l_opt = if (has_known_w) p.resolveLeft(inner_w) else p.left;
        const r_opt = if (has_known_w) p.resolveRight(inner_w) else null;
        const t_opt = if (has_known_h) p.resolveTop(inner_h) else p.top;
        const b_opt = if (has_known_h) p.resolveBottom(inner_h) else null;

        // Jika left & right sama-sama ditentukan tanpa width eksplisit, rentangkan lebarnya
        if (has_known_w and l_opt != null and r_opt != null and !child.hasExplicitWidth()) {
            const stretched_w: i32 = @intFromFloat(@max(0.0, @round(inner_w - l_opt.? - r_opt.? - child.margin.horizontalTotal())));
            if (child.width != stretched_w) {
                child.width = stretched_w;
            }
        }

        // Jika top & bottom sama-sama ditentukan tanpa height eksplisit, rentangkan tingginya
        if (has_known_h and t_opt != null and b_opt != null and !child.hasExplicitHeight()) {
            const stretched_h: i32 = @intFromFloat(@max(0.0, @round(inner_h - t_opt.? - b_opt.? - child.margin.verticalTotal())));
            if (child.height != stretched_h) {
                child.height = stretched_h;
            }
        }

        if (child.asBehavior()) |b| {
            b.measure(child);
        }

        const cw: f32 = @floatFromInt(child.width);
        const ch: f32 = @floatFromInt(child.height);
        const outer_w = cw + child.margin.horizontalTotal();
        const outer_h = ch + child.margin.verticalTotal();

        const is_center_x = p.center_x or p.alignment == .top_center or p.alignment == .center or p.alignment == .bottom_center;
        const is_right_align = p.alignment == .top_right or p.alignment == .center_right or p.alignment == .bottom_right;

        const rel_x: f32 = if (l_opt) |l|
            l + child.margin.left
        else if (has_known_w and r_opt != null)
            inner_w - r_opt.? - child.margin.right - cw
        else if (has_known_w and is_center_x)
            (inner_w - outer_w) * 0.5 + child.margin.left
        else if (has_known_w and is_right_align)
            inner_w - outer_w + child.margin.left
        else
            child.margin.left;

        const is_center_y = p.center_y or p.alignment == .center_left or p.alignment == .center or p.alignment == .center_right;
        const is_bottom_align = p.alignment == .bottom_left or p.alignment == .bottom_center or p.alignment == .bottom_right;

        const rel_y: f32 = if (t_opt) |t|
            t + child.margin.top
        else if (has_known_h and b_opt != null)
            inner_h - b_opt.? - child.margin.bottom - ch
        else if (has_known_h and is_center_y)
            (inner_h - outer_h) * 0.5 + child.margin.top
        else if (has_known_h and is_bottom_align)
            inner_h - outer_h + child.margin.top
        else
            child.margin.top;

        return .{ .rel_x = rel_x, .rel_y = rel_y };
    }

    /// Hitung ukuran otomatis container jika width/height tidak diset eksplisit
    pub fn measureAndSyncOwner(self: *Relative, owner: *Widget) void {
        const has_known_w = self.explicit_width or owner.explicit_width;
        const has_known_h = self.explicit_height or owner.explicit_height;

        const known_inner_w: f32 = if (has_known_w)
            @max(0.0, @as(f32, @floatFromInt(owner.width)) - owner.padding.horizontalTotal())
        else
            0.0;
        const known_inner_h: f32 = if (has_known_h)
            @max(0.0, @as(f32, @floatFromInt(owner.height)) - owner.padding.verticalTotal())
        else
            0.0;

        var max_right: f32 = 0.0;
        var max_bottom: f32 = 0.0;

        for (self.children.items) |h| {
            const child = widget_pool.get(h) orelse continue;
            if (!child.visible) continue;

            const pos = computeChildPlacement(child, known_inner_w, known_inner_h, has_known_w, has_known_h);
            const right_edge = @max(0.0, pos.rel_x) + @as(f32, @floatFromInt(child.width)) + child.margin.right;
            const bottom_edge = @max(0.0, pos.rel_y) + @as(f32, @floatFromInt(child.height)) + child.margin.bottom;

            max_right = @max(max_right, right_edge);
            max_bottom = @max(max_bottom, bottom_edge);
        }

        if (!has_known_w) {
            owner.width = @intFromFloat(@ceil(@max(0.0, max_right + owner.padding.horizontalTotal())));
        }
        if (!has_known_h) {
            owner.height = @intFromFloat(@ceil(@max(0.0, max_bottom + owner.padding.verticalTotal())));
        }
    }

    pub fn layoutChildren(self: *Relative, owner: *Widget, wx: f32, wy: f32, allowed_clip: Rect, suppress_damage: bool) void {
        const inner_x = wx + owner.padding.left;
        const inner_y = wy + owner.padding.top;
        const inner_w = @max(0.0, @as(f32, @floatFromInt(owner.width)) - owner.padding.horizontalTotal());
        const inner_h = @max(0.0, @as(f32, @floatFromInt(owner.height)) - owner.padding.verticalTotal());

        const inner_clip = (Rect{
            .x = inner_x,
            .y = inner_y,
            .w = inner_w,
            .h = inner_h,
        }).intersect(allowed_clip);

        for (self.children.items) |h| {
            const child = widget_pool.get(h) orelse continue;
            if (!child.visible) continue;

            const pos = computeChildPlacement(child, inner_w, inner_h, true, true);
            child.can_opaque_fast_path = false;
            child.layout(inner_x + pos.rel_x, inner_y + pos.rel_y, inner_clip, suppress_damage);
        }
    }

    fn hasCustomZIndex(items: []const WidgetHandle) bool {
        if (items.len <= 1 or items.len > MAX_Z_SORT_STACK) return false;
        for (items) |h| {
            if (widget_pool.get(h)) |child| {
                if (child.placement.z_index != 0) return true;
            }
        }
        return false;
    }

    fn buildSortedIndices(items: []const WidgetHandle, buf: *[MAX_Z_SORT_STACK]usize) []usize {
        const count = @min(items.len, MAX_Z_SORT_STACK);
        for (0..count) |i| {
            buf[i] = i;
        }
        const slice = buf[0..count];
        // Insertion sort stabil berdasarkan (z_index, insertion_order)
        var i: usize = 1;
        while (i < slice.len) : (i += 1) {
            const key_idx = slice[i];
            const key_z: i32 = if (widget_pool.get(items[key_idx])) |w| w.placement.z_index else 0;
            var j = i;
            while (j > 0) {
                const prev_idx = slice[j - 1];
                const prev_z: i32 = if (widget_pool.get(items[prev_idx])) |w| w.placement.z_index else 0;
                if (prev_z <= key_z) break;
                slice[j] = prev_idx;
                j -= 1;
            }
            slice[j] = key_idx;
        }
        return slice;
    }

    pub fn update(self: *Relative, cx: *qjs.JSContext, dt_ms: f32) void {
        for (self.children.items) |h| {
            if (widget_pool.get(h)) |child| {
                child.update(cx, dt_ms);
            }
        }
    }

    pub fn handleEvent(self: *Relative, _: *Widget, cx: *qjs.JSContext, ev: window.AppEvent) bool {
        const items = self.children.items;
        if (items.len == 0) return false;

        if (hasCustomZIndex(items)) {
            var order_buf: [MAX_Z_SORT_STACK]usize = undefined;
            const sorted = buildSortedIndices(items, &order_buf);
            var i = sorted.len;
            while (i > 0) {
                i -= 1;
                if (widget_pool.get(items[sorted[i]])) |child| {
                    if (child.handleEvent(cx, ev)) return true;
                }
            }
            return false;
        }

        var i = items.len;
        while (i > 0) {
            i -= 1;
            if (widget_pool.get(items[i])) |child| {
                if (child.handleEvent(cx, ev)) return true;
            }
        }
        return false;
    }

    pub fn renderClipped(self: *Relative, clip: Rect) void {
        const items = self.children.items;
        if (items.len == 0) return;

        if (hasCustomZIndex(items)) {
            var order_buf: [MAX_Z_SORT_STACK]usize = undefined;
            const sorted = buildSortedIndices(items, &order_buf);
            for (sorted) |idx| {
                if (widget_pool.get(items[idx])) |child| {
                    child.renderClipped(clip);
                }
            }
            return;
        }

        for (items) |h| {
            if (widget_pool.get(h)) |child| {
                child.renderClipped(clip);
            }
        }
    }

    pub fn deinit(self: *Relative, allocator: std.mem.Allocator, cx: ?*qjs.JSContext) void {
        for (self.children.items) |h| {
            widget_pool.destroyHandle(h, cx);
        }
        self.children.deinit(allocator);
    }
};
