const std = @import("std");

fn toTuple(args: anytype) if (@typeInfo(@TypeOf(args)) == .@"struct" and @typeInfo(@TypeOf(args)).@"struct".is_tuple) @TypeOf(args) else struct { @TypeOf(args) } {
    const T = @TypeOf(args);
    if (@typeInfo(T) == .@"struct" and @typeInfo(T).@"struct".is_tuple) return args;
    return .{args};
}

pub fn info(comptime tag: []const u8, comptime fmt: []const u8, args: anytype) void {
    std.debug.print("[INFO ] [{s}] " ++ fmt ++ "\n", .{tag} ++ toTuple(args));
}

pub fn warn(comptime tag: []const u8, comptime fmt: []const u8, args: anytype) void {
    std.debug.print("[WARN ] [{s}] " ++ fmt ++ "\n", .{tag} ++ toTuple(args));
}

pub fn err(comptime tag: []const u8, comptime fmt: []const u8, args: anytype) void {
    std.debug.print("[ERROR] [{s}] " ++ fmt ++ "\n", .{tag} ++ toTuple(args));
}
