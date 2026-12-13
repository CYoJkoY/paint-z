const std = @import("std");
const color = @import("color.zig");
const Color = color.Color;

pub const Mode = enum(u8) {
    normal,
    multiply,
    additive,
    color_burn,
    color_dodge,
    reflect,
    glow,
    overlay,
    difference,
    negation,
    lighten,
    darken,
    screen,
    xor,
    hard_light,
    soft_light,
    exclusion,
    subtract,
    divide,
    linear_burn,
};

fn reflect(backdrop: u32, source: u32) u32 {
    return if (source == 255) 255 else @min(255, backdrop * backdrop / (255 - source));
}

pub fn channel(mode: Mode, backdrop: u8, source: u8) u8 {
    const back: u32 = backdrop;
    const front: u32 = source;
    return @intCast(switch (mode) {
        .normal => front,
        .multiply => color.scale(back, front),
        .additive => @min(255, back + front),
        .color_burn => if (front == 0) 0 else 255 - @min(255, (255 - back) * 255 / front),
        .color_dodge => if (front == 255) 255 else @min(255, back * 255 / (255 - front)),
        .reflect => reflect(back, front),
        .glow => reflect(front, back),
        .overlay => if (back < 128) color.scale(2 * back, front) else 255 - @as(u32, color.scale(2 * (255 - back), 255 - front)),
        .difference => @max(back, front) - @min(back, front),
        .negation => 255 - @abs(255 - @as(i32, backdrop) - @as(i32, source)),
        .lighten => @max(back, front),
        .darken => @min(back, front),
        .screen => back + front - color.scale(back, front),
        .xor => back ^ front,
        .hard_light => if (front < 128) color.scale(back, 2 * front) else 255 - @as(u32, color.scale(255 - back, 2 * (255 - front))),
        .soft_light => value: {
            const background = @as(f64, @floatFromInt(back)) / 255;
            const foreground = @as(f64, @floatFromInt(front)) / 255;
            const curve = if (background <= 0.25) ((16 * background - 12) * background + 4) * background else @sqrt(background);
            const result = if (foreground <= 0.5) background - (1 - 2 * foreground) * background * (1 - background) else background + (2 * foreground - 1) * (curve - background);
            break :value @as(u32, @intFromFloat(@round(std.math.clamp(result * 255, 0, 255))));
        },
        .exclusion => back + front - 2 * @as(u32, color.scale(back, front)),
        .subtract => back - @min(back, front),
        .divide => if (front == 0) 255 else @min(255, back * 255 / front),
        .linear_burn => back + front - @min(255, back + front),
    });
}

pub fn composite(backdrop: Color, source: Color, mode: Mode, opacity: u8) Color {
    const source_alpha: u32 = color.scale(source.alpha, opacity);
    if (source_alpha == 0) return if (backdrop.alpha == 0) .transparent else backdrop;
    const back_weight: u32 = color.scale(backdrop.alpha, 255 - source_alpha);
    const overlap: u32 = color.scale(backdrop.alpha, source_alpha);
    const front_weight = source_alpha - overlap;
    const total = back_weight + source_alpha;
    var result: Color = .{ .alpha = @intCast(total) };
    inline for (.{ "red", "green", "blue" }) |field| {
        const back: u32 = @field(backdrop, field);
        const front: u32 = @field(source, field);
        @field(result, field) = @intCast((back * back_weight + front * front_weight + @as(u32, channel(mode, @intCast(back), @intCast(front))) * overlap) / total);
    }
    return result;
}

test "all fourteen modes have stable opaque reference values" {
    const expected = [_]u8{ 180, 68, 255, 30, 255, 122, 203, 136, 84, 234, 180, 96, 208, 212 };
    for (std.enums.values(Mode)[0..14], expected) |mode, value| {
        try std.testing.expectEqual(value, channel(mode, 96, 180));
        try std.testing.expect(composite(.transparent, Color.rgba(96, 180, 10, 128), mode, 255).eql(Color.rgba(96, 180, 10, 128)));
    }
}

test "source over alpha, opacity, and transparent canonicalization" {
    const result = composite(Color.rgba(255, 0, 0, 255), Color.rgba(0, 0, 255, 128), .normal, 255);
    try std.testing.expect(result.eql(Color.rgba(127, 0, 128, 255)));
    try std.testing.expect(composite(.transparent, .white, .normal, 0).eql(.transparent));
    for (std.enums.values(Mode)) |mode| {
        for (0..256) |value| {
            _ = channel(mode, @intCast(value), 0);
            _ = channel(mode, @intCast(value), 255);
        }
    }
}
