const std = @import("std");
const sdl = @import("sdl3");
const log = @import("../logger.zig");
const gl_window = @import("gl_window.zig");
const vk_window = @import("vk_window.zig");
const screen_manager = @import("../ui/screen_manager.zig");

pub const Backend = enum { GL, Vulkan };

pub const MAX_TOUCH_POINTS = 10;

pub const TouchPoint = struct {
    active: bool = false,
    touch_id: u64 = 0,
    finger_id: u64 = 0,
    x: f32 = 0,
    y: f32 = 0,
    pressure: f32 = 0,
};

pub const TouchEventData = struct {
    touch_id: u64,
    finger_id: u64,
    x: f32,
    y: f32,
    dx: f32,
    dy: f32,
    pressure: f32,
    touch_count: usize,
};

pub const TextInputEventData = struct {
    buf: [64]u8 = @splat(0),
    len: u8 = 0,

    pub fn slice(self: *const TextInputEventData) []const u8 {
        return self.buf[0..self.len];
    }
};

/// Teks yang sedang disusun IME (preedit). `start`/`length` adalah byte offset
/// di dalam `buf` untuk bagian yang sedang disorot kandidat.
pub const TextEditingEventData = struct {
    buf: [256]u8 = @splat(0),
    len: u16 = 0,
    start: i32 = 0,
    length: i32 = 0,

    pub fn slice(self: *const TextEditingEventData) []const u8 {
        return self.buf[0..self.len];
    }
};

/// Konfigurasi text input/IME. Koordinat rect memakai unit logis/CSS px.
pub const TextInputConfig = struct {
    kind: c_int = sdl.SDL_TEXTINPUT_TYPE_TEXT,
    capitalization: c_int = sdl.SDL_CAPITALIZE_NONE,
    autocorrect: bool = true,
    multiline: bool = false,
    x: f32 = 0.0,
    y: f32 = 0.0,
    w: f32 = 0.0,
    h: f32 = 0.0,
    cursor_x: f32 = 0.0,
};

pub const AppEvent = union(enum) {
    Quit,
    Resize: struct { width: i32, height: i32 },
    PointerMove: struct { x: f32, y: f32 },
    PointerDown: struct { x: f32, y: f32, button: u8 },
    PointerUp: struct { x: f32, y: f32, button: u8 },
    TouchDown: TouchEventData,
    TouchMove: TouchEventData,
    TouchUp: TouchEventData,
    TouchCancel: TouchEventData,
    TextInput: TextInputEventData,
    TextEditing: TextEditingEventData,
    KeyDown: struct { keycode: i32, mod: u16 = 0, repeat: bool = false },
    KeyUp: struct { keycode: i32 },
    MouseWheel: struct {
        x: f32,
        y: f32,
        dx: f32,
        dy: f32,
    },
};

pub const Hooks = struct {
    on_event: ?*const fn (ev: AppEvent) void = null,
    on_update: ?*const fn (dt_ms: f32) void = null,
    on_render: ?*const fn () void = null,
};

var active_backend: Backend = .GL;
var running: bool = false;
// current_* adalah ukuran layout dalam unit logis/CSS px (dipakai widget & JS).
var current_width: i32 = 1024;
var current_height: i32 = 640;
// pixel_* adalah ukuran framebuffer physical yang dipakai Skia.
var pixel_width: i32 = 1024;
var pixel_height: i32 = 640;
// window_* adalah ukuran window coordinate SDL (bisa logis atau physical,
// tergantung backend); dipakai untuk menerjemahkan koordinat mouse.
var window_width: i32 = 1024;
var window_height: i32 = 640;
var content_scale: f32 = 1.0;

var text_input_wanted: bool = false;
var text_input_config: TextInputConfig = .{};
var cached_window: ?*sdl.SDL_Window = null;
var cached_text_area: ?sdl.SDL_Rect = null;
var cached_text_cursor_x: c_int = 0;

var touch_points: [MAX_TOUCH_POINTS]TouchPoint = @splat(.{});
var active_touch_count: usize = 0;

fn upsertTouchPoint(touch_id: u64, finger_id: u64, x: f32, y: f32, pressure: f32) void {
    // Perbarui jika finger_id sudah terdaftar
    for (&touch_points) |*tp| {
        if (tp.active and tp.finger_id == finger_id) {
            tp.touch_id = touch_id;
            tp.x = x;
            tp.y = y;
            tp.pressure = pressure;
            return;
        }
    }

    // Masukkan ke slot kosong untuk jari baru
    for (&touch_points) |*tp| {
        if (!tp.active) {
            tp.* = .{
                .active = true,
                .touch_id = touch_id,
                .finger_id = finger_id,
                .x = x,
                .y = y,
                .pressure = pressure,
            };
            active_touch_count += 1;
            return;
        }
    }
}

fn removeTouchPoint(finger_id: u64) void {
    for (&touch_points) |*tp| {
        if (tp.active and tp.finger_id == finger_id) {
            tp.* = .{};
            if (active_touch_count > 0) active_touch_count -= 1;
            return;
        }
    }
}

fn makeTouchData(tfinger: sdl.SDL_TouchFingerEvent) TouchEventData {
    const wf: f32 = @floatFromInt(current_width);
    const hf: f32 = @floatFromInt(current_height);
    return .{
        .touch_id = tfinger.touchID,
        .finger_id = tfinger.fingerID,
        .x = tfinger.x * wf,
        .y = tfinger.y * hf,
        .dx = tfinger.dx * wf,
        .dy = tfinger.dy * hf,
        .pressure = tfinger.pressure,
        .touch_count = active_touch_count,
    };
}

pub fn init(title: [*:0]const u8, width: i32, height: i32, backend: Backend) !void {
    _ = sdl.SDL_SetHint(sdl.SDL_HINT_TOUCH_MOUSE_EVENTS, "0");

    if (!sdl.SDL_Init(sdl.SDL_INIT_VIDEO)) {
        log.errParts("window", .{ "SDL_Init gagal: ", sdl.SDL_GetError() });
        return error.SdlInitFailed;
    }
    errdefer sdl.SDL_Quit();

    active_backend = backend;
    current_width = width;
    current_height = height;
    touch_points = @splat(.{});
    active_touch_count = 0;

    switch (backend) {
        .GL => try gl_window.init(title, width, height),
        .Vulkan => try vk_window.init(title, width, height),
    }

    cached_window = switch (active_backend) {
        .GL => gl_window.getWindow(),
        .Vulkan => vk_window.getWindow(),
    };
    refreshMetrics();
    log.infoParts("window", .{
        "layout ",
        current_width,
        "x",
        current_height,
        " pixel ",
        pixel_width,
        "x",
        pixel_height,
        " scale_x1000 ",
        @as(i32, @intFromFloat(content_scale * 1000.0)),
    });
}

/// Hitung ulang ukuran logis, ukuran pixel, dan skala konten dari SDL.
/// Dipanggil setelah init dan setiap event resize / perubahan skala display.
fn refreshMetrics() void {
    const win = cached_window orelse return;

    var ww: i32 = 0;
    var wh: i32 = 0;
    _ = sdl.SDL_GetWindowSize(win, &ww, &wh);
    var pw = ww;
    var ph = wh;
    _ = sdl.SDL_GetWindowSizeInPixels(win, &pw, &ph);

    var scale = sdl.SDL_GetWindowDisplayScale(win);
    if (!(scale > 0.0)) scale = 1.0;
    // Batasi skala ekstrem agar layout tidak menyusut jadi 0 px.
    if (scale > 8.0) scale = 8.0;

    if (pw <= 0 or ph <= 0) {
        pw = pixel_width;
        ph = pixel_height;
    }

    const new_logical_w: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(pw)) / scale));
    const new_logical_h: i32 = @intFromFloat(@round(@as(f32, @floatFromInt(ph)) / scale));
    const scale_changed = @abs(scale - content_scale) > 0.001;

    window_width = if (ww > 0) ww else new_logical_w;
    window_height = if (wh > 0) wh else new_logical_h;
    pixel_width = pw;
    pixel_height = ph;
    current_width = @max(1, new_logical_w);
    current_height = @max(1, new_logical_h);
    content_scale = scale;

    if (scale_changed) screen_manager.invalidateOffscreenSizes();
}

/// SDL mouse event memakai window coordinate. Ubah ke unit logis/CSS px supaya
/// konsisten dengan layout dan koordinat touch (yang sudah normalisasi 0..1).
fn logicalMousePos(x: f32, y: f32) struct { x: f32, y: f32 } {
    const sx: f32 = if (window_width > 0)
        @as(f32, @floatFromInt(current_width)) / @as(f32, @floatFromInt(window_width))
    else
        1.0;
    const sy: f32 = if (window_height > 0)
        @as(f32, @floatFromInt(current_height)) / @as(f32, @floatFromInt(window_height))
    else
        1.0;
    return .{ .x = x * sx, .y = y * sy };
}

/// Terjemahkan satu SDL_Event ke AppEvent. Event internal (mis. SDL_EVENT_USER
/// dari worker async) dikembalikan null dan tidak diteruskan ke JS.
fn translateEvent(sdl_ev: sdl.SDL_Event) ?AppEvent {
    switch (sdl_ev.type) {
        sdl.SDL_EVENT_QUIT => {
            running = false;
            return .Quit;
        },
        sdl.SDL_EVENT_WINDOW_RESIZED,
        sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED,
        sdl.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED,
        => {
            refreshMetrics();
            return .{ .Resize = .{
                .width = current_width,
                .height = current_height,
            } };
        },
        sdl.SDL_EVENT_MOUSE_MOTION => {
            const p = logicalMousePos(sdl_ev.motion.x, sdl_ev.motion.y);
            return .{ .PointerMove = .{ .x = p.x, .y = p.y } };
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
            const p = logicalMousePos(sdl_ev.button.x, sdl_ev.button.y);
            return .{ .PointerDown = .{
                .x = p.x,
                .y = p.y,
                .button = sdl_ev.button.button,
            } };
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_UP => {
            const p = logicalMousePos(sdl_ev.button.x, sdl_ev.button.y);
            return .{ .PointerUp = .{
                .x = p.x,
                .y = p.y,
                .button = sdl_ev.button.button,
            } };
        },
        sdl.SDL_EVENT_FINGER_DOWN => {
            const tf = sdl_ev.tfinger;
            const px = tf.x * @as(f32, @floatFromInt(current_width));
            const py = tf.y * @as(f32, @floatFromInt(current_height));
            upsertTouchPoint(tf.touchID, tf.fingerID, px, py, tf.pressure);
            return .{ .TouchDown = makeTouchData(tf) };
        },
        sdl.SDL_EVENT_FINGER_MOTION => {
            const tf = sdl_ev.tfinger;
            const px = tf.x * @as(f32, @floatFromInt(current_width));
            const py = tf.y * @as(f32, @floatFromInt(current_height));
            upsertTouchPoint(tf.touchID, tf.fingerID, px, py, tf.pressure);
            return .{ .TouchMove = makeTouchData(tf) };
        },
        sdl.SDL_EVENT_FINGER_UP => {
            const tf = sdl_ev.tfinger;
            removeTouchPoint(tf.fingerID);
            return .{ .TouchUp = makeTouchData(tf) };
        },
        sdl.SDL_EVENT_FINGER_CANCELED => {
            const tf = sdl_ev.tfinger;
            removeTouchPoint(tf.fingerID);
            return .{ .TouchCancel = makeTouchData(tf) };
        },
        sdl.SDL_EVENT_TEXT_INPUT => {
            if (sdl_ev.text.text) |c_str| {
                const span = std.mem.span(c_str);
                const n: u8 = @intCast(@min(span.len, 63));
                var data = TextInputEventData{ .len = n };
                @memcpy(data.buf[0..n], span[0..n]);
                return .{ .TextInput = data };
            }
        },
        sdl.SDL_EVENT_TEXT_EDITING => {
            if (sdl_ev.edit.text) |c_str| {
                const span = std.mem.span(c_str);
                const n: u16 = @intCast(@min(span.len, 255));
                var data = TextEditingEventData{
                    .len = n,
                    .start = sdl_ev.edit.start,
                    .length = sdl_ev.edit.length,
                };
                @memcpy(data.buf[0..n], span[0..n]);
                return .{ .TextEditing = data };
            }
        },
        sdl.SDL_EVENT_KEY_DOWN => {
            return .{ .KeyDown = .{
                .keycode = @intCast(sdl_ev.key.key),
                .mod = @intCast(sdl_ev.key.mod),
                .repeat = sdl_ev.key.repeat,
            } };
        },
        sdl.SDL_EVENT_KEY_UP => {
            return .{ .KeyUp = .{
                .keycode = @intCast(sdl_ev.key.key),
            } };
        },
        sdl.SDL_EVENT_WINDOW_FOCUS_GAINED => {
            if (sdl.SDL_GetWindowFromID(sdl_ev.window.windowID)) |win| {
                cached_window = win;
                if (text_input_wanted) {
                    startTextInputWithConfig(win, text_input_config);
                }
            } else if (text_input_wanted) {
                startTextInput(text_input_config);
            }
        },
        sdl.SDL_EVENT_MOUSE_WHEEL => {
            var mx: f32 = 0;
            var my: f32 = 0;
            _ = sdl.SDL_GetMouseState(&mx, &my);
            const p = logicalMousePos(mx, my);
            return .{ .MouseWheel = .{
                .x = p.x,
                .y = p.y,
                .dx = sdl_ev.wheel.x,
                .dy = sdl_ev.wheel.y,
            } };
        },
        sdl.SDL_EVENT_USER => {}, // wake-up worker async; ditangani di tick/update
        else => {},
    }
    return null;
}

/// Proses event pertama (bisa berasal dari SDL_WaitEventTimeout), lalu drain
/// sisa antrian dengan PollEvent agar burst event tetap diproses dalam satu frame.
fn nextEvent(first: ?sdl.SDL_Event) ?AppEvent {
    if (first) |sdl_ev| {
        if (translateEvent(sdl_ev)) |app_ev| return app_ev;
    }

    var sdl_ev: sdl.SDL_Event = undefined;
    while (sdl.SDL_PollEvent(&sdl_ev)) {
        if (translateEvent(sdl_ev)) |app_ev| return app_ev;
    }
    return null;
}

pub fn event() ?AppEvent {
    return nextEvent(null);
}

pub fn getTouchCount() usize {
    return active_touch_count;
}

pub fn getTouch(finger_id: u64) ?TouchPoint {
    for (touch_points) |tp| {
        if (tp.active and tp.finger_id == finger_id) return tp;
    }
    return null;
}

pub fn getAllTouches() []const TouchPoint {
    return &touch_points;
}

pub fn present() void {
    switch (active_backend) {
        .GL => gl_window.swap(),
        .Vulkan => {},
    }
}

pub fn startTextInput(config: TextInputConfig) void {
    text_input_wanted = true;
    text_input_config = config;

    const win = sdl.SDL_GetKeyboardFocus() orelse cached_window orelse return;
    cached_window = win;
    startTextInputWithConfig(win, config);
    applyTextInputArea(win, config);
}

fn startTextInputWithConfig(win: *sdl.SDL_Window, config: TextInputConfig) void {
    const props = sdl.SDL_CreateProperties();
    if (props != 0) {
        _ = sdl.SDL_SetNumberProperty(props, sdl.SDL_PROP_TEXTINPUT_TYPE_NUMBER, config.kind);
        _ = sdl.SDL_SetNumberProperty(props, sdl.SDL_PROP_TEXTINPUT_CAPITALIZATION_NUMBER, config.capitalization);
        _ = sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_TEXTINPUT_AUTOCORRECT_BOOLEAN, config.autocorrect);
        _ = sdl.SDL_SetBooleanProperty(props, sdl.SDL_PROP_TEXTINPUT_MULTILINE_BOOLEAN, config.multiline);
        _ = sdl.SDL_StartTextInputWithProperties(win, props);
        sdl.SDL_DestroyProperties(props);
    } else {
        _ = sdl.SDL_StartTextInput(win);
    }
    cached_text_area = null;
}

/// Update posisi IME (area saran + gestur gesture typing) mengikuti caret.
pub fn setTextInputArea(config: TextInputConfig) void {
    text_input_config = config;
    if (!text_input_wanted) return;
    const win = sdl.SDL_GetKeyboardFocus() orelse cached_window orelse return;
    applyTextInputArea(win, config);
}

fn applyTextInputArea(win: *sdl.SDL_Window, config: TextInputConfig) void {
    if (config.w <= 0.0 or config.h <= 0.0) return;

    const sx: f32 = if (current_width > 0)
        @as(f32, @floatFromInt(window_width)) / @as(f32, @floatFromInt(current_width))
    else
        1.0;
    const sy: f32 = if (current_height > 0)
        @as(f32, @floatFromInt(window_height)) / @as(f32, @floatFromInt(current_height))
    else
        1.0;

    const rect = sdl.SDL_Rect{
        .x = @intFromFloat(@round(config.x * sx)),
        .y = @intFromFloat(@round(config.y * sy)),
        .w = @intFromFloat(@round(config.w * sx)),
        .h = @intFromFloat(@round(config.h * sy)),
    };
    const cursor_x: c_int = @intFromFloat(@round(config.cursor_x * sx));

    if (cached_text_area) |old| {
        if (old.x == rect.x and old.y == rect.y and old.w == rect.w and old.h == rect.h and
            cached_text_cursor_x == cursor_x) return;
    }

    _ = sdl.SDL_SetTextInputArea(win, &rect, cursor_x);
    cached_text_area = rect;
    cached_text_cursor_x = cursor_x;
}

pub fn clearComposition() void {
    const win = sdl.SDL_GetKeyboardFocus() orelse cached_window orelse return;
    _ = sdl.SDL_ClearComposition(win);
}

pub fn stopTextInput() void {
    text_input_wanted = false;
    clearComposition();
    if (sdl.SDL_GetKeyboardFocus()) |win| {
        cached_window = win;
        _ = sdl.SDL_StopTextInput(win);
    } else if (cached_window) |win| {
        _ = sdl.SDL_StopTextInput(win);
    }
    cached_text_area = null;
}

pub fn run(hooks: Hooks) !void {
    running = true;
    var last_counter = sdl.SDL_GetPerformanceCounter();
    const perf_freq: f64 = @floatFromInt(sdl.SDL_GetPerformanceFrequency());

    // Ideal 60 FPS. Tanpa ini loop memanggil SDL_PollEvent secepat mungkin
    // dan membakar CPU saat tidak ada input.
    const wait_timeout_ms: i32 = 16;

    while (running) {
        var first_sdl_ev: sdl.SDL_Event = undefined;
        var first: ?sdl.SDL_Event = if (sdl.SDL_WaitEventTimeout(&first_sdl_ev, wait_timeout_ms))
            first_sdl_ev
        else
            null;

        while (nextEvent(first)) |ev| {
            first = null;
            if (hooks.on_event) |cb| cb(ev);
            if (!running) break;
        }
        if (!running) break;

        const now_counter = sdl.SDL_GetPerformanceCounter();
        const delta_ticks: f64 = @floatFromInt(now_counter - last_counter);
        last_counter = now_counter;

        var dt_ms: f32 = @floatCast((delta_ticks * 1000.0) / perf_freq);
        if (dt_ms > 100.0) dt_ms = 100.0;

        if (hooks.on_update) |cb| cb(dt_ms);

        if (screen_manager.needsRender(getWidth(), getHeight())) {
            if (hooks.on_render) |cb| cb();
            present();
        }
    }
}

pub fn setTitle(title: [*:0]const u8) void {
    switch (active_backend) {
        .GL => gl_window.setTitle(title),
        .Vulkan => {},
    }
}

pub fn quit() void {
    running = false;
}

pub fn getWidth() i32 {
    return current_width;
}

pub fn getHeight() i32 {
    return current_height;
}

/// Ukuran framebuffer physical untuk Skia (bukan ukuran layout).
pub fn getPixelWidth() i32 {
    return pixel_width;
}

pub fn getPixelHeight() i32 {
    return pixel_height;
}

/// 1 unit layout = 1 logical/CSS px = `content_scale` pixel physical.
pub fn getContentScale() f32 {
    return content_scale;
}

pub fn destroy() void {
    running = false;
    text_input_wanted = false;
    cached_window = null;
    touch_points = @splat(.{});
    active_touch_count = 0;
    switch (active_backend) {
        .GL => gl_window.destroy(),
        .Vulkan => vk_window.destroy(),
    }
    sdl.SDL_Quit();
}
