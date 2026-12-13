const std = @import("std");
const Surface = @import("surface.zig").Surface;
const Document = @import("document.zig").Document;
const Color = @import("color.zig").Color;
const Rect = @import("tools.zig").Rect;

pub const Filter = enum { nearest, bilinear };
pub const Operation = union(enum) {
    resize: struct { width: u32, height: u32, filter: Filter = .bilinear },
    crop: Rect,
    flip_horizontal,
    flip_vertical,
    rotate_clockwise,
};

fn sampleBilinear(source: Surface, horizontal: f64, vertical: f64) Color {
    const clamped_horizontal = std.math.clamp(horizontal, 0, @as(f64, @floatFromInt(source.width - 1)));
    const clamped_vertical = std.math.clamp(vertical, 0, @as(f64, @floatFromInt(source.height - 1)));
    const column: i32 = @intFromFloat(@floor(clamped_horizontal));
    const row: i32 = @intFromFloat(@floor(clamped_vertical));
    const fraction_horizontal = clamped_horizontal - @floor(clamped_horizontal);
    const fraction_vertical = clamped_vertical - @floor(clamped_vertical);
    const samples = [_]Color{ source.get(column, row), source.get(@min(column + 1, @as(i32, @intCast(source.width)) - 1), row), source.get(column, @min(row + 1, @as(i32, @intCast(source.height)) - 1)), source.get(@min(column + 1, @as(i32, @intCast(source.width)) - 1), @min(row + 1, @as(i32, @intCast(source.height)) - 1)) };
    const weights = [_]f64{ (1 - fraction_horizontal) * (1 - fraction_vertical), fraction_horizontal * (1 - fraction_vertical), (1 - fraction_horizontal) * fraction_vertical, fraction_horizontal * fraction_vertical };
    var alpha: f64 = 0;
    for (samples, weights) |sample, weight| alpha += @as(f64, @floatFromInt(sample.alpha)) * weight;
    if (alpha == 0) return .transparent;
    var result: Color = .{ .alpha = @intFromFloat(@round(alpha)) };
    inline for (.{ "red", "green", "blue" }) |field| {
        var total: f64 = 0;
        for (samples, weights) |sample, weight| total += @as(f64, @floatFromInt(@as(u32, @field(sample, field)) * sample.alpha)) * weight;
        @field(result, field) = @intFromFloat(@round(std.math.clamp(total / alpha, 0, 255)));
    }
    return result;
}

pub fn surface(source: Surface, operation: Operation) !Surface {
    var width = source.width;
    var height = source.height;
    switch (operation) {
        .resize => |resize| {
            width = resize.width;
            height = resize.height;
        },
        .crop => |bounds| {
            const new_width = @as(i64, bounds.right) - bounds.left;
            const new_height = @as(i64, bounds.bottom) - bounds.top;
            if (new_width <= 0 or new_height <= 0 or new_width > 32768 or new_height > 32768) return error.InvalidRectangle;
            width = @intCast(new_width);
            height = @intCast(new_height);
        },
        .rotate_clockwise => {
            width = source.height;
            height = source.width;
        },
        else => {},
    }
    var result = try Surface.init(source.allocator, width, height);
    errdefer result.deinit();
    for (0..height) |row| for (0..width) |column| {
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        const value = switch (operation) {
            .resize => |resize| value: {
                const mapped_horizontal = (@as(f64, @floatFromInt(column)) + 0.5) * @as(f64, @floatFromInt(source.width)) / @as(f64, @floatFromInt(width)) - 0.5;
                const mapped_vertical = (@as(f64, @floatFromInt(row)) + 0.5) * @as(f64, @floatFromInt(source.height)) / @as(f64, @floatFromInt(height)) - 0.5;
                break :value if (resize.filter == .bilinear) sampleBilinear(source, mapped_horizontal, mapped_vertical) else source.get(@intFromFloat(@round(mapped_horizontal)), @intFromFloat(@round(mapped_vertical)));
            },
            .crop => |bounds| value: {
                const mapped_horizontal = @as(i64, bounds.left) + horizontal;
                const mapped_vertical = @as(i64, bounds.top) + vertical;
                if (mapped_horizontal < 0 or mapped_horizontal >= source.width or mapped_vertical < 0 or mapped_vertical >= source.height) break :value Color.transparent;
                break :value source.get(@intCast(mapped_horizontal), @intCast(mapped_vertical));
            },
            .flip_horizontal => source.get(@as(i32, @intCast(width)) - 1 - horizontal, vertical),
            .flip_vertical => source.get(horizontal, @as(i32, @intCast(height)) - 1 - vertical),
            .rotate_clockwise => source.get(vertical, @as(i32, @intCast(source.height)) - 1 - horizontal),
        };
        try result.set(horizontal, vertical, value);
    };
    return result;
}

pub fn document(source: *Document, operation: Operation) !void {
    var working = try source.clone();
    errdefer working.deinit();
    for (working.layers.items) |*layer| {
        const replacement = try surface(layer.pixels, operation);
        layer.pixels.deinit();
        layer.pixels = replacement;
        working.width = replacement.width;
        working.height = replacement.height;
        if (layer.text) |*text| text.deinit(working.allocator);
        layer.text = null;
    }
    if (working.selection) |*selection| {
        const replacement = try surface(selection.mask, operation);
        selection.mask.deinit();
        selection.mask = replacement;
    }
    source.deinit();
    source.* = working;
}

test "rotation, crop padding, and alpha-correct bilinear resize" {
    var original = try Surface.init(std.testing.allocator, 2, 1);
    defer original.deinit();
    try original.set(0, 0, Color.rgba(255, 0, 0, 255));
    var resized = try surface(original, .{ .resize = .{ .width = 3, .height = 1 } });
    defer resized.deinit();
    try std.testing.expectEqual(255, resized.get(1, 0).red);
    try std.testing.expectEqual(128, resized.get(1, 0).alpha);
    var rotated = try surface(original, .rotate_clockwise);
    defer rotated.deinit();
    try std.testing.expectEqual(1, rotated.width);
    try std.testing.expectEqual(2, rotated.height);
    try std.testing.expect(rotated.get(0, 0).eql(original.get(0, 0)));
    var cropped = try surface(original, .{ .crop = .{ .left = -1, .top = 0, .right = 2, .bottom = 1 } });
    defer cropped.deinit();
    try std.testing.expect(cropped.get(0, 0).eql(.transparent));
    try std.testing.expect(cropped.get(1, 0).eql(original.get(0, 0)));
}
