const std = @import("std");
pub const Profile = enum { srgb, display_p3 };

pub fn validate(bytes: []const u8) !void {
    if (bytes.len < 132 or bytes.len > 4 * 1024 * 1024) return error.InvalidIccProfile;
    if (std.mem.readInt(u32, bytes[0..4], .big) != bytes.len or !std.mem.eql(u8, bytes[36..40], "acsp") or !std.mem.eql(u8, bytes[16..20], "RGB ") or !std.mem.eql(u8, bytes[20..24], "XYZ ")) return error.UnsupportedIccProfile;
    const count = std.mem.readInt(u32, bytes[128..132], .big);
    if (count > (bytes.len - 132) / 12) return error.InvalidIccProfile;
    for (0..count) |index| {
        const entry = bytes[132 + index * 12 ..][0..12];
        const offset = std.mem.readInt(u32, entry[4..8], .big);
        const length = std.mem.readInt(u32, entry[8..12], .big);
        if (offset < 128 or offset > bytes.len or length > bytes.len - offset) return error.InvalidIccProfile;
    }
}

fn linear(value: u8) f64 {
    const normalized = @as(f64, @floatFromInt(value)) / 255;
    return if (normalized <= 0.04045) normalized / 12.92 else std.math.pow(f64, (normalized + 0.055) / 1.055, 2.4);
}

pub fn convert(pixel: @import("color.zig").Color, source: Profile, destination: Profile) @import("color.zig").Color {
    if (source == destination) return pixel;
    const matrix: [3][3]f64 = if (source == .display_p3)
        .{ .{ 1.224745, -0.224904, 0 }, .{ -0.042058, 1.042081, 0 }, .{ -0.019642, -0.078655, 1.098537 } }
    else
        .{ .{ 0.822593, 0.177534, 0 }, .{ 0.033200, 0.966783, 0 }, .{ 0.017085, 0.072396, 0.910302 } };
    const channels = [3]f64{ linear(pixel.red), linear(pixel.green), linear(pixel.blue) };
    var result = pixel;
    inline for (.{ "red", "green", "blue" }, 0..) |field, index| {
        const mapped = std.math.clamp(matrix[index][0] * channels[0] + matrix[index][1] * channels[1] + matrix[index][2] * channels[2], 0, 1);
        const encoded = if (mapped <= 0.0031308) mapped * 12.92 else 1.055 * std.math.pow(f64, mapped, 1.0 / 2.4) - 0.055;
        @field(result, field) = @intFromFloat(@round(encoded * 255));
    }
    return result;
}

test "profile validation and known RGB conversion preserve alpha" {
    try std.testing.expectError(error.InvalidIccProfile, validate("acsp"));
    const color = @import("color.zig").Color.rgba(130, 90, 60, 123);
    const converted = convert(color, .srgb, .display_p3);
    const restored = convert(converted, .display_p3, .srgb);
    try std.testing.expectEqual(color.alpha, converted.alpha);
    try std.testing.expectApproxEqAbs(@as(f64, color.red), @as(f64, restored.red), 2);
}
