const std = @import("std");
const qjs = @import("qjs");
const sdl = @import("sdl3");
const window = @import("../platform/window.zig");
const Canvas = @import("../graphics/canvas.zig");
const style = @import("../graphics/style.zig");

/// Callback aksi dipanggil dengan konteks widget pemilik seleksi. Modul ini
/// sengaja tidak mengimpan widget agar tidak ada dependency loop dengan
/// widget_pool -> widget -> input_widget/text_widget.
pub const Action = *const fn (?*anyopaque, *qjs.JSContext) void;

pub const HandleKind = enum { start, end };

pub const Point = struct {
    x: f32 = 0,
    y: f32 = 0,
};

pub const HandlePair = struct {
    start: Point = .{},
    end: Point = .{},
};

/// Dipanggil tiap frame supaya handle selalu mengikuti scroll/layout terbaru.
pub const HandlePositions = *const fn (?*anyopaque) ?HandlePair;

/// Dipanggil saat handle diseret. Koordinat sudah dalam unit logis/CSS px.
pub const HandleMove = *const fn (?*anyopaque, *qjs.JSContext, HandleKind, f32, f32) void;

pub const HandleCallbacks = struct {
    get_positions: ?HandlePositions = null,
    move: ?HandleMove = null,
};

pub const Actions = struct {
    context: ?*anyopaque = null,
    copy: ?Action = null,
    cut: ?Action = null,
    paste: ?Action = null,
    select_all: ?Action = null,
    editable: bool = false,
    handle_callbacks: HandleCallbacks = .{},
};

const ActionKind = enum { cut, copy, paste, select_all };

// Rect lokal supaya modul ini tidak perlu mengimpan widget_pool.
const Rect = struct {
    x: f32 = 0,
    y: f32 = 0,
    w: f32 = 0,
    h: f32 = 0,

    fn contains(self: Rect, px: f32, py: f32) bool {
        return px >= self.x and px <= self.x + self.w and
            py >= self.y and py <= self.y + self.h;
    }
};

const Button = struct {
    label: [:0]const u8,
    rect: Rect = .{},
    kind: ActionKind,
    enabled: bool = true,
};

var active: bool = false;
var bounds: Rect = .{};
var actions: Actions = .{};
var buttons: [4]Button = undefined;
var button_count: usize = 0;
var pressed: ?usize = null;
var pressed_finger_id: u64 = 0;
var pressed_pointer_mode: bool = false;

// Handle bulatan di kedua ujung seleksi.
var handle_drag_active: bool = false;
var handle_drag_kind: HandleKind = .start;
var handle_drag_finger_id: u64 = 0;
var handle_drag_pointer_mode: bool = false;

// Finger yang sedang "diklaim" widget selection. List.scrollable memakai ini
// supaya tidak merebut geseran saat pengguna mengatur seleksi.
var claimed_finger_id: ?u64 = null;

// Finger yang dipakai popup sendiri (tombol atau handle). Dipisahkan supaya
// event up tombol popup tidak tertutup oleh claim eksternal.
var popup_finger_id: ?u64 = null;

const POPUP_H: f32 = 34.0;
const FONT_SIZE: f32 = 13.0;
const PAD_X: f32 = 10.0;
const HANDLE_DRAW_R: f32 = 9.0;
const HANDLE_HIT_R: f32 = 20.0;

fn actionFor(kind: ActionKind) ?Action {
    return switch (kind) {
        .cut => actions.cut,
        .copy => actions.copy,
        .paste => actions.paste,
        .select_all => actions.select_all,
    };
}

fn addButton(kind: ActionKind, label: [:0]const u8, enabled: bool, cursor_x: *f32) void {
    if (button_count >= buttons.len) return;
    const text_w = Canvas.measureText(label, "", FONT_SIZE);
    const w = text_w + PAD_X * 2.0;
    buttons[button_count] = .{
        .label = label,
        .rect = .{ .x = cursor_x.*, .y = 0.0, .w = w, .h = POPUP_H },
        .kind = kind,
        .enabled = enabled,
    };
    button_count += 1;
    cursor_x.* += w;
}

/// Hitung ulang bounds popup dari anchor. Dipakai show() dan reposition().
fn layoutBounds(anchor_x: f32, anchor_y: f32, win_w: i32, win_h: i32) void {
    const wf: f32 = @floatFromInt(win_w);
    const hf: f32 = @floatFromInt(win_h);
    bounds.x = std.math.clamp(anchor_x - bounds.w * 0.5, 4.0, @max(4.0, wf - bounds.w - 4.0));
    // Di bawah seleksi jika muat, kalau tidak taruh di atasnya.
    bounds.y = anchor_y + 6.0;
    if (bounds.y + bounds.h > hf - 4.0) {
        bounds.y = anchor_y - bounds.h - 6.0;
    }
    bounds.y = std.math.clamp(bounds.y, 4.0, @max(4.0, hf - bounds.h - 4.0));

    // addButton menyimpan x relatif terhadap popup; ubah ke koordinat layar
    // supaya gambar dan hit-test memakai rect yang sama.
    for (buttons[0..button_count]) |*btn| {
        btn.rect.x += bounds.x;
        btn.rect.y = bounds.y;
    }
}

pub fn show(anchor_x: f32, anchor_y: f32, win_w: i32, win_h: i32, next: Actions) void {
    actions = next;
    button_count = 0;
    pressed = null;
    handle_drag_active = false;

    var cursor_x: f32 = 0.0;
    if (actions.cut != null and actions.editable) addButton(.cut, "Cut", true, &cursor_x);
    if (actions.copy != null) addButton(.copy, "Copy", true, &cursor_x);
    if (actions.paste != null and actions.editable) {
        addButton(.paste, "Paste", sdl.SDL_HasClipboardText(), &cursor_x);
    }
    if (actions.select_all != null) addButton(.select_all, "Select All", true, &cursor_x);

    bounds = .{ .x = 0.0, .y = 0.0, .w = cursor_x, .h = POPUP_H };
    if (button_count == 0) {
        active = false;
        return;
    }

    layoutBounds(anchor_x, anchor_y, win_w, win_h);
    active = true;
}

/// Geser popup mengikuti seleksi tanpa mengulang state tombol/drag handle.
pub fn reposition(anchor_x: f32, anchor_y: f32, win_w: i32, win_h: i32) void {
    if (!active) return;
    const old_x = bounds.x;
    for (buttons[0..button_count]) |*btn| btn.rect.x -= old_x;
    layoutBounds(anchor_x, anchor_y, win_w, win_h);
}

pub fn dismiss() void {
    active = false;
    pressed = null;
    handle_drag_active = false;
    claimed_finger_id = null;
    popup_finger_id = null;
}

pub fn isActive() bool {
    return active;
}

/// Dipakai widget supaya `setText()` tidak menutup popup milik widget lain.
pub fn ownsContext(ctx: ?*anyopaque) bool {
    if (!active) return false;
    return actions.context == ctx;
}

pub fn claimTouch(finger_id: u64) void {
    claimed_finger_id = finger_id;
}

pub fn releaseTouch(finger_id: u64) void {
    if (claimed_finger_id) |claimed| {
        if (claimed == finger_id) claimed_finger_id = null;
    }
    if (popup_finger_id) |claimed| {
        if (claimed == finger_id) popup_finger_id = null;
    }
}

pub fn ownsTouch(finger_id: u64) bool {
    if (claimed_finger_id) |claimed| {
        if (claimed == finger_id) return true;
    }
    if (popup_finger_id) |claimed| {
        if (claimed == finger_id) return true;
    }
    return false;
}

/// Dipakai main.zig supaya global blur Input tidak mematikan popup sebelum
/// tombol popup atau handle seleksi sempat menerima event.
pub fn containsPoint(x: f32, y: f32) bool {
    if (!active) return false;
    if (bounds.contains(x, y)) return true;
    return hitHandle(x, y) != null;
}

fn currentHandlePositions() ?HandlePair {
    if (!active) return null;
    const getter = actions.handle_callbacks.get_positions orelse return null;
    return getter(actions.context);
}

fn hitHandle(px: f32, py: f32) ?HandleKind {
    const positions = currentHandlePositions() orelse return null;
    const hit_r2 = HANDLE_HIT_R * HANDLE_HIT_R;

    const ds = sqDist(px, py, positions.start);
    if (ds <= hit_r2) return .start;
    const de = sqDist(px, py, positions.end);
    if (de <= hit_r2) return .end;
    return null;
}

fn sqDist(px: f32, py: f32, p: Point) f32 {
    const dx = px - p.x;
    const dy = py - p.y;
    return dx * dx + dy * dy;
}

fn moveHandle(cx: *qjs.JSContext, kind: HandleKind, x: f32, y: f32) void {
    if (actions.handle_callbacks.move) |f| {
        f(actions.context, cx, kind, x, y);
    }
}

fn invoke(idx: usize, cx: *qjs.JSContext) void {
    const btn = buttons[idx];
    if (!btn.enabled) return;
    if (actionFor(btn.kind)) |f| {
        f(actions.context, cx);
    }
}

fn hitTest(px: f32, py: f32) ?usize {
    for (buttons[0..button_count], 0..) |btn, i| {
        if (btn.rect.contains(px, py)) return i;
    }
    return null;
}

pub fn handleEvent(cx: *qjs.JSContext, ev: window.AppEvent) bool {
    switch (ev) {
        .TouchDown => |t| {
            if (!active) return false;

            // Handle bulatan didahulukan karena bisa sedikit bertabrakan dengan
            // popup yang berada tepat di bawah baris seleksi.
            if (hitHandle(t.x, t.y)) |kind| {
                handle_drag_active = true;
                handle_drag_kind = kind;
                handle_drag_finger_id = t.finger_id;
                handle_drag_pointer_mode = false;
                popup_finger_id = t.finger_id;
                pressed = null;
                return true;
            }
            if (ownsTouch(t.finger_id)) return false;

            if (bounds.contains(t.x, t.y)) {
                pressed = hitTest(t.x, t.y);
                pressed_finger_id = t.finger_id;
                pressed_pointer_mode = false;
                popup_finger_id = t.finger_id;
                return true;
            }
            dismiss();
            return false;
        },
        .TouchMove => |t| {
            if (!active) return false;
            if (handle_drag_active and !handle_drag_pointer_mode and t.finger_id == handle_drag_finger_id) {
                moveHandle(cx, handle_drag_kind, t.x, t.y);
                return true;
            }
            if (!pressed_pointer_mode and t.finger_id == pressed_finger_id and pressed != null) {
                if (!bounds.contains(t.x, t.y)) pressed = hitTest(t.x, t.y);
                return true;
            }
            // Widget luar (Input/Text) sedang mengatur seleksi; jangan hapus
            // klaimnya di sini supaya List bisa melihatnya.
            if (claimed_finger_id) |claimed| {
                if (claimed == t.finger_id) return false;
            }
            return bounds.contains(t.x, t.y);
        },
        .TouchUp, .TouchCancel => |t| {
            if (handle_drag_active and !handle_drag_pointer_mode and t.finger_id == handle_drag_finger_id) {
                handle_drag_active = false;
                popup_finger_id = null;
                return true;
            }
            if (!active) {
                if (claimed_finger_id) |claimed| {
                    if (claimed == t.finger_id) return false;
                }
                return false;
            }

            if (t.finger_id == pressed_finger_id and pressed != null) {
                const idx = pressed.?;
                pressed = null;
                popup_finger_id = null;
                if (ev == .TouchCancel) return active;
                const hit = hitTest(t.x, t.y);
                if (hit == idx) invoke(idx, cx);
                return true;
            }
            if (popup_finger_id) |claimed| {
                if (claimed == t.finger_id) {
                    popup_finger_id = null;
                    return true;
                }
            }
            if (claimed_finger_id) |claimed| {
                // Klaim dilepas widget pemilik, bukan popup.
                if (claimed == t.finger_id) return false;
            }

            if (ev == .TouchCancel) {
                pressed = null;
                return active;
            }
            if (bounds.contains(t.x, t.y)) {
                dismiss();
                return true;
            }
            return false;
        },
        .PointerDown => |p| {
            if (!active or p.button > 1) return false;

            if (hitHandle(p.x, p.y)) |kind| {
                handle_drag_active = true;
                handle_drag_kind = kind;
                handle_drag_pointer_mode = true;
                pressed = null;
                return true;
            }
            if (bounds.contains(p.x, p.y)) {
                pressed = hitTest(p.x, p.y);
                pressed_pointer_mode = true;
                return true;
            }
            dismiss();
            return false;
        },
        .PointerMove => |p| {
            if (!active) return false;
            if (handle_drag_active and handle_drag_pointer_mode) {
                moveHandle(cx, handle_drag_kind, p.x, p.y);
                return true;
            }
            if (pressed_pointer_mode and pressed != null) {
                pressed = hitTest(p.x, p.y);
                return true;
            }
            return bounds.contains(p.x, p.y);
        },
        .PointerUp => |p| {
            if (!active or p.button > 1) return false;
            if (handle_drag_active and handle_drag_pointer_mode) {
                handle_drag_active = false;
                return true;
            }
            if (pressed_pointer_mode and pressed != null) {
                const idx = pressed.?;
                pressed = null;
                const hit = hitTest(p.x, p.y);
                if (hit == idx) invoke(idx, cx);
                return true;
            }
            if (bounds.contains(p.x, p.y)) {
                dismiss();
                return true;
            }
            return false;
        },
        else => return false,
    }
}

fn drawHandle(p: Point, is_pressed: bool) void {
    Canvas.drawRect(p.x - HANDLE_DRAW_R, p.y - HANDLE_DRAW_R, HANDLE_DRAW_R * 2.0, HANDLE_DRAW_R * 2.0, .{
        .fill_color = if (is_pressed) style.Color.fromHex(0x38BDF8) else style.Color.fromHex(0xF8FAFC),
        .border_color = style.Color.fromHex(0x0284C7),
        .border_width = 1.5,
        .border_radius = style.BorderRadius.all(HANDLE_DRAW_R),
    });
}

pub fn draw() void {
    if (!active) return;

    // Screen_manager meng-composite offscreen ke canvas utama dengan matriks
    // identitas. Popup ini memakai koordinat logis/CSS px, jadi skalanya harus
    // diterapkan di sini supaya ukurannya sama dengan widget lain di HP.
    Canvas.save();
    defer Canvas.restore();
    const scale = window.getContentScale();
    if (@abs(scale - 1.0) > 0.001) Canvas.scale(scale, scale);

    if (button_count > 0) {
        // Bayangan tipis supaya popup menonjol di atas kartu.
        Canvas.drawRect(bounds.x + 1.0, bounds.y + 2.0, bounds.w, bounds.h, .{
            .fill_color = style.Color.rgba(0, 0, 0, 140),
            .border_radius = style.BorderRadius.all(9.0),
        });
        Canvas.drawRect(bounds.x, bounds.y, bounds.w, bounds.h, .{
            .fill_color = style.Color.fromHex(0x0F172A),
            .border_color = style.Color.fromHex(0x64748B),
            .border_width = 1.0,
            .border_radius = style.BorderRadius.all(9.0),
        });

        for (buttons[0..button_count], 0..) |btn, i| {
            const is_pressed = pressed != null and pressed.? == i;
            if (is_pressed or !btn.enabled) {
                Canvas.drawRect(btn.rect.x + 1.0, btn.rect.y + 3.0, btn.rect.w - 2.0, btn.rect.h - 6.0, .{
                    .fill_color = if (is_pressed) style.Color.fromHex(0x334155) else style.Color.rgba(0, 0, 0, 0),
                    .border_radius = style.BorderRadius.all(5.0),
                });
            }
            if (i > 0) {
                Canvas.drawRect(btn.rect.x, btn.rect.y + 6.0, 1.0, btn.rect.h - 12.0, .{
                    .fill_color = style.Color.fromHex(0x334155),
                });
            }
            const text_color = if (btn.enabled)
                style.Color.fromHex(0xF8FAFC)
            else
                style.Color.fromHex(0x64748B);
            Canvas.drawText(
                btn.label,
                "",
                btn.rect.x + PAD_X,
                btn.rect.y + POPUP_H * 0.5 + FONT_SIZE * 0.35,
                FONT_SIZE,
                text_color,
            );
        }
    }

    if (currentHandlePositions()) |positions| {
        drawHandle(positions.start, handle_drag_active and handle_drag_kind == .start);
        drawHandle(positions.end, handle_drag_active and handle_drag_kind == .end);
    }
}
