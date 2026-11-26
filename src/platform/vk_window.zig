const std = @import("std");
const sdl = @import("sdl3");

var window: ?*sdl.SDL_Window = null;

pub fn init(title: [*:0]const u8, width: i32, height: i32) !void {
    const flags: sdl.SDL_WindowFlags =
        sdl.SDL_WINDOW_VULKAN |
        sdl.SDL_WINDOW_RESIZABLE |
        sdl.SDL_WINDOW_HIGH_PIXEL_DENSITY;

    window = sdl.SDL_CreateWindow(title, width, height, flags) orelse {
        std.debug.print("[VKWindow] SDL_CreateWindow gagal: {s}\n", .{sdl.SDL_GetError()});
        return error.WindowCreationFailed;
    };
}

pub fn getWindow() ?*sdl.SDL_Window {
    return window;
}

pub fn destroy() void {
    if (window) |w| {
        sdl.SDL_DestroyWindow(w);
        window = null;
    }
}
