const std = @import("std");

pub const TabletButton = enum { secondary, eraser, undo };

pub fn resourceDpi(resources: []const u8) u32 {
    var lines = std.mem.tokenizeScalar(u8, resources, '\n');
    while (lines.next()) |line| {
        const key = "Xft.dpi:";
        if (!std.mem.startsWith(u8, line, key)) continue;
        const value = std.fmt.parseFloat(f64, std.mem.trim(u8, line[key.len..], " \t\r")) catch continue;
        if (std.math.isFinite(value)) return @intFromFloat(@round(std.math.clamp(value, 96, 384)));
    }
    return 96;
}

pub fn logical(pixel: i32, dpi: u32) i32 {
    return @intCast(@divTrunc(@as(i64, pixel) * 96, @max(dpi, 96)));
}

pub fn physical(pixel: i32, dpi: u32) i32 {
    return @intCast(@divTrunc(@as(i64, pixel) * @max(dpi, 96) + 48, 96));
}

pub fn pressure(value: u32, present: bool) f64 {
    return if (present) @as(f64, @floatFromInt(@min(value, 1024))) / 1024 else 1;
}

test "DPI conversion keeps logical hit targets and tablet pressure bounded" {
    try std.testing.expectEqual(144, resourceDpi("Xft.antialias: 1\nXft.dpi:\t144.0\n"));
    try std.testing.expectEqual(96, resourceDpi("Xft.dpi: nan"));
    try std.testing.expectEqual(384, resourceDpi("Xft.dpi: 800"));
    for ([_]u32{ 96, 120, 144, 192, 240, 288 }) |dpi| {
        for ([_]i32{ 0, 24, 240, 1100 }) |pixel| try std.testing.expect(@abs(logical(physical(pixel, dpi), dpi) - pixel) <= 1);
    }
    try std.testing.expectEqual(@as(f64, 0), pressure(0, true));
    try std.testing.expectEqual(@as(f64, 0.5), pressure(512, true));
    try std.testing.expectEqual(@as(f64, 1), pressure(2048, true));
    try std.testing.expectEqual(@as(f64, 1), pressure(0, false));
}

test {
    _ = @import("xinput.zig");
}
