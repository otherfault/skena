const std = @import("std");
const sdl = @import("sdl3");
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
var current_width: i32 = 1024;
var current_height: i32 = 640;

var text_input_wanted: bool = false;
var cached_window: ?*sdl.SDL_Window = null;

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
        std.debug.print("[Window] SDL_Init gagal: {s}\n", .{sdl.SDL_GetError()});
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
}

/// Terjemahkan satu SDL_Event ke AppEvent. Event internal (mis. SDL_EVENT_USER
/// dari worker async) dikembalikan null dan tidak diteruskan ke JS.
fn translateEvent(sdl_ev: sdl.SDL_Event) ?AppEvent {
    switch (sdl_ev.type) {
        sdl.SDL_EVENT_QUIT => {
            running = false;
            return .Quit;
        },
        sdl.SDL_EVENT_WINDOW_RESIZED, sdl.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED => {
            current_width = sdl_ev.window.data1;
            current_height = sdl_ev.window.data2;
            return .{ .Resize = .{
                .width = current_width,
                .height = current_height,
            } };
        },
        sdl.SDL_EVENT_MOUSE_MOTION => {
            return .{ .PointerMove = .{
                .x = sdl_ev.motion.x,
                .y = sdl_ev.motion.y,
            } };
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_DOWN => {
            return .{ .PointerDown = .{
                .x = sdl_ev.button.x,
                .y = sdl_ev.button.y,
                .button = sdl_ev.button.button,
            } };
        },
        sdl.SDL_EVENT_MOUSE_BUTTON_UP => {
            return .{ .PointerUp = .{
                .x = sdl_ev.button.x,
                .y = sdl_ev.button.y,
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
                    _ = sdl.SDL_StartTextInput(win);
                }
            } else if (text_input_wanted) {
                startTextInput();
            }
        },
        sdl.SDL_EVENT_MOUSE_WHEEL => {
            var mx: f32 = 0;
            var my: f32 = 0;
            _ = sdl.SDL_GetMouseState(&mx, &my);
            return .{ .MouseWheel = .{
                .x = mx,
                .y = my,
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

pub fn startTextInput() void {
    text_input_wanted = true;
    if (sdl.SDL_GetKeyboardFocus()) |win| {
        cached_window = win;
        _ = sdl.SDL_StartTextInput(win);
    } else if (cached_window) |win| {
        _ = sdl.SDL_StartTextInput(win);
    }
}

pub fn stopTextInput() void {
    text_input_wanted = false;
    if (sdl.SDL_GetKeyboardFocus()) |win| {
        cached_window = win;
        _ = sdl.SDL_StopTextInput(win);
    } else if (cached_window) |win| {
        _ = sdl.SDL_StopTextInput(win);
    }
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
