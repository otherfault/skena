const std = @import("std");

pub const Color = struct {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
    a: u8 = 255,

    pub fn fromHex(hex: u32) Color {
        if (hex > 0xFFFFFF) {
            return .{
                .r = @intCast((hex >> 24) & 0xFF),
                .g = @intCast((hex >> 16) & 0xFF),
                .b = @intCast((hex >> 8) & 0xFF),
                .a = @intCast(hex & 0xFF),
            };
        }
        return .{
            .r = @intCast((hex >> 16) & 0xFF),
            .g = @intCast((hex >> 8) & 0xFF),
            .b = @intCast(hex & 0xFF),
            .a = 255,
        };
    }

    pub fn rgba(r: u8, g: u8, b: u8, a: u8) Color {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }
};

pub const BorderRadius = struct {
    top_left: f32 = 0,
    top_right: f32 = 0,
    bottom_right: f32 = 0,
    bottom_left: f32 = 0,

    pub fn all(r: f32) BorderRadius {
        return .{ .top_left = r, .top_right = r, .bottom_right = r, .bottom_left = r };
    }
};

pub const EdgeInsets = struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,

    pub fn all(v: f32) EdgeInsets {
        return .{ .top = v, .right = v, .bottom = v, .left = v };
    }

    pub fn symmetric(vertical: f32, horizontal: f32) EdgeInsets {
        return .{ .top = vertical, .right = horizontal, .bottom = vertical, .left = horizontal };
    }

    pub fn horizontalTotal(self: EdgeInsets) f32 {
        return self.left + self.right;
    }

    pub fn verticalTotal(self: EdgeInsets) f32 {
        return self.top + self.bottom;
    }
};

pub const Style = struct {
    fill_color: Color = Color.rgba(0, 0, 0, 0),
    border_radius: BorderRadius = .{},
    border_width: f32 = 0,
    border_color: Color = Color.rgba(0, 0, 0, 0),
};
