const std = @import("std");
const sdl = @import("sdl3");
const log = @import("logger.zig");

pub const Category = enum {
    script,
    window,
    graphics,
    ui,
    system,

    pub fn label(self: Category) []const u8 {
        return switch (self) {
            .script => "JS",
            .window => "WINDOW",
            .graphics => "GRAPHICS",
            .ui => "UI",
            .system => "SYSTEM",
        };
    }
};

pub const ErrorEntry = struct {
    category: Category = .system,
    timestamp_ms: u64 = 0,

    loc_buf: [256]u8 = undefined,
    loc_len: usize = 0,

    msg_buf: [1024]u8 = undefined,
    msg_len: usize = 0,

    trace_buf: [4096]u8 = undefined,
    trace_len: usize = 0,

    pub fn location(self: *const ErrorEntry) []const u8 {
        return self.loc_buf[0..self.loc_len];
    }

    pub fn message(self: *const ErrorEntry) []const u8 {
        return self.msg_buf[0..self.msg_len];
    }

    pub fn stackTrace(self: *const ErrorEntry) []const u8 {
        return self.trace_buf[0..self.trace_len];
    }
};

const MAX_ERRORS = 64;
var entries: [MAX_ERRORS]ErrorEntry = undefined;
var entry_count: usize = 0;

fn copyBounded(dst: []u8, src: []const u8) usize {
    const n = @min(dst.len, src.len);
    @memcpy(dst[0..n], src[0..n]);
    return n;
}

pub fn recordDetailed(category: Category, loc: []const u8, msg: []const u8, trace: []const u8) void {
    if (entry_count >= MAX_ERRORS) {
        std.mem.copyForwards(ErrorEntry, entries[0 .. MAX_ERRORS - 1], entries[1..MAX_ERRORS]);
        entry_count = MAX_ERRORS - 1;
    }

    var item = &entries[entry_count];
    item.category = category;
    item.timestamp_ms = sdl.SDL_GetTicks();
    item.loc_len = copyBounded(&item.loc_buf, loc);
    item.msg_len = copyBounded(&item.msg_buf, msg);
    item.trace_len = copyBounded(&item.trace_buf, trace);
    entry_count += 1;

    if (loc.len > 0) {
        log.err("Tracker", "[{s}] {s} -> {s}", .{ category.label(), loc, msg });
    } else {
        log.err("Tracker", "[{s}] {s}", .{ category.label(), msg });
    }

    if (trace.len > 0) {
        var lines = std.mem.tokenizeScalar(u8, trace, '\n');
        var frame_idx: usize = 0;
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0) continue;
            log.err("Tracker", "  #{d} {s}", .{ frame_idx, line });
            frame_idx += 1;
        }
    }
}

pub fn record(category: Category, loc: []const u8, msg: []const u8) void {
    recordDetailed(category, loc, msg, "");
}

pub fn hasErrors() bool {
    return entry_count > 0;
}

pub fn count() usize {
    return entry_count;
}

pub fn getLast() ?*const ErrorEntry {
    if (entry_count == 0) return null;
    return &entries[entry_count - 1];
}

pub fn getAll() []const ErrorEntry {
    return entries[0..entry_count];
}

pub fn clear() void {
    entry_count = 0;
}
