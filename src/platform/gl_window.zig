const std = @import("std");
const builtin = @import("builtin");
const sdl = @import("sdl3");
const log = @import("../logger.zig");

var window: ?*sdl.SDL_Window = null;
var gl_context: sdl.SDL_GLContext = null;

pub fn init(title: [*:0]const u8, width: i32, height: i32) !void {
    // Konfigurasi atribut OpenGL & stencil 8-bit (wajib untuk clipping/path Skia).
    if (builtin.target.os.tag == .linux and builtin.target.abi.isAndroid()) {
        // Android menyediakan OpenGL ES 3.0, bukan desktop core profile.
        // Meminta CORE profile membuat SDL_EGL_CreateSurface() gagal.
        _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
        _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_MINOR_VERSION, 0);
        _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_PROFILE_MASK, sdl.SDL_GL_CONTEXT_PROFILE_ES);
    } else {
        // Skia Ganesh membaca daftar extension lewat glGetString(GL_EXTENSIONS).
        // API itu tidak tersedia pada core profile, jadi Linux memakai compatibility.
        _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_MAJOR_VERSION, 3);
        _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_MINOR_VERSION, 3);
        _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_CONTEXT_PROFILE_MASK, sdl.SDL_GL_CONTEXT_PROFILE_COMPATIBILITY);
    }
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_DOUBLEBUFFER, 1);
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_STENCIL_SIZE, 8);
    _ = sdl.SDL_GL_SetAttribute(sdl.SDL_GL_DEPTH_SIZE, 0);

    const flags: sdl.SDL_WindowFlags =
        sdl.SDL_WINDOW_OPENGL |
        sdl.SDL_WINDOW_RESIZABLE |
        sdl.SDL_WINDOW_HIGH_PIXEL_DENSITY;

    window = sdl.SDL_CreateWindow(title, width, height, flags) orelse {
        log.errParts("gl_window", .{ "SDL_CreateWindow gagal: ", sdl.SDL_GetError() });
        return error.WindowCreationFailed;
    };
    errdefer {
        if (window) |w| sdl.SDL_DestroyWindow(w);
        window = null;
    }

    gl_context = sdl.SDL_GL_CreateContext(window) orelse {
        log.errParts("gl_window", .{ "SDL_GL_CreateContext gagal: ", sdl.SDL_GetError() });
        return error.GLContextCreationFailed;
    };

    _ = sdl.SDL_GL_MakeCurrent(window, gl_context);
    _ = sdl.SDL_GL_SetSwapInterval(1); // VSync aktif
}

pub fn swap() void {
    if (window) |w| {
        _ = sdl.SDL_GL_SwapWindow(w);
    }
}

pub fn getWindow() ?*sdl.SDL_Window {
    return window;
}

pub fn setTitle(title: [*:0]const u8) void {
    if (window) |w| {
        _ = sdl.SDL_SetWindowTitle(w, title);
    }
}

pub fn destroy() void {
    if (gl_context) |ctx| {
        _ = sdl.SDL_GL_DestroyContext(ctx);
        gl_context = null;
    }
    if (window) |w| {
        sdl.SDL_DestroyWindow(w);
        window = null;
    }
}
