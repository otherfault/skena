const std = @import("std");
const sdl = @import("sdl3");

/// Semua operasi file engine lewat SDL. Ini penting untuk Android:
/// SDL_IOFromFile/SDL_LoadFile otomatis membaca dari `assets` aplikasi.
pub const FileError = error{
    FileNotFound,
    PathTooLong,
    SdlError,
    OutOfMemory,
};

const MAX_C_PATH = 4096;

const PATH_NONE: sdl.SDL_PathType = @intCast(sdl.SDL_PATHTYPE_NONE);
const PATH_FILE: sdl.SDL_PathType = @intCast(sdl.SDL_PATHTYPE_FILE);
const PATH_DIRECTORY: sdl.SDL_PathType = @intCast(sdl.SDL_PATHTYPE_DIRECTORY);

/// Buffer SDL_GetError berlaku sampai panggilan SDL berikutnya. Salin jika
/// ingin disimpan lebih lama.
pub fn lastError() []const u8 {
    const ptr = sdl.SDL_GetError();
    if (ptr == null) return "";
    return std.mem.span(ptr);
}

fn toSentinel(buf: *[MAX_C_PATH:0]u8, path: []const u8) ?[*:0]const u8 {
    if (path.len >= buf.len) return null;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    return buf[0..path.len :0].ptr;
}

fn concatSentinel(buf: *[MAX_C_PATH:0]u8, a: []const u8, b: []const u8) ?[*:0]const u8 {
    if (a.len + b.len >= buf.len) return null;
    @memcpy(buf[0..a.len], a);
    @memcpy(buf[a.len .. a.len + b.len], b);
    buf[a.len + b.len] = 0;
    return buf[0 .. a.len + b.len :0].ptr;
}

/// File yang dibaca SDL_LoadFile. Memori harus dilepas dengan deinit(), bukan
/// allocator Zig, karena SDL memakai allocator-nya sendiri.
pub const LoadedFile = struct {
    ptr: *anyopaque,
    len: usize,

    pub fn bytes(self: LoadedFile) []const u8 {
        const p: [*]const u8 = @ptrCast(self.ptr);
        return p[0..self.len];
    }

    /// SDL_LoadFile menjamin satu byte NUL di akhir data.
    pub fn bytesZ(self: LoadedFile) [:0]const u8 {
        const p: [*:0]const u8 = @ptrCast(self.ptr);
        return p[0..self.len :0];
    }

    pub fn deinit(self: LoadedFile) void {
        sdl.SDL_free(self.ptr);
    }
};

pub fn loadFile(path: [*:0]const u8) FileError!LoadedFile {
    var len: usize = 0;
    const ptr = sdl.SDL_LoadFile(path, &len) orelse return error.SdlError;
    return .{ .ptr = ptr, .len = len };
}

fn loadFromSlice(buf: *[MAX_C_PATH:0]u8, path: []const u8) ?LoadedFile {
    const z = toSentinel(buf, path) orelse return null;
    return loadFile(z) catch null;
}

fn stripAssetPrefix(path: []const u8) []const u8 {
    if (std.mem.startsWith(u8, path, "./assets/")) return path[9..];
    if (std.mem.startsWith(u8, path, "./assets\\")) return path[9..];
    if (std.mem.startsWith(u8, path, "assets/")) return path[7..];
    if (std.mem.startsWith(u8, path, "assets\\")) return path[7..];
    return path;
}

/// Urutan pencarian skrip:
///   1. path apa adanya
///   2. path + ".js"
///   3. path tanpa prefix `assets/` (root aset Android)
///   4. path tanpa prefix `assets/` + ".js"
pub fn loadScript(path: [*:0]const u8) FileError!LoadedFile {
    var buf: [MAX_C_PATH:0]u8 = undefined;
    const original = std.mem.span(path);

    if (loadFromSlice(&buf, original)) |file| return file;

    if (!std.mem.endsWith(u8, original, ".js")) {
        const alt = concatSentinel(&buf, original, ".js") orelse return error.PathTooLong;
        if (loadFile(alt)) |file| return file else |_| {}
    }

    const stripped = stripAssetPrefix(original);
    if (!std.mem.eql(u8, stripped, original)) {
        if (loadFromSlice(&buf, stripped)) |file| return file;

        if (!std.mem.endsWith(u8, stripped, ".js")) {
            const alt = concatSentinel(&buf, stripped, ".js") orelse return error.PathTooLong;
            if (loadFile(alt)) |file| return file else |_| {}
        }
    }

    return error.FileNotFound;
}

/// Baca seluruh file ke memori Zig. Index `0..len`; tidak dijamin NUL.
pub fn readFileAlloc(allocator: std.mem.Allocator, path: []const u8) FileError![]u8 {
    var path_buf: [MAX_C_PATH:0]u8 = undefined;
    const z = toSentinel(&path_buf, path) orelse return error.PathTooLong;

    var file = try loadFile(z);
    defer file.deinit();
    return allocator.dupe(u8, file.bytes());
}

/// Versi null-terminated untuk API C/QuickJS.
pub fn readFileZAlloc(allocator: std.mem.Allocator, path: []const u8) FileError![:0]u8 {
    var path_buf: [MAX_C_PATH:0]u8 = undefined;
    const z = toSentinel(&path_buf, path) orelse return error.PathTooLong;

    var file = try loadFile(z);
    defer file.deinit();
    return allocator.dupeZ(u8, file.bytes());
}

fn writeFileMode(path: []const u8, bytes: []const u8, mode: [*:0]const u8) FileError!void {
    var path_buf: [MAX_C_PATH:0]u8 = undefined;
    const z = toSentinel(&path_buf, path) orelse return error.PathTooLong;

    const io = sdl.SDL_IOFromFile(z, mode) orelse return error.SdlError;
    defer _ = sdl.SDL_CloseIO(io);

    var offset: usize = 0;
    while (offset < bytes.len) {
        const remaining = bytes.len - offset;
        const written = sdl.SDL_WriteIO(io, bytes[offset..].ptr, remaining);
        if (written == 0 or written > remaining) return error.SdlError;
        offset += written;
    }
}

pub fn writeFile(path: []const u8, bytes: []const u8) FileError!void {
    return writeFileMode(path, bytes, "wb");
}

pub fn appendFile(path: []const u8, bytes: []const u8) FileError!void {
    return writeFileMode(path, bytes, "ab");
}

fn pathInfo(path: []const u8) ?sdl.SDL_PathInfo {
    var path_buf: [MAX_C_PATH:0]u8 = undefined;
    const z = toSentinel(&path_buf, path) orelse return null;

    var info: sdl.SDL_PathInfo = undefined;
    if (!sdl.SDL_GetPathInfo(z, &info)) return null;
    return info;
}

pub fn exists(path: []const u8) bool {
    return pathInfo(path) != null;
}

pub fn isFile(path: []const u8) bool {
    const info = pathInfo(path) orelse return false;
    return info.type == PATH_FILE;
}

pub fn isDirectory(path: []const u8) bool {
    const info = pathInfo(path) orelse return false;
    return info.type == PATH_DIRECTORY;
}

pub fn fileSize(path: []const u8) ?u64 {
    const info = pathInfo(path) orelse return null;
    return if (info.type == PATH_FILE or info.type == PATH_DIRECTORY or info.type == PATH_NONE)
        info.size
    else
        null;
}

fn boolPathOp(path: []const u8, comptime op: fn ([*:0]const u8) bool) FileError!void {
    var path_buf: [MAX_C_PATH:0]u8 = undefined;
    const z = toSentinel(&path_buf, path) orelse return error.PathTooLong;
    if (!op(z)) return error.SdlError;
}

pub fn createDirectory(path: []const u8) FileError!void {
    return boolPathOp(path, sdl.SDL_CreateDirectory);
}

pub fn removePath(path: []const u8) FileError!void {
    return boolPathOp(path, sdl.SDL_RemovePath);
}

pub fn renamePath(old_path: []const u8, new_path: []const u8) FileError!void {
    var old_buf: [MAX_C_PATH:0]u8 = undefined;
    var new_buf: [MAX_C_PATH:0]u8 = undefined;
    const old_z = toSentinel(&old_buf, old_path) orelse return error.PathTooLong;
    const new_z = toSentinel(&new_buf, new_path) orelse return error.PathTooLong;
    if (!sdl.SDL_RenamePath(old_z, new_z)) return error.SdlError;
}

pub fn copyFile(old_path: []const u8, new_path: []const u8) FileError!void {
    var old_buf: [MAX_C_PATH:0]u8 = undefined;
    var new_buf: [MAX_C_PATH:0]u8 = undefined;
    const old_z = toSentinel(&old_buf, old_path) orelse return error.PathTooLong;
    const new_z = toSentinel(&new_buf, new_path) orelse return error.PathTooLong;
    if (!sdl.SDL_CopyFile(old_z, new_z)) return error.SdlError;
}

fn copySdlStringAlloc(allocator: std.mem.Allocator, ptr: [*:0]const u8) FileError![:0]u8 {
    defer sdl.SDL_free(@ptrCast(@constCast(ptr)));
    return allocator.dupeZ(u8, std.mem.span(ptr));
}

/// Path instalasi aplikasi. Di Android ini bukan directory aset; untuk aset
/// pakai SDL_IOFromFile/loadFile dengan path relatif.
pub fn basePathAlloc(allocator: std.mem.Allocator) FileError![:0]u8 {
    const ptr = sdl.SDL_GetBasePath();
    if (ptr == null) return error.SdlError;
    return copySdlStringAlloc(allocator, @ptrCast(ptr));
}

/// Directory tulis per-user/per-app (save game, preferensi, dsb).
pub fn prefPathAlloc(allocator: std.mem.Allocator, org: [*:0]const u8, app: [*:0]const u8) FileError![:0]u8 {
    const ptr = sdl.SDL_GetPrefPath(org, app);
    if (ptr == null) return error.SdlError;
    return copySdlStringAlloc(allocator, @ptrCast(ptr));
}

pub fn currentDirAlloc(allocator: std.mem.Allocator) FileError![:0]u8 {
    const ptr = sdl.SDL_GetCurrentDirectory();
    if (ptr == null) return error.SdlError;
    return copySdlStringAlloc(allocator, @ptrCast(ptr));
}

/// Gabungkan path memakai separator target ('\\' di Windows, '/' di Android/
/// Linux). Tidak memakai std.fs untuk operasi file, hanya konstanta separator.
pub fn joinAlloc(allocator: std.mem.Allocator, parts: []const []const u8) FileError![:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var wrote = false;
    for (parts, 0..) |raw, i| {
        var part = raw;
        if (i > 0) {
            while (part.len > 0 and (part[0] == '/' or part[0] == '\\')) part = part[1..];
        }
        if (part.len == 0) continue;
        if (wrote) try out.append(allocator, std.fs.path.sep);
        try out.appendSlice(allocator, part);
        wrote = true;
    }

    return out.toOwnedSliceSentinel(allocator, 0);
}

fn extensionStart(path: []const u8) usize {
    var dir_end: usize = 0;
    for (path, 0..) |ch, i| {
        if (ch == '/' or ch == '\\') dir_end = i + 1;
    }

    var dot: ?usize = null;
    var i = dir_end;
    while (i < path.len) : (i += 1) {
        if (path[i] == '.') dot = i;
    }
    return dot orelse path.len;
}

fn appendExtension(list: *std.ArrayList(u8), allocator: std.mem.Allocator, ext: []const u8) FileError!void {
    if (ext.len == 0) return;
    if (ext[0] != '.') try list.append(allocator, '.');
    try list.appendSlice(allocator, ext);
}

/// Ganti ekstensi terakhir (jika ada) dengan `ext`.
pub fn withExtensionAlloc(allocator: std.mem.Allocator, path: []const u8, ext: []const u8) FileError![:0]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, path[0..extensionStart(path)]);
    try appendExtension(&out, allocator, ext);
    return out.toOwnedSliceSentinel(allocator, 0);
}

/// Tambahkan `ext` hanya jika path belum memilikinya.
pub fn ensureExtensionAlloc(allocator: std.mem.Allocator, path: []const u8, ext: []const u8) FileError![:0]u8 {
    if (ext.len == 0) return allocator.dupeZ(u8, path);

    if (ext[0] == '.') {
        if (std.mem.endsWith(u8, path, ext)) return allocator.dupeZ(u8, path);
    } else {
        const current = path[extensionStart(path)..];
        if (std.mem.eql(u8, current, ext)) return allocator.dupeZ(u8, path);
    }

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, path);
    try appendExtension(&out, allocator, ext);
    return out.toOwnedSliceSentinel(allocator, 0);
}
