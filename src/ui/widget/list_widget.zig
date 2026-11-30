const std = @import("std");
const qjs = @import("qjs");
const style = @import("../../graphics/style.zig");
const Canvas = @import("../../graphics/canvas.zig");
const window = @import("../../platform/window.zig");
const screen_manager = @import("../screen_manager.zig");
const popup = @import("../text_selection_popup.zig");
const widget_pool = @import("widget_pool.zig");
const Rect = @import("widget.zig").Rect;
const Widget = @import("widget.zig").Widget;
const WidgetHandle = widget_pool.WidgetHandle;

pub const Direction = enum {
    vertical,
    horizontal,
};

pub const AlignItems = enum {
    start,
    center,
    end,
    stretch,
};

pub const JustifyContent = enum {
    start,
    center,
    end,
    space_between,
    space_around,
    space_evenly,
};

pub const ScrollbarVisibility = enum {
    auto,
    always,
    never,
};

pub const ScrollbarConfig = struct {
    mode: ScrollbarVisibility = .auto,
    thickness: f32 = 6.0,
    min_length: f32 = 24.0,
    margin: f32 = 3.0,
    radius: f32 = 3.0,
    color: style.Color = .{ .r = 255, .g = 255, .b = 255, .a = 110 },
    active_color: style.Color = .{ .r = 255, .g = 255, .b = 255, .a = 195 },
    track_color: style.Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 },
    interactive: bool = true,
    hide_delay_ms: f32 = 850.0,
};

const IndexRange = struct {
    start: usize,
    end: usize,
};

const DRAG_THRESHOLD_PX: f32 = 5.0;
const MAX_INERTIA_VELOCITY: f32 = 4500.0;
const MIN_INERTIA_LAUNCH_VELOCITY: f32 = 35.0;
const SCROLLBAR_FADE_DURATION_MS: f32 = 240.0;

pub const List = struct {
    owner_handle: ?WidgetHandle = null,
    children: std.ArrayList(WidgetHandle) = .empty,
    gap: i32 = 0,
    direction: Direction = .vertical,
    align_items: AlignItems = .start,
    justify_content: JustifyContent = .start,

    explicit_width: bool = false,
    explicit_height: bool = false,

    scrollable: bool = true,
    scroll_offset: f32 = 0.0,
    content_size: f32 = 0.0,
    wheel_speed: f32 = 40.0,
    scroll_dirty: bool = false,
    viewport_rect: Rect = .{},

    // Konfigurasi & state inertia (momentum scrolling)
    inertia_enabled: bool = true,
    inertia_friction: f32 = 5.2,
    velocity: f32 = 0.0,
    drag_accum_delta: f32 = 0.0,
    drag_idle_ms: f32 = 0.0,

    // Konfigurasi & state scrollbar
    scrollbar: ScrollbarConfig = .{},
    scrollbar_alpha: f32 = 0.0,
    scrollbar_hide_timer_ms: f32 = 0.0,
    is_dragging_scrollbar: bool = false,
    scrollbar_drag_start_pos: f32 = 0.0,
    scrollbar_drag_start_scroll: f32 = 0.0,

    // State interaksi drag konten (touch & pointer)
    is_dragging: bool = false,
    drag_moved: bool = false,
    drag_pointer_mode: bool = false,
    drag_start_pos: f32 = 0.0,
    drag_last_pos: f32 = 0.0,
    active_finger_id: u64 = 0,

    pub fn addChild(self: *List, allocator: std.mem.Allocator, child: WidgetHandle) !void {
        try self.children.append(allocator, child);
    }

    pub fn removeChild(self: *List, child: WidgetHandle) bool {
        for (self.children.items, 0..) |item, idx| {
            if (item.index == child.index and item.generation == child.generation) {
                _ = self.children.orderedRemove(idx);
                return true;
            }
        }
        return false;
    }

    pub fn attachToScreen(self: *List, screen_idx: ?usize) void {
        for (self.children.items) |h| {
            if (widget_pool.get(h)) |child| {
                child.attachToScreen(screen_idx);
            }
        }
    }

    fn viewportMainSize(self: *const List) f32 {
        return if (self.direction == .vertical) self.viewport_rect.h else self.viewport_rect.w;
    }

    fn maxScrollOffset(self: *const List) f32 {
        return @max(0.0, self.content_size - self.viewportMainSize());
    }

    fn isScrollbarNeeded(self: *const List) bool {
        if (!self.scrollable or self.scrollbar.mode == .never) return false;
        const main_vp = self.viewportMainSize();
        return main_vp > 0.0 and self.content_size > main_vp + 0.5;
    }

    pub fn wakeScrollbar(self: *List) void {
        if (self.scrollbar.mode == .never) {
            self.scrollbar_alpha = 0.0;
            return;
        }
        self.scrollbar_alpha = 1.0;
        self.scrollbar_hide_timer_ms = self.scrollbar.hide_delay_ms;
    }

    fn computeScrollbarRects(self: *const List) ?struct { track: Rect, thumb: Rect, travel: f32 } {
        if (!self.isScrollbarNeeded()) return null;

        const vp = self.viewport_rect;
        const main_vp = self.viewportMainSize();
        const m = self.scrollbar.margin;
        const thick = @max(2.0, self.scrollbar.thickness);

        const track_len = @max(0.0, main_vp - m * 2.0);
        if (track_len <= 1.0) return null;

        const view_ratio = std.math.clamp(main_vp / self.content_size, 0.0, 1.0);
        const min_len = @min(self.scrollbar.min_length, track_len);
        const thumb_len = std.math.clamp(track_len * view_ratio, min_len, track_len);

        const max_scroll = @max(1.0, self.maxScrollOffset());
        const scroll_ratio = std.math.clamp(self.scroll_offset / max_scroll, 0.0, 1.0);
        const travel = @max(0.0, track_len - thumb_len);
        const thumb_pos = m + travel * scroll_ratio;

        if (self.direction == .vertical) {
            const tx = @max(vp.x, vp.x + vp.w - thick - m);
            return .{
                .track = .{ .x = tx, .y = vp.y + m, .w = thick, .h = track_len },
                .thumb = .{ .x = tx, .y = vp.y + thumb_pos, .w = thick, .h = thumb_len },
                .travel = travel,
            };
        } else {
            const ty = @max(vp.y, vp.y + vp.h - thick - m);
            return .{
                .track = .{ .x = vp.x + m, .y = ty, .w = track_len, .h = thick },
                .thumb = .{ .x = vp.x + thumb_pos, .y = ty, .w = thumb_len, .h = thick },
                .travel = travel,
            };
        }
    }

    fn markScrollbarDamage(self: *const List, owner: *Widget) void {
        if (!owner.visible) return;
        owner.paint_dirty = true;
        if (owner.owner_screen_idx) |scr_idx| {
            if (self.computeScrollbarRects()) |sb| {
                const dmg = sb.track.outset(1.5).snapToPixels();
                if (!dmg.isEmpty()) {
                    screen_manager.addDamageRect(scr_idx, dmg);
                }
            }
        }
    }

    pub fn scrollTo(self: *List, owner: *Widget, offset: f32) bool {
        if (!self.scrollable) return false;
        const target = if (owner.layout_dirty)
            @max(0.0, offset)
        else blk: {
            const inner_viewport: f32 = if (self.direction == .vertical)
                @max(0.0, @as(f32, @floatFromInt(owner.height)) - owner.padding.verticalTotal())
            else
                @max(0.0, @as(f32, @floatFromInt(owner.width)) - owner.padding.horizontalTotal());
            const max_scroll = @max(0.0, self.content_size - inner_viewport);
            break :blk std.math.clamp(offset, 0.0, max_scroll);
        };

        self.wakeScrollbar();

        if (@abs(target - self.scroll_offset) < 0.01) {
            self.markScrollbarDamage(owner);
            return false;
        }

        self.scroll_offset = target;
        self.scroll_dirty = true;
        owner.markLayoutDirty();
        return true;
    }

    pub fn scrollBy(self: *List, owner: *Widget, delta: f32) bool {
        return self.scrollTo(owner, self.scroll_offset + delta);
    }

    /// Hitung total ukuran konten (termasuk margin anak & padding List)
    pub fn measureAndSyncOwner(self: *List, owner: *Widget) void {
        self.owner_handle = owner.handle;

        const gap_f: f32 = @floatFromInt(self.gap);
        var children_w: f32 = 0.0;
        var children_h: f32 = 0.0;
        var valid_count: usize = 0;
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

        for (self.children.items) |h| {
            const child = widget_pool.get(h) orelse continue;
            if (!child.visible) continue;

            if (has_known_w or has_known_h) {
                child.resolvePercentSize(
                    if (has_known_w) known_inner_w else 0.0,
                    if (has_known_h) known_inner_h else 0.0,
                );
            }

            if (child.asBehavior()) |b| {
                b.measure(child);
            }

            const outer_w = @as(f32, @floatFromInt(child.width)) + child.margin.horizontalTotal();
            const outer_h = @as(f32, @floatFromInt(child.height)) + child.margin.verticalTotal();

            if (self.direction == .vertical) {
                if (valid_count > 0) children_h += gap_f;
                children_h += outer_h;
                children_w = @max(children_w, outer_w);
            } else {
                if (valid_count > 0) children_w += gap_f;
                children_w += outer_w;
                children_h = @max(children_h, outer_h);
            }
            valid_count += 1;
        }

        self.content_size = @max(0.0, if (self.direction == .vertical) children_h else children_w);

        const total_w = children_w + owner.padding.horizontalTotal();
        const total_h = children_h + owner.padding.verticalTotal();

        if (!self.explicit_width) {
            owner.width = @intFromFloat(@ceil(@max(0.0, total_w)));
        }
        if (!self.explicit_height) {
            owner.height = @intFromFloat(@ceil(@max(0.0, total_h)));
        }
    }

    pub fn layoutChildren(self: *List, owner: *Widget, wx: f32, wy: f32, allowed_clip: Rect, suppress_damage: bool) void {
        self.owner_handle = owner.handle;
        const gap_f: f32 = @floatFromInt(self.gap);

        const inner_x = wx + owner.padding.left;
        const inner_y = wy + owner.padding.top;
        const inner_w = @max(0.0, @as(f32, @floatFromInt(owner.width)) - owner.padding.horizontalTotal());
        const inner_h = @max(0.0, @as(f32, @floatFromInt(owner.height)) - owner.padding.verticalTotal());

        self.viewport_rect = .{
            .x = inner_x,
            .y = inner_y,
            .w = inner_w,
            .h = inner_h,
        };

        const inner_clip = self.viewport_rect.intersect(allowed_clip);

        // Hitung jumlah anak terlihat & total bentang pada sumbu utama
        var visible_count: usize = 0;
        var children_main_span: f32 = 0.0;
        for (self.children.items) |h| {
            const child = widget_pool.get(h) orelse continue;
            if (!child.visible) continue;

            child.resolvePercentSize(inner_w, inner_h);

            const outer_main = if (self.direction == .vertical)
                @as(f32, @floatFromInt(child.height)) + child.margin.verticalTotal()
            else
                @as(f32, @floatFromInt(child.width)) + child.margin.horizontalTotal();

            const prev_w = child.width;
            const prev_h = child.height;

            if (child.width != prev_w or child.height != prev_h) {
                if (child.asBehavior()) |b| {
                    b.measure(child);
                }
            }

            if (visible_count > 0) children_main_span += gap_f;
            children_main_span += outer_main;
            visible_count += 1;
        }
        self.content_size = @max(0.0, children_main_span);

        // Clamp scroll_offset
        const main_viewport = if (self.direction == .vertical) inner_h else inner_w;
        const max_scroll = if (self.scrollable) @max(0.0, self.content_size - main_viewport) else 0.0;
        const clamped_scroll = std.math.clamp(self.scroll_offset, 0.0, max_scroll);
        if (@abs(clamped_scroll - self.scroll_offset) >= 0.01) {
            self.scroll_offset = clamped_scroll;
            self.scroll_dirty = true;
        }

        // Sinkronkan visibilitas awal scrollbar
        if (self.isScrollbarNeeded()) {
            if (self.scrollbar.mode == .always) {
                self.scrollbar_alpha = 1.0;
            } else if (self.scrollbar.mode == .auto and self.scrollbar_alpha == 0.0 and self.scrollbar_hide_timer_ms == 0.0) {
                self.wakeScrollbar();
            }
        } else {
            self.scrollbar_alpha = 0.0;
            self.velocity = 0.0;
        }

        const child_suppress = suppress_damage or self.scroll_dirty;
        if (self.scroll_dirty and !suppress_damage and owner.visible) {
            if (owner.owner_screen_idx) |scr_idx| {
                const dmg = owner.damageBounds();
                if (!dmg.isEmpty()) {
                    screen_manager.addDamageRect(scr_idx, dmg);
                }
            }
        }
        self.scroll_dirty = false;

        // Hitung distribusi justify_content pada ruang tersisa
        const free_main = @max(0.0, main_viewport - self.content_size);
        var start_offset: f32 = 0.0;
        var extra_between: f32 = 0.0;

        if (visible_count > 0 and free_main > 0.0) {
            switch (self.justify_content) {
                .start => {},
                .center => start_offset = free_main * 0.5,
                .end => start_offset = free_main,
                .space_between => {
                    if (visible_count > 1) {
                        extra_between = free_main / @as(f32, @floatFromInt(visible_count - 1));
                    }
                },
                .space_around => {
                    const step = free_main / @as(f32, @floatFromInt(visible_count));
                    start_offset = step * 0.5;
                    extra_between = step;
                },
                .space_evenly => {
                    const step = free_main / @as(f32, @floatFromInt(visible_count + 1));
                    start_offset = step;
                    extra_between = step;
                },
            }
        }

        var cursor_main = start_offset - self.scroll_offset;
        var placed_idx: usize = 0;

        for (self.children.items) |h| {
            const child = widget_pool.get(h) orelse continue;
            if (!child.visible) continue;

            if (placed_idx > 0) {
                cursor_main += gap_f + extra_between;
            }

            if (self.direction == .vertical) {
                if (self.align_items == .stretch) {
                    const stretched_w: i32 = @intFromFloat(@max(0.0, @floor(inner_w - child.margin.horizontalTotal())));
                    if (child.width != stretched_w) {
                        child.width = stretched_w;
                    }
                }

                const outer_w = @as(f32, @floatFromInt(child.width)) + child.margin.horizontalTotal();
                const cross_offset: f32 = switch (self.align_items) {
                    .start, .stretch => 0.0,
                    .center => @max(0.0, (inner_w - outer_w) * 0.5),
                    .end => @max(0.0, inner_w - outer_w),
                };

                const cx = inner_x + cross_offset + child.margin.left;
                const cy = inner_y + cursor_main + child.margin.top;

                child.can_opaque_fast_path = (self.gap >= 0 and extra_between == 0.0);
                child.layout(cx, cy, inner_clip, child_suppress);

                cursor_main += @as(f32, @floatFromInt(child.height)) + child.margin.verticalTotal();
            } else {
                if (self.align_items == .stretch) {
                    const stretched_h: i32 = @intFromFloat(@max(0.0, @floor(inner_h - child.margin.verticalTotal())));
                    if (child.height != stretched_h) {
                        child.height = stretched_h;
                    }
                }

                const outer_h = @as(f32, @floatFromInt(child.height)) + child.margin.verticalTotal();
                const cross_offset: f32 = switch (self.align_items) {
                    .start, .stretch => 0.0,
                    .center => @max(0.0, (inner_h - outer_h) * 0.5),
                    .end => @max(0.0, inner_h - outer_h),
                };

                const cx = inner_x + cursor_main + child.margin.left;
                const cy = inner_y + cross_offset + child.margin.top;

                child.can_opaque_fast_path = (self.gap >= 0 and extra_between == 0.0);
                child.layout(cx, cy, inner_clip, child_suppress);

                cursor_main += @as(f32, @floatFromInt(child.width)) + child.margin.horizontalTotal();
            }

            placed_idx += 1;
        }
    }

    fn probeValidChild(items: []const WidgetHandle, from: usize, limit: usize) ?struct { idx: usize, widget: *Widget } {
        var i = from;
        while (i < limit) : (i += 1) {
            if (widget_pool.get(items[i])) |w| {
                if (w.visible) return .{ .idx = i, .widget = w };
            }
        }
        return null;
    }

    /// Mencari rentang [start, end) anak yang beririsan dengan `clip` dalam O(log N)
    fn findVisibleRange(self: *const List, clip: Rect) IndexRange {
        const items = self.children.items;
        if (items.len == 0 or clip.isEmpty()) {
            return .{ .start = 0, .end = 0 };
        }

        if (self.gap < 0) {
            return .{ .start = 0, .end = items.len };
        }

        const clip_min = if (self.direction == .vertical) clip.y else clip.x;
        const clip_max = if (self.direction == .vertical) clip.y + clip.h else clip.x + clip.w;

        var low: usize = 0;
        var high: usize = items.len;
        while (low < high) {
            const mid = low + (high - low) / 2;
            const found = probeValidChild(items, mid, high) orelse {
                high = mid;
                continue;
            };

            const child = found.widget;
            const child_end = if (self.direction == .vertical)
                child.y + @as(f32, @floatFromInt(child.height)) + child.margin.bottom
            else
                child.x + @as(f32, @floatFromInt(child.width)) + child.margin.right;

            if (child_end < clip_min) {
                low = found.idx + 1;
            } else {
                high = found.idx;
            }
        }
        const start_idx = low;

        low = start_idx;
        high = items.len;
        while (low < high) {
            const mid = low + (high - low) / 2;
            const found = probeValidChild(items, mid, high) orelse {
                high = mid;
                continue;
            };

            const child = found.widget;
            const child_start = if (self.direction == .vertical)
                child.y - child.margin.top
            else
                child.x - child.margin.left;

            if (child_start <= clip_max) {
                low = found.idx + 1;
            } else {
                high = found.idx;
            }
        }

        return .{ .start = start_idx, .end = low };
    }

    pub fn update(self: *List, cx: *qjs.JSContext, dt_ms: f32) void {
        for (self.children.items) |h| {
            if (widget_pool.get(h)) |child| {
                child.update(cx, dt_ms);
            }
        }

        const owner_h = self.owner_handle orelse return;
        const owner = widget_pool.get(owner_h) orelse return;

        // 1. Integrasi fisika inertia / momentum scrolling
        if (self.is_dragging) {
            if (@abs(self.drag_accum_delta) > 0.001) {
                const dt_sec = std.math.clamp(dt_ms / 1000.0, 0.004, 0.1);
                const inst_vel = std.math.clamp(self.drag_accum_delta / dt_sec, -MAX_INERTIA_VELOCITY, MAX_INERTIA_VELOCITY);
                self.velocity = self.velocity * 0.35 + inst_vel * 0.65;
                self.drag_accum_delta = 0.0;
                self.drag_idle_ms = 0.0;
            } else {
                self.drag_idle_ms += dt_ms;
                if (self.drag_idle_ms > 90.0) {
                    self.velocity = 0.0;
                }
            }

            // Pastikan timer diam tetap berjalan ~90ms hingga velocity nol sebelum masuk mode idle
            if (@abs(self.velocity) > 0.5 and owner.visible) {
                screen_manager.requestRender();
            }
        } else if (self.scrollable and self.inertia_enabled and !self.is_dragging_scrollbar) {
            if (@abs(self.velocity) > 0.5) {
                const dt_sec = std.math.clamp(dt_ms / 1000.0, 0.001, 0.05);
                const step_px = self.velocity * dt_sec;
                const friction = @max(0.5, self.inertia_friction);
                self.velocity *= @exp(-friction * dt_sec);

                const moved = self.scrollBy(owner, step_px);
                if (!moved or @abs(self.velocity) < 6.0) {
                    self.velocity = 0.0;
                }
            } else {
                self.velocity = 0.0;
            }
        }

        // 2. Animasi fade-out otomatis pada scrollbar mode "auto"
        if (self.isScrollbarNeeded()) {
            if (self.scrollbar.mode == .always) {
                if (self.scrollbar_alpha < 1.0) {
                    self.scrollbar_alpha = 1.0;
                    self.markScrollbarDamage(owner);
                }
            } else if (self.scrollbar.mode == .auto) {
                const is_active = self.is_dragging or self.is_dragging_scrollbar or @abs(self.velocity) > 0.5;
                if (is_active) {
                    if (self.scrollbar_alpha < 1.0) {
                        self.scrollbar_alpha = 1.0;
                        self.markScrollbarDamage(owner);
                    }
                    self.scrollbar_hide_timer_ms = self.scrollbar.hide_delay_ms;
                } else if (self.scrollbar_alpha > 0.0) {
                    if (self.scrollbar_hide_timer_ms > 0.0) {
                        self.scrollbar_hide_timer_ms = @max(0.0, self.scrollbar_hide_timer_ms - dt_ms);
                        // Minta render sampai timer habis agar countdown berlanjut di mode idle-GPU
                        if (owner.visible) {
                            screen_manager.requestRender();
                        }
                    } else {
                        const prev_alpha = self.scrollbar_alpha;
                        self.scrollbar_alpha = @max(0.0, self.scrollbar_alpha - (dt_ms / SCROLLBAR_FADE_DURATION_MS));
                        if (@abs(prev_alpha - self.scrollbar_alpha) > 0.001) {
                            self.markScrollbarDamage(owner);
                        }
                    }
                }
            }
        }
    }

    fn recordDragVelocity(self: *List, delta_px: f32) void {
        self.drag_accum_delta += delta_px;
        self.drag_idle_ms = 0.0;
    }

    fn finalizeDragInertia(self: *List) void {
        if (!self.inertia_enabled) {
            self.velocity = 0.0;
            self.drag_accum_delta = 0.0;
            return;
        }
        if (@abs(self.drag_accum_delta) > 0.001) {
            const inst_vel = std.math.clamp(self.drag_accum_delta / 0.016, -MAX_INERTIA_VELOCITY, MAX_INERTIA_VELOCITY);
            self.velocity = self.velocity * 0.35 + inst_vel * 0.65;
            self.drag_accum_delta = 0.0;
        }
        if (self.drag_idle_ms > 90.0 or @abs(self.velocity) < MIN_INERTIA_LAUNCH_VELOCITY) {
            self.velocity = 0.0;
        }
    }

    fn tryBeginScrollbarDrag(self: *List, owner: *Widget, px: f32, py: f32, is_pointer: bool, finger_id: u64) bool {
        if (!self.scrollbar.interactive or !self.isScrollbarNeeded()) return false;
        const sb = self.computeScrollbarRects() orelse return false;

        // Perluas area sentuh/klik scrollbar sedikit agar mudah dijangkau
        const hit_track = sb.track.outset(4.0);
        if (px < hit_track.x or px > hit_track.x + hit_track.w or
            py < hit_track.y or py > hit_track.y + hit_track.h)
        {
            return false;
        }

        self.velocity = 0.0;
        self.wakeScrollbar();
        self.is_dragging_scrollbar = true;
        self.drag_pointer_mode = is_pointer;
        self.active_finger_id = finger_id;

        const pos = if (self.direction == .vertical) py else px;
        const hit_thumb = sb.thumb.outset(4.0);
        const inside_thumb = px >= hit_thumb.x and px <= hit_thumb.x + hit_thumb.w and
            py >= hit_thumb.y and py <= hit_thumb.y + hit_thumb.h;

        if (!inside_thumb and sb.travel > 0.0) {
            // Klik pada track -> lompat langsung ke posisi tersebut
            const track_start = if (self.direction == .vertical) sb.track.y else sb.track.x;
            const thumb_len = if (self.direction == .vertical) sb.thumb.h else sb.thumb.w;
            const target_thumb = std.math.clamp(pos - track_start - thumb_len * 0.5, 0.0, sb.travel);
            const target_scroll = (target_thumb / sb.travel) * self.maxScrollOffset();
            _ = self.scrollTo(owner, target_scroll);
        }

        self.scrollbar_drag_start_pos = pos;
        self.scrollbar_drag_start_scroll = self.scroll_offset;
        self.markScrollbarDamage(owner);
        return true;
    }

    fn updateScrollbarDrag(self: *List, owner: *Widget, px: f32, py: f32) void {
        const sb = self.computeScrollbarRects() orelse return;
        if (sb.travel <= 0.0) return;

        const pos = if (self.direction == .vertical) py else px;
        const delta_thumb = pos - self.scrollbar_drag_start_pos;
        const delta_scroll = (delta_thumb / sb.travel) * self.maxScrollOffset();
        _ = self.scrollTo(owner, self.scrollbar_drag_start_scroll + delta_scroll);
    }

    fn dispatchToChildren(self: *List, cx: *qjs.JSContext, ev: window.AppEvent) bool {
        const items = self.children.items;
        if (items.len == 0) return false;

        const point_rect: ?Rect = switch (ev) {
            .PointerDown => |p| .{ .x = p.x, .y = p.y, .w = 1, .h = 1 },
            .PointerMove => |p| .{ .x = p.x, .y = p.y, .w = 1, .h = 1 },
            .PointerUp => |p| .{ .x = p.x, .y = p.y, .w = 1, .h = 1 },
            .TouchDown, .TouchMove, .TouchUp, .TouchCancel => |t| .{ .x = t.x, .y = t.y, .w = 1, .h = 1 },
            else => null,
        };

        const range = if (point_rect) |pr|
            self.findVisibleRange(pr)
        else
            IndexRange{ .start = 0, .end = items.len };

        var i = range.end;
        while (i > range.start) {
            i -= 1;
            if (widget_pool.get(items[i])) |child| {
                if (child.handleEvent(cx, ev)) return true;
            }
        }
        return false;
    }

    pub fn handleEvent(self: *List, owner: *Widget, cx: *qjs.JSContext, ev: window.AppEvent) bool {
        if (@hasField(window.AppEvent, "MouseWheel")) {
            if (ev == .MouseWheel) {
                const w = ev.MouseWheel;
                if (self.scrollable and self.maxScrollOffset() > 0.5 and owner.contains(w.x, w.y)) {
                    if (self.dispatchToChildren(cx, ev)) return true;
                    const delta = if (self.direction == .vertical)
                        -w.dy * self.wheel_speed
                    else
                        -(if (w.dx != 0.0) w.dx else w.dy) * self.wheel_speed;

                    if (self.inertia_enabled) {
                        self.velocity = std.math.clamp(self.velocity + delta * 4.5, -MAX_INERTIA_VELOCITY, MAX_INERTIA_VELOCITY);
                    }
                    _ = self.scrollBy(owner, delta);
                    return true;
                }
            }
        }

        switch (ev) {
            .TouchDown => |t| {
                const fid: u64 = @bitCast(t.finger_id);
                // Jangan ambil alih geseran jika List sebenarnya tidak bisa
                // scroll: kalau tidak, anak seperti Input multiline tidak
                // pernah menerima TouchMove dan malah memicu long-press.
                if (self.scrollable and self.maxScrollOffset() > 0.5 and
                    owner.contains(t.x, t.y) and !self.is_dragging and !self.is_dragging_scrollbar)
                {
                    if (self.tryBeginScrollbarDrag(owner, t.x, t.y, false, fid)) {
                        return true;
                    }

                    const pos = if (self.direction == .vertical) t.y else t.x;
                    self.velocity = 0.0;
                    self.is_dragging = true;
                    self.drag_moved = false;
                    self.drag_pointer_mode = false;
                    self.drag_start_pos = pos;
                    self.drag_last_pos = pos;
                    self.drag_accum_delta = 0.0;
                    self.drag_idle_ms = 0.0;
                    self.active_finger_id = fid;
                }
                return self.dispatchToChildren(cx, ev);
            },
            .TouchMove => |t| {
                const fid: u64 = @bitCast(t.finger_id);
                // Anak yang sedang mengatur seleksi teks (atau handle/popup)
                // lebih prioritas daripada scroll List.
                if (popup.ownsTouch(fid)) {
                    if (fid == self.active_finger_id and self.is_dragging) {
                        self.is_dragging = false;
                        self.drag_moved = false;
                    }
                    return self.dispatchToChildren(cx, ev);
                }
                if (self.is_dragging_scrollbar and !self.drag_pointer_mode and fid == self.active_finger_id) {
                    self.updateScrollbarDrag(owner, t.x, t.y);
                    return true;
                }
                if (self.is_dragging and !self.drag_pointer_mode and fid == self.active_finger_id) {
                    const pos = if (self.direction == .vertical) t.y else t.x;
                    if (!self.drag_moved and @abs(pos - self.drag_start_pos) >= DRAG_THRESHOLD_PX) {
                        self.drag_moved = true;
                    }
                    if (self.drag_moved) {
                        const delta = self.drag_last_pos - pos;
                        self.drag_last_pos = pos;
                        // Jika List sudah di batas (atau tidak punya konten
                        // lebih panjang), beri kesempatan child yang bisa
                        // scroll, misalnya Input multiline.
                        if (self.scrollBy(owner, delta)) {
                            self.recordDragVelocity(delta);
                            return true;
                        }
                    }
                }
                if (self.dispatchToChildren(cx, ev)) {
                    // Jika nested child List mengambil alih geseran, batalkan drag pada outer List
                    if (!self.drag_moved) self.is_dragging = false;
                    return true;
                }
                return false;
            },
            .TouchUp, .TouchCancel => |t| {
                const fid: u64 = @bitCast(t.finger_id);
                if (popup.ownsTouch(fid)) {
                    if (fid == self.active_finger_id and self.is_dragging) {
                        self.is_dragging = false;
                        self.drag_moved = false;
                    }
                    return self.dispatchToChildren(cx, ev);
                }
                if (self.is_dragging_scrollbar and !self.drag_pointer_mode and fid == self.active_finger_id) {
                    self.is_dragging_scrollbar = false;
                    self.markScrollbarDamage(owner);
                    return true;
                }
                if (self.is_dragging and !self.drag_pointer_mode and fid == self.active_finger_id) {
                    const was_scroll = self.drag_moved;
                    self.is_dragging = false;
                    self.drag_moved = false;
                    if (was_scroll) {
                        self.finalizeDragInertia();
                        return true;
                    }
                }
                return self.dispatchToChildren(cx, ev);
            },

            .PointerDown => |p| {
                if (self.scrollable and p.button <= 1 and owner.contains(p.x, p.y)) {
                    if (self.tryBeginScrollbarDrag(owner, p.x, p.y, true, 0)) {
                        return true;
                    }

                    const pos = if (self.direction == .vertical) p.y else p.x;
                    self.velocity = 0.0;
                    self.is_dragging = true;
                    self.drag_moved = false;
                    self.drag_pointer_mode = true;
                    self.drag_start_pos = pos;
                    self.drag_last_pos = pos;
                    self.drag_accum_delta = 0.0;
                    self.drag_idle_ms = 0.0;
                }
                return self.dispatchToChildren(cx, ev);
            },
            .PointerMove => |p| {
                if (self.is_dragging_scrollbar and self.drag_pointer_mode) {
                    self.updateScrollbarDrag(owner, p.x, p.y);
                    return true;
                }
                if (self.is_dragging and self.drag_pointer_mode) {
                    const pos = if (self.direction == .vertical) p.y else p.x;
                    if (!self.drag_moved and @abs(pos - self.drag_start_pos) >= DRAG_THRESHOLD_PX) {
                        self.drag_moved = true;
                    }
                    if (self.drag_moved) {
                        const delta = self.drag_last_pos - pos;
                        self.drag_last_pos = pos;
                        self.recordDragVelocity(delta);
                        _ = self.scrollBy(owner, delta);
                        return true;
                    }
                }
                if (self.dispatchToChildren(cx, ev)) {
                    if (!self.drag_moved) self.is_dragging = false;
                    return true;
                }
                return false;
            },
            .PointerUp => {
                if (self.is_dragging_scrollbar and self.drag_pointer_mode) {
                    self.is_dragging_scrollbar = false;
                    self.markScrollbarDamage(owner);
                    return true;
                }
                if (self.is_dragging and self.drag_pointer_mode) {
                    const was_scroll = self.drag_moved;
                    self.is_dragging = false;
                    self.drag_moved = false;
                    self.drag_pointer_mode = false;
                    if (was_scroll) {
                        self.finalizeDragInertia();
                        return true;
                    }
                }
                return self.dispatchToChildren(cx, ev);
            },
            else => return self.dispatchToChildren(cx, ev),
        }
    }

    fn renderScrollbar(self: *const List) void {
        if (self.scrollbar_alpha <= 0.005) return;
        const sb = self.computeScrollbarRects() orelse return;

        const r = self.scrollbar.radius;
        const corner = style.BorderRadius{
            .top_left = r,
            .top_right = r,
            .bottom_right = r,
            .bottom_left = r,
        };

        // 1. Track (jika track_color.a > 0)
        if (self.scrollbar.track_color.a > 0) {
            var tc = self.scrollbar.track_color;
            tc.a = @intFromFloat(@as(f32, @floatFromInt(tc.a)) * self.scrollbar_alpha);
            if (tc.a > 0) {
                Canvas.drawRect(sb.track.x, sb.track.y, sb.track.w, sb.track.h, .{
                    .fill_color = tc,
                    .border_radius = corner,
                });
            }
        }

        // 2. Thumb
        const base_col = if (self.is_dragging_scrollbar or self.is_dragging)
            self.scrollbar.active_color
        else
            self.scrollbar.color;

        var thumb_col = base_col;
        thumb_col.a = @intFromFloat(@as(f32, @floatFromInt(base_col.a)) * self.scrollbar_alpha);
        if (thumb_col.a > 0) {
            Canvas.drawRect(sb.thumb.x, sb.thumb.y, sb.thumb.w, sb.thumb.h, .{
                .fill_color = thumb_col,
                .border_radius = corner,
            });
        }
    }

    pub fn renderClipped(self: *List, clip: Rect) void {
        const range = self.findVisibleRange(clip);
        for (self.children.items[range.start..range.end]) |h| {
            if (widget_pool.get(h)) |child| {
                child.renderClipped(clip);
            }
        }
        self.renderScrollbar();
    }

    pub fn deinit(self: *List, allocator: std.mem.Allocator, cx: ?*qjs.JSContext) void {
        for (self.children.items) |h| {
            widget_pool.destroyHandle(h, cx);
        }
        self.children.deinit(allocator);
    }
};
