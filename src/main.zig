const std = @import("std");
const builtin = @import("builtin");
const log = @import("logger.zig");
const window = @import("platform/window.zig");
const canvas = @import("graphics/canvas.zig");
const style = @import("graphics/style.zig");
const vm = @import("dsl/runtime.zig");
const screen_manager = @import("ui/screen_manager.zig");
const input_widget = @import("ui/widget/input_widget.zig");
const selection_popup = @import("ui/text_selection_popup.zig");
const widget_pool = @import("ui/widget/widget_pool.zig");

pub const AppEvent = window.AppEvent;

fn handleEvent(ev: AppEvent) void {
    const cx = vm.getContext() orelse return;

    // Cakup juga handleGlobalPointerDown: blur Input memanggil callback JS.
    widget_pool.beginDispatch();
    defer widget_pool.endDispatch(cx);

    switch (ev) {
        .PointerDown => |p| {
            if (!selection_popup.containsPoint(p.x, p.y)) {
                input_widget.handleGlobalPointerDown(cx, p.x, p.y);
            }
        },
        .TouchDown => |t| {
            if (!selection_popup.containsPoint(t.x, t.y)) {
                input_widget.handleGlobalPointerDown(cx, t.x, t.y);
            }
        },
        else => {},
    }
    screen_manager.handleEvent(cx, ev);
}

fn handleUpdate(dt_ms: f32) void {
    vm.tick(dt_ms);

    const cx = vm.getContext() orelse return;
    screen_manager.update(cx, dt_ms);
}

fn handleRender() void {
    // Layout & JS memakai unit logis/CSS px; Skia menggambar ke framebuffer
    // physical dan diskalakan supaya ukuran fisik identik di desktop/mobile.
    const w = window.getWidth();
    const h = window.getHeight();
    if (canvas.beginFrame(window.getPixelWidth(), window.getPixelHeight())) {
        canvas.clear(style.Color.fromHex(0x0F172A));
        canvas.setContentScale(window.getContentScale());

        screen_manager.renderActiveScreen(w, h);

        canvas.endFrame();
    }
}

pub fn main() !void {
    try window.init("Skena Engine", 1024, 640, .GL);
    defer window.destroy();

    try canvas.init(.GL);
    defer canvas.destroy();

    try vm.init();
    defer {
        screen_manager.deinitAll(vm.getContext());
        vm.destroy();
    }

    vm.evalFile("assets/main.js");
    if (vm.getContext()) |cx| {
        screen_manager.bootstrap(cx);
    }

    try window.run(.{
        .on_event = handleEvent,
        .on_update = handleUpdate,
        .on_render = handleRender,
    });
}

// SDLActivity on Android loads libskena.so and calls this exported symbol.
// On other platforms SDL's normal main() entry point remains unchanged.
fn sdlMain(argc: c_int, argv: [*c][*:0]u8) callconv(.c) c_int {
    _ = argc;
    _ = argv;
    main() catch |err| {
        // stdout/stderr dari native Android tidak selalu masuk logcat; pakai SDL.
        log.errParts("main", .{ "Skena failed: ", @errorName(err) });
        return 1;
    };
    return 0;
}

comptime {
    if (builtin.target.os.tag == .linux and builtin.target.abi.isAndroid()) {
        @export(&sdlMain, .{ .name = "SDL_main" });
    }
}
