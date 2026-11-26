const std = @import("std");
const qjs = @import("qjs");
const runtime = @import("../dsl/runtime.zig");
const widget_pool = @import("widget/widget_pool.zig");
const WidgetHandle = widget_pool.WidgetHandle;

const MAX_ANIMATIONS = 256;
pub const MAX_SEQUENCE_STEPS = 16;

pub const Easing = enum {
    linear,
    ease_in,
    ease_out,
    ease_in_out,
    back_out,

    pub fn apply(self: Easing, raw_t: f32) f32 {
        const t = std.math.clamp(raw_t, 0.0, 1.0);
        return switch (self) {
            .linear => t,
            .ease_in => t * t * t,
            .ease_out => 1.0 - std.math.pow(f32, 1.0 - t, 3.0),
            .ease_in_out => if (t < 0.5)
                4.0 * t * t * t
            else
                1.0 - std.math.pow(f32, -2.0 * t + 2.0, 3.0) / 2.0,
            .back_out => blk: {
                const c1: f32 = 1.70158;
                const c3: f32 = c1 + 1.0;
                const tm1 = t - 1.0;
                break :blk 1.0 + c3 * tm1 * tm1 * tm1 + c1 * tm1 * tm1;
            },
        };
    }
};

pub const FloatRange = struct {
    active: bool = false,
    from: f32 = 0.0,
    to: f32 = 0.0,

    pub fn lerp(self: FloatRange, t: f32) f32 {
        return self.from + (self.to - self.from) * t;
    }
};

pub const Vec2Range = struct {
    active: bool = false,
    from_x: f32 = 0.0,
    from_y: f32 = 0.0,
    to_x: f32 = 0.0,
    to_y: f32 = 0.0,

    pub fn lerpX(self: Vec2Range, t: f32) f32 {
        return self.from_x + (self.to_x - self.from_x) * t;
    }

    pub fn lerpY(self: Vec2Range, t: f32) f32 {
        return self.from_y + (self.to_y - self.from_y) * t;
    }
};

pub const AnimationSpec = struct {
    translate: Vec2Range = .{},
    scale: Vec2Range = .{ .from_x = 1.0, .from_y = 1.0, .to_x = 1.0, .to_y = 1.0 },
    opacity: FloatRange = .{ .from = 1.0, .to = 1.0 },
    rotate: FloatRange = .{},

    duration_ms: f32 = 300.0,
    delay_ms: f32 = 0.0,
    easing: Easing = .ease_out,
    yoyo: bool = false,
    /// Jumlah total siklus: 1 = sekali (default), 2..N = N kali, -1 = tak terbatas (infinite)
    max_cycles: i32 = 1,
    auto_play: bool = false,
    on_complete: qjs.JSValue = runtime.JS_UNDEFINED,
};

pub const TransformState = struct {
    tx: f32 = 0.0,
    ty: f32 = 0.0,
    sx: f32 = 1.0,
    sy: f32 = 1.0,
    opacity: f32 = 1.0,
    rotate_deg: f32 = 0.0,

    pub fn isIdentity(self: TransformState) bool {
        return @abs(self.tx) < 0.001 and
            @abs(self.ty) < 0.001 and
            @abs(self.sx - 1.0) < 0.001 and
            @abs(self.sy - 1.0) < 0.001 and
            @abs(self.opacity - 1.0) < 0.001 and
            @abs(self.rotate_deg) < 0.001;
    }
};

pub const AnimationHandle = struct {
    index: u32,
    generation: u32,
};

const AnimationSlot = struct {
    active: bool = false,
    generation: u32 = 1,
    spec: AnimationSpec = .{},
    target: ?WidgetHandle = null,

    playing: bool = false,
    elapsed_ms: f32 = 0.0,
    delay_remaining_ms: f32 = 0.0,
    completed_cycles: i32 = 0,
    reverse: bool = false,

    // Sequence state
    is_sequence: bool = false,
    managed_by_seq: bool = false,
    steps: [MAX_SEQUENCE_STEPS]AnimationHandle = undefined,
    step_count: usize = 0,
    current_step: usize = 0,
    seq_reverse: bool = false,
};

var pool: [MAX_ANIMATIONS]AnimationSlot = @splat(.{});

pub fn create(spec: AnimationSpec) ?AnimationHandle {
    for (&pool, 0..) |*slot, i| {
        if (!slot.active) {
            const gen = slot.generation;
            slot.* = .{
                .active = true,
                .generation = gen,
                .spec = spec,
                .playing = spec.auto_play,
                .delay_remaining_ms = spec.delay_ms,
            };
            return .{ .index = @intCast(i), .generation = gen };
        }
    }
    return null;
}

pub fn createSequence(steps: []const AnimationHandle, spec: AnimationSpec) ?AnimationHandle {
    for (&pool, 0..) |*slot, i| {
        if (!slot.active) {
            const gen = slot.generation;
            const handle = AnimationHandle{ .index = @intCast(i), .generation = gen };

            slot.* = .{
                .active = true,
                .generation = gen,
                .spec = spec,
                .playing = false,
                .delay_remaining_ms = spec.delay_ms,
                .is_sequence = true,
            };

            var count: usize = 0;
            for (steps) |step_h| {
                if (count >= MAX_SEQUENCE_STEPS) break;
                if (getSlot(step_h)) |step_slot| {
                    step_slot.managed_by_seq = true;
                    step_slot.playing = false;
                    step_slot.elapsed_ms = 0.0;
                    step_slot.delay_remaining_ms = step_slot.spec.delay_ms;
                    step_slot.completed_cycles = 0;
                    step_slot.reverse = false;
                    slot.steps[count] = step_h;
                    count += 1;
                }
            }
            slot.step_count = count;
            return handle;
        }
    }
    return null;
}

fn getSlot(h: AnimationHandle) ?*AnimationSlot {
    if (h.index >= MAX_ANIMATIONS) return null;
    const slot = &pool[h.index];
    if (!slot.active or slot.generation != h.generation) return null;
    return slot;
}

pub fn getSpec(h: AnimationHandle) ?*AnimationSpec {
    const slot = getSlot(h) orelse return null;
    return &slot.spec;
}

pub fn setOnComplete(cx: *qjs.JSContext, h: AnimationHandle, cb: qjs.JSValue) void {
    const slot = getSlot(h) orelse return;
    if (slot.spec.on_complete.tag >= 0) {
        qjs.JS_FreeValue(cx, slot.spec.on_complete);
    }
    slot.spec.on_complete = if (qjs.JS_IsFunction(cx, cb))
        qjs.JS_DupValue(cx, cb)
    else
        runtime.JS_UNDEFINED;
}

fn fireOnComplete(cx_opt: ?*qjs.JSContext, slot: *AnimationSlot) void {
    const cx = cx_opt orelse return;
    if (!qjs.JS_IsFunction(cx, slot.spec.on_complete)) return;

    const cb_copy = qjs.JS_DupValue(cx, slot.spec.on_complete);
    defer qjs.JS_FreeValue(cx, cb_copy);

    const res = qjs.JS_Call(cx, cb_copy, runtime.JS_UNDEFINED, 0, null);
    if (res.tag == qjs.JS_TAG_EXCEPTION) {
        runtime.handleException(cx, "<animation-onComplete>");
    }
    qjs.JS_FreeValue(cx, res);
}

fn prepareStepForRun(step_slot: *AnimationSlot, reverse_dir: bool) void {
    step_slot.playing = true;
    step_slot.elapsed_ms = 0.0;
    step_slot.delay_remaining_ms = step_slot.spec.delay_ms;
    step_slot.completed_cycles = 0;
    step_slot.reverse = reverse_dir;
    applyCurrentToTarget(step_slot);
}

pub fn attachTarget(h: AnimationHandle, target: WidgetHandle, auto_start: bool) void {
    const slot = getSlot(h) orelse return;
    slot.target = target;

    if (slot.is_sequence) {
        for (slot.steps[0..slot.step_count]) |step_h| {
            if (getSlot(step_h)) |step_slot| {
                if (step_slot.target == null) {
                    step_slot.target = target;
                }
            }
        }
        if (slot.playing or auto_start or slot.spec.auto_play) {
            play(h);
        } else if (slot.step_count > 0) {
            if (getSlot(slot.steps[0])) |first_step| {
                applyCurrentToTarget(first_step);
            }
        }
        return;
    }

    if (auto_start or slot.spec.auto_play) {
        play(h);
    } else {
        applyCurrentToTarget(slot);
    }
}

pub fn play(h: AnimationHandle) void {
    const slot = getSlot(h) orelse return;
    const finished_finite = slot.spec.max_cycles >= 0 and slot.completed_cycles >= slot.spec.max_cycles;

    if (slot.is_sequence) {
        if (slot.step_count == 0) return;
        const was_playing = slot.playing and !finished_finite;
        slot.playing = true;

        if (!was_playing) {
            if (finished_finite) {
                slot.completed_cycles = 0;
                slot.delay_remaining_ms = slot.spec.delay_ms;
                slot.seq_reverse = false;
                slot.current_step = 0;
            }
            const step_idx = if (slot.seq_reverse)
                (slot.step_count - 1 - slot.current_step)
            else
                slot.current_step;

            if (getSlot(slot.steps[step_idx])) |step_slot| {
                if (!step_slot.playing) {
                    prepareStepForRun(step_slot, slot.seq_reverse);
                }
            }
        }
        return;
    }

    if (!slot.playing or finished_finite) {
        slot.playing = true;
        if (finished_finite) {
            slot.elapsed_ms = 0.0;
            slot.delay_remaining_ms = slot.spec.delay_ms;
            slot.completed_cycles = 0;
            slot.reverse = false;
        }
    }
    applyCurrentToTarget(slot);
}

pub fn stop(h: AnimationHandle) void {
    const slot = getSlot(h) orelse return;
    slot.playing = false;
    slot.elapsed_ms = 0.0;
    slot.delay_remaining_ms = slot.spec.delay_ms;
    slot.completed_cycles = 0;
    slot.reverse = false;
    slot.current_step = 0;
    slot.seq_reverse = false;

    if (slot.is_sequence) {
        for (slot.steps[0..slot.step_count]) |step_h| {
            stop(step_h);
        }
    }

    if (slot.target) |th| {
        if (widget_pool.get(th)) |w| {
            w.setTransform(.{});
        }
    }
}

pub fn pause(h: AnimationHandle) void {
    const slot = getSlot(h) orelse return;
    slot.playing = false;
    if (slot.is_sequence and slot.current_step < slot.step_count) {
        const step_idx = if (slot.seq_reverse)
            (slot.step_count - 1 - slot.current_step)
        else
            slot.current_step;
        pause(slot.steps[step_idx]);
    }
}

pub fn destroy(cx: ?*qjs.JSContext, h: AnimationHandle) void {
    const slot = getSlot(h) orelse return;

    if (slot.is_sequence) {
        for (slot.steps[0..slot.step_count]) |step_h| {
            destroy(cx, step_h);
        }
    }

    if (slot.spec.on_complete.tag >= 0) {
        if (cx) |c| qjs.JS_FreeValue(c, slot.spec.on_complete);
    }

    const next_gen = slot.generation +% 1;
    slot.* = .{ .generation = if (next_gen == 0) 1 else next_gen };
}

pub fn destroyAll(cx: ?*qjs.JSContext) void {
    for (&pool) |*slot| {
        if (slot.active and slot.spec.on_complete.tag >= 0) {
            if (cx) |c| qjs.JS_FreeValue(c, slot.spec.on_complete);
        }
        const next_gen = slot.generation +% 1;
        slot.* = .{ .generation = if (next_gen == 0) 1 else next_gen };
    }
}

fn evaluate(slot: *const AnimationSlot) TransformState {
    const dur = @max(1.0, slot.spec.duration_ms);
    var linear_t = std.math.clamp(slot.elapsed_ms / dur, 0.0, 1.0);
    if (slot.reverse) {
        linear_t = 1.0 - linear_t;
    }

    const eased = slot.spec.easing.apply(linear_t);
    var out = TransformState{};

    if (slot.spec.translate.active) {
        out.tx = slot.spec.translate.lerpX(eased);
        out.ty = slot.spec.translate.lerpY(eased);
    }
    if (slot.spec.scale.active) {
        out.sx = slot.spec.scale.lerpX(eased);
        out.sy = slot.spec.scale.lerpY(eased);
    }
    if (slot.spec.opacity.active) {
        out.opacity = std.math.clamp(slot.spec.opacity.lerp(eased), 0.0, 1.0);
    }
    if (slot.spec.rotate.active) {
        out.rotate_deg = slot.spec.rotate.lerp(eased);
    }
    return out;
}

fn applyCurrentToTarget(slot: *const AnimationSlot) void {
    const th = slot.target orelse return;
    const w = widget_pool.get(th) orelse return;
    w.setTransform(evaluate(slot));
}

/// Memajukan satu slot leaf sebesar `dt_ms`. Mengembalikan sisa waktu (`overflow_ms >= 0`) jika selesai.
fn stepLeafSlot(cx: ?*qjs.JSContext, slot: *AnimationSlot, dt_ms: f32) f32 {
    if (slot.delay_remaining_ms > 0.0) {
        slot.delay_remaining_ms -= dt_ms;
        if (slot.delay_remaining_ms > 0.0) return -1.0;
        slot.elapsed_ms += -slot.delay_remaining_ms;
        slot.delay_remaining_ms = 0.0;
    } else {
        slot.elapsed_ms += dt_ms;
    }

    const dur = @max(1.0, slot.spec.duration_ms);
    var overflow_ms: f32 = -1.0;

    while (slot.elapsed_ms >= dur and slot.playing) {
        if (slot.spec.yoyo and !slot.reverse) {
            slot.elapsed_ms -= dur;
            slot.reverse = true;
        } else {
            slot.completed_cycles += 1;
            const infinite = slot.spec.max_cycles < 0;
            if (infinite or slot.completed_cycles < slot.spec.max_cycles) {
                slot.elapsed_ms -= dur;
                slot.reverse = false;
            } else {
                overflow_ms = slot.elapsed_ms - dur;
                slot.elapsed_ms = dur;
                slot.playing = false;
            }
        }
    }

    applyCurrentToTarget(slot);

    if (!slot.playing) {
        fireOnComplete(cx, slot);
    }
    return overflow_ms;
}

fn stepSequenceSlot(cx: ?*qjs.JSContext, slot: *AnimationSlot, dt_ms: f32) void {
    if (slot.step_count == 0) {
        slot.playing = false;
        fireOnComplete(cx, slot);
        return;
    }

    var remaining_dt = dt_ms;
    if (slot.delay_remaining_ms > 0.0) {
        slot.delay_remaining_ms -= remaining_dt;
        if (slot.delay_remaining_ms > 0.0) return;
        remaining_dt = -slot.delay_remaining_ms;
        slot.delay_remaining_ms = 0.0;
    }

    while (slot.playing and remaining_dt >= 0.0) {
        const phys_idx = if (slot.seq_reverse)
            (slot.step_count - 1 - slot.current_step)
        else
            slot.current_step;

        const step_slot = getSlot(slot.steps[phys_idx]) orelse {
            slot.current_step += 1;
            if (slot.current_step >= slot.step_count) {
                slot.playing = false;
                fireOnComplete(cx, slot);
            }
            break;
        };

        if (!step_slot.playing) {
            prepareStepForRun(step_slot, slot.seq_reverse);
        }

        const overflow = stepLeafSlot(cx, step_slot, remaining_dt);
        if (overflow < 0.0) {
            // Step saat ini masih berjalan
            break;
        }

        // Step selesai -> lanjut ke step berikutnya dengan sisa waktu frame
        remaining_dt = overflow;
        slot.current_step += 1;

        if (slot.current_step >= slot.step_count) {
            if (slot.spec.yoyo and !slot.seq_reverse) {
                slot.seq_reverse = true;
                slot.current_step = 0;
            } else {
                slot.completed_cycles += 1;
                const infinite = slot.spec.max_cycles < 0;
                if (infinite or slot.completed_cycles < slot.spec.max_cycles) {
                    slot.seq_reverse = false;
                    slot.current_step = 0;
                } else {
                    slot.playing = false;
                    fireOnComplete(cx, slot);
                    break;
                }
            }
        }
    }
}

pub fn tickAll(cx: ?*qjs.JSContext, dt_ms: f32) void {
    for (&pool) |*slot| {
        if (!slot.active or !slot.playing or slot.managed_by_seq) continue;

        if (slot.is_sequence) {
            stepSequenceSlot(cx, slot, dt_ms);
        } else {
            _ = stepLeafSlot(cx, slot, dt_ms);
        }
    }
}
