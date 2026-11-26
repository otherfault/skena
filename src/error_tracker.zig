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

fn appendBounded(dst: []u8, pos: *usize, src: []const u8) void {
    if (pos.* >= dst.len or src.len == 0) return;
    const n = @min(dst.len - pos.*, src.len);
    @memcpy(dst[pos.* .. pos.* + n], src[0..n]);
    pos.* += n;
}

/// Builder zero-copy untuk menyusun entri error langsung di slot ring-buffer
pub const EntryBuilder = struct {
    entry: *ErrorEntry,

    pub fn setLocation(self: *EntryBuilder, loc: []const u8) void {
        self.entry.loc_len = copyBounded(&self.entry.loc_buf, loc);
    }

    pub fn setLocationWithLine(self: *EntryBuilder, file: []const u8, line_num: i32) void {
        var pos: usize = 0;
        appendBounded(&self.entry.loc_buf, &pos, file);
        if (file.len > 0 and line_num > 0) {
            appendBounded(&self.entry.loc_buf, &pos, ":");
            var num_tmp: [16]u8 = undefined;
            var idx: usize = num_tmp.len;
            var v: u32 = @intCast(line_num);
            while (true) {
                idx -= 1;
                num_tmp[idx] = @intCast('0' + (v % 10));
                v /= 10;
                if (v == 0) break;
            }
            appendBounded(&self.entry.loc_buf, &pos, num_tmp[idx..]);
        }
        self.entry.loc_len = pos;
    }

    pub fn appendTrace(self: *EntryBuilder, text: []const u8) void {
        appendBounded(&self.entry.trace_buf, &self.entry.trace_len, text);
    }

    pub fn appendTraceLines(self: *EntryBuilder, raw_stack: []const u8) void {
        if (raw_stack.len == 0) return;
        var lines = std.mem.tokenizeScalar(u8, raw_stack, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0) continue;
            self.appendTrace(line);
            self.appendTrace("\n");
        }
    }

    pub fn commit(self: *EntryBuilder) void {
        self.entry.timestamp_ms = sdl.SDL_GetTicks();
        entry_count += 1;
        emitToLogger(self.entry);
    }
};

fn emitToLogger(item: *const ErrorEntry) void {
    const loc = item.location();
    const msg = item.message();
    const trace = item.stackTrace();

    if (loc.len > 0) {
        log.errParts("Tracker", .{ "[", item.category.label(), "] ", loc, " -> ", msg });
    } else {
        log.errParts("Tracker", .{ "[", item.category.label(), "] ", msg });
    }

    if (trace.len > 0) {
        var lines = std.mem.tokenizeScalar(u8, trace, '\n');
        var frame_idx: usize = 0;
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (line.len == 0) continue;
            log.errParts("Tracker", .{ "  #", frame_idx, " ", line });
            frame_idx += 1;
        }
    }
}

pub fn begin(category: Category, msg: []const u8) EntryBuilder {
    if (entry_count >= MAX_ERRORS) {
        std.mem.copyForwards(ErrorEntry, entries[0 .. MAX_ERRORS - 1], entries[1..MAX_ERRORS]);
        entry_count = MAX_ERRORS - 1;
    }

    const item = &entries[entry_count];
    item.category = category;
    item.timestamp_ms = 0;
    item.loc_len = 0;
    item.trace_len = 0;
    item.msg_len = copyBounded(&item.msg_buf, msg);

    return .{ .entry = item };
}

pub fn recordDetailed(category: Category, loc: []const u8, msg: []const u8, trace: []const u8) void {
    var builder = begin(category, msg);
    builder.setLocation(loc);
    builder.appendTraceLines(trace);
    builder.commit();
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
