const std = @import("std");

pub const Color = extern struct {
    red: u8 = 0,
    green: u8 = 0,
    blue: u8 = 0,
    alpha: u8 = 0,

    pub const transparent: Color = .{};
    pub const black: Color = .{ .alpha = 255 };
    pub const white: Color = .{ .red = 255, .green = 255, .blue = 255, .alpha = 255 };

    pub fn rgba(red: u8, green: u8, blue: u8, alpha: u8) Color {
        return .{ .red = red, .green = green, .blue = blue, .alpha = alpha };
    }

    pub fn eql(self: Color, other: Color) bool {
        return self.red == other.red and self.green == other.green and self.blue == other.blue and self.alpha == other.alpha;
    }

    pub fn parse(text: []const u8) !Color {
        const digits = if (std.mem.startsWith(u8, text, "#")) text[1..] else text;
        if (digits.len != 6 and digits.len != 8) return error.InvalidColor;
        const value = std.fmt.parseInt(u32, digits, 16) catch return error.InvalidColor;
        if (digits.len == 6) return rgba(@truncate(value >> 16), @truncate(value >> 8), @truncate(value), 255);
        return rgba(@truncate(value >> 24), @truncate(value >> 16), @truncate(value >> 8), @truncate(value));
    }
};

pub fn scale(value: u32, factor: u32) u8 {
    const product = value * factor + 128;
    return @intCast((product + (product >> 8)) >> 8);
}

test "RGBA parsing and rounded scale" {
    try std.testing.expect((try Color.parse("#f08a1280")).eql(Color.rgba(240, 138, 18, 128)));
    try std.testing.expect((try Color.parse("ffffff")).eql(.white));
    try std.testing.expectError(error.InvalidColor, Color.parse("#xyzabc"));
    try std.testing.expectEqual(64, scale(128, 128));
    try std.testing.expectEqual(255, scale(255, 255));
}
