const std = @import("std");
const sdl = @import("sdl3");

pub const Level = enum(u8) {
    debug = 0,
    info = 1,
    warn = 2,
    err = 3,
    none = 4,
};

var min_level: Level = .debug;

pub fn setMinLevel(level: Level) void {
    min_level = level;
}

const LineBuilder = struct {
    buf: [2048]u8 = undefined,
    len: usize = 0,

    fn appendStr(self: *LineBuilder, s: []const u8) void {
        if (self.len >= self.buf.len - 1 or s.len == 0) return;
        const avail = (self.buf.len - 1) - self.len;
        const n = @min(avail, s.len);
        @memcpy(self.buf[self.len .. self.len + n], s[0..n]);
        self.len += n;
    }

    fn appendUint(self: *LineBuilder, value: u64) void {
        var tmp: [24]u8 = undefined;
        var idx: usize = tmp.len;
        var v = value;
        while (true) {
            idx -= 1;
            tmp[idx] = @intCast('0' + (v % 10));
            v /= 10;
            if (v == 0) break;
        }
        self.appendStr(tmp[idx..]);
    }

    fn appendInt(self: *LineBuilder, value: anytype) void {
        const T = @TypeOf(value);
        if (T == comptime_int) {
            if (value < 0) {
                self.appendStr("-");
                self.appendUint(@intCast(-value));
            } else {
                self.appendUint(@intCast(value));
            }
            return;
        }

        const info_t = @typeInfo(T);
        if (info_t == .int and info_t.int.signedness == .signed) {
            if (value < 0) {
                self.appendStr("-");
                const mag: u64 = @intCast(-@as(i128, value));
                self.appendUint(mag);
            } else {
                self.appendUint(@intCast(value));
            }
        } else {
            self.appendUint(@intCast(value));
        }
    }

    fn appendAny(self: *LineBuilder, val: anytype) void {
        const T = @TypeOf(val);
        if (T == []const u8 or T == []u8) {
            self.appendStr(val);
            return;
        }
        if (T == [*:0]const u8 or T == [*:0]u8) {
            self.appendStr(std.mem.span(val));
            return;
        }
        if (T == bool) {
            self.appendStr(if (val) "true" else "false");
            return;
        }
        if (T == comptime_int) {
            self.appendInt(val);
            return;
        }

        switch (@typeInfo(T)) {
            .int => self.appendInt(val),
            .optional => {
                if (val) |unwrapped| {
                    self.appendAny(unwrapped);
                } else {
                    self.appendStr("null");
                }
            },
            .pointer => |ptr| {
                if (ptr.size == .one) {
                    switch (@typeInfo(ptr.child)) {
                        .array => |arr| {
                            if (arr.child == u8) {
                                self.appendStr(val[0..]);
                                return;
                            }
                        },
                        else => {},
                    }
                }
            },
            else => {},
        }
    }

    fn finish(self: *LineBuilder) [:0]const u8 {
        self.buf[self.len] = 0;
        return self.buf[0..self.len :0];
    }
};

fn sdlPriority(level: Level) sdl.SDL_LogPriority {
    return switch (level) {
        .debug => sdl.SDL_LOG_PRIORITY_DEBUG,
        .info => sdl.SDL_LOG_PRIORITY_INFO,
        .warn => sdl.SDL_LOG_PRIORITY_WARN,
        .err, .none => sdl.SDL_LOG_PRIORITY_ERROR,
    };
}

fn emit(level: Level, tag: []const u8, msg: []const u8) void {
    if (@intFromEnum(level) < @intFromEnum(min_level)) return;

    var lb = LineBuilder{};
    lb.appendStr("[");
    lb.appendStr(tag);
    lb.appendStr("] ");
    lb.appendStr(msg);

    const line = lb.finish();
    sdl.SDL_LogMessage(sdl.SDL_LOG_CATEGORY_APPLICATION, sdlPriority(level), "%s", line.ptr);
}

fn emitParts(level: Level, tag: []const u8, parts: anytype) void {
    if (@intFromEnum(level) < @intFromEnum(min_level)) return;

    var lb = LineBuilder{};
    lb.appendStr("[");
    lb.appendStr(tag);
    lb.appendStr("] ");

    const T = @TypeOf(parts);
    const info_t = @typeInfo(T);
    if (info_t == .@"struct" and info_t.@"struct".is_tuple) {
        inline for (parts) |part| {
            lb.appendAny(part);
        }
    } else {
        lb.appendAny(parts);
    }

    const line = lb.finish();
    sdl.SDL_LogMessage(sdl.SDL_LOG_CATEGORY_APPLICATION, sdlPriority(level), "%s", line.ptr);
}

pub fn debug(tag: []const u8, msg: []const u8) void {
    emit(.debug, tag, msg);
}

pub fn info(tag: []const u8, msg: []const u8) void {
    emit(.info, tag, msg);
}

pub fn warn(tag: []const u8, msg: []const u8) void {
    emit(.warn, tag, msg);
}

pub fn err(tag: []const u8, msg: []const u8) void {
    emit(.err, tag, msg);
}

pub fn debugParts(tag: []const u8, parts: anytype) void {
    emitParts(.debug, tag, parts);
}

pub fn infoParts(tag: []const u8, parts: anytype) void {
    emitParts(.info, tag, parts);
}

pub fn warnParts(tag: []const u8, parts: anytype) void {
    emitParts(.warn, tag, parts);
}

pub fn errParts(tag: []const u8, parts: anytype) void {
    emitParts(.err, tag, parts);
}
