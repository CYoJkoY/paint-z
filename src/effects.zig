const std = @import("std");
const Surface = @import("surface.zig").Surface;
const tile_side = @import("surface.zig").tile_side;
const Color = @import("color.zig").Color;
const Selection = @import("selection.zig").Selection;

pub const Kind = enum { invert, grayscale, sepia, brightness, contrast, saturation, hue, gamma, levels, curves, threshold, posterize, noise, vignette, box_blur, gaussian_blur, sharpen, emboss, edge, pixelate };
pub const CurvePoint = struct { input: u8, output: u8 };
pub const Channel = enum { rgb, red, green, blue };
pub const Options = struct { amount: f64 = 0, radius: u8 = 2, seed: u64 = 1, black: u8 = 0, white: u8 = 255, gamma: f64 = 1, channel: Channel = .rgb, curve: []const CurvePoint = &.{ .{ .input = 0, .output = 0 }, .{ .input = 255, .output = 255 } } };
pub const Stage = struct { kind: Kind, options: Options = .{} };

pub const Histogram = struct { red: [256]u64 = @splat(0), green: [256]u64 = @splat(0), blue: [256]u64 = @splat(0), luminance: [256]u64 = @splat(0), total_weight: u64 = 0 };

pub fn curveTable(points: []const CurvePoint) ![256]u8 {
    if (points.len < 2 or points.len > 32 or points[0].input != 0 or points[points.len - 1].input != 255) return error.InvalidCurve;
    for (points[0 .. points.len - 1], points[1..]) |first, next| if (first.input >= next.input) return error.InvalidCurve;
    var intervals: [31]f64 = undefined;
    var secants: [31]f64 = undefined;
    var tangents: [32]f64 = @splat(0);
    for (points[0 .. points.len - 1], 0..) |point, index| {
        intervals[index] = @floatFromInt(points[index + 1].input - point.input);
        secants[index] = @as(f64, @floatFromInt(@as(i16, points[index + 1].output) - point.output)) / intervals[index];
    }
    if (points.len == 2) {
        tangents[0] = secants[0];
        tangents[1] = secants[0];
    } else {
        tangents[0] = endpointTangent(intervals[0], intervals[1], secants[0], secants[1]);
        tangents[points.len - 1] = endpointTangent(intervals[points.len - 2], intervals[points.len - 3], secants[points.len - 2], secants[points.len - 3]);
        for (1..points.len - 1) |index| {
            const previous = secants[index - 1];
            const next = secants[index];
            if (previous * next <= 0) continue;
            const previous_weight = 2 * intervals[index] + intervals[index - 1];
            const next_weight = intervals[index] + 2 * intervals[index - 1];
            tangents[index] = (previous_weight + next_weight) / (previous_weight / previous + next_weight / next);
        }
    }
    var table: [256]u8 = undefined;
    for (points[0 .. points.len - 1], 0..) |first, segment| {
        const next = points[segment + 1];
        const span = intervals[segment];
        for (first.input..@as(usize, next.input) + 1) |index| {
            const t = @as(f64, @floatFromInt(index - first.input)) / span;
            const t_squared = t * t;
            const t_cubed = t_squared * t;
            const value = (2 * t_cubed - 3 * t_squared + 1) * @as(f64, @floatFromInt(first.output)) +
                (t_cubed - 2 * t_squared + t) * span * tangents[segment] +
                (-2 * t_cubed + 3 * t_squared) * @as(f64, @floatFromInt(next.output)) +
                (t_cubed - t_squared) * span * tangents[segment + 1];
            table[index] = byte(value);
        }
    }
    return table;
}

fn endpointTangent(first_interval: f64, second_interval: f64, first_secant: f64, second_secant: f64) f64 {
    var tangent = ((2 * first_interval + second_interval) * first_secant - first_interval * second_secant) / (first_interval + second_interval);
    if (tangent * first_secant <= 0) return 0;
    if (first_secant * second_secant < 0 and @abs(tangent) > 3 * @abs(first_secant)) tangent = 3 * first_secant;
    return tangent;
}

pub fn histogram(source: Surface, selection: ?*const Selection) !Histogram {
    if (selection) |mask| if (mask.mask.width != source.width or mask.mask.height != source.height) return error.DimensionMismatch;
    var result: Histogram = .{};
    for (source.tiles, 0..) |source_tile, tile_index| {
        const pixels = source_tile orelse continue;
        const mask_pixels = if (selection) |mask| mask.mask.tiles[tile_index] else null;
        if (selection != null and mask_pixels == null) continue;
        const tile_column = tile_index % source.columns;
        const tile_row = tile_index / source.columns;
        const left = tile_column * tile_side;
        const top = tile_row * tile_side;
        const width = @min(tile_side, @as(usize, source.width) - left);
        const height = @min(tile_side, @as(usize, source.height) - top);
        for (0..height) |row| for (0..width) |column| {
            const pixel = pixels.pixels[row * tile_side + column];
            const coverage: u8 = if (mask_pixels) |mask| mask.pixels[row * tile_side + column].alpha else 255;
            const weight: u64 = if (coverage == 255) pixel.alpha else @as(u64, pixel.alpha) * coverage / 255;
            if (weight == 0) continue;
            result.red[pixel.red] += weight;
            result.green[pixel.green] += weight;
            result.blue[pixel.blue] += weight;
            const luminance: u8 = @intFromFloat(@round(0.2126 * @as(f64, @floatFromInt(pixel.red)) + 0.7152 * @as(f64, @floatFromInt(pixel.green)) + 0.0722 * @as(f64, @floatFromInt(pixel.blue))));
            result.luminance[luminance] += weight;
            result.total_weight += weight;
        };
    }
    return result;
}

pub fn pipeline(source: Surface, stages: []const Stage, selection: ?*const Selection) !Surface {
    if (stages.len > 64) return error.TooManyEffects;
    var result = try source.clone();
    errdefer result.deinit();
    for (stages) |stage| {
        const replacement = try apply(result, stage.kind, stage.options, selection);
        result.deinit();
        result = replacement;
    }
    return result;
}

fn byte(value: f64) u8 {
    return @intFromFloat(@round(std.math.clamp(value, 0, 255)));
}

pub fn mix(first: Color, second: Color, weight: u8) Color {
    if (weight == 0) return first;
    if (weight == 255) return second;
    const fraction = @as(f64, @floatFromInt(weight)) / 255;
    const alpha = @as(f64, @floatFromInt(first.alpha)) * (1 - fraction) + @as(f64, @floatFromInt(second.alpha)) * fraction;
    if (alpha == 0) return .transparent;
    var result: Color = .{ .alpha = byte(alpha) };
    inline for (.{ "red", "green", "blue" }) |field| @field(result, field) = byte((@as(f64, @floatFromInt(@as(u32, @field(first, field)) * first.alpha)) * (1 - fraction) + @as(f64, @floatFromInt(@as(u32, @field(second, field)) * second.alpha)) * fraction) / alpha);
    return result;
}

fn convolve(source: Surface, horizontal: i32, vertical: i32, kind: Kind, radius: u8, amount: f64) Color {
    const reach: i32 = if (kind == .box_blur or kind == .gaussian_blur) radius else 1;
    var alpha: f64 = 0;
    var channels: [3]f64 = @splat(0);
    var total: f64 = 0;
    var offset_vertical: i32 = -reach;
    while (offset_vertical <= reach) : (offset_vertical += 1) {
        var offset_horizontal: i32 = -reach;
        while (offset_horizontal <= reach) : (offset_horizontal += 1) {
            const sample = source.get(std.math.clamp(horizontal + offset_horizontal, 0, @as(i32, @intCast(source.width)) - 1), std.math.clamp(vertical + offset_vertical, 0, @as(i32, @intCast(source.height)) - 1));
            const center = offset_horizontal == 0 and offset_vertical == 0;
            const weight: f64 = switch (kind) {
                .gaussian_blur => @exp(-@as(f64, @floatFromInt(offset_horizontal * offset_horizontal + offset_vertical * offset_vertical)) / @max(0.5, @as(f64, @floatFromInt(radius)) * @as(f64, @floatFromInt(radius)) / 2)),
                .sharpen => if (center) 1 + 8 * amount else -amount,
                .edge => if (center) 8 else -1,
                .emboss => @floatFromInt(offset_horizontal + offset_vertical),
                else => 1,
            };
            alpha += @as(f64, @floatFromInt(sample.alpha)) * weight;
            inline for (.{ "red", "green", "blue" }, 0..) |field, index| channels[index] += @as(f64, @floatFromInt(@as(u32, @field(sample, field)) * sample.alpha)) * weight;
            total += weight;
        }
    }
    const original = source.get(horizontal, vertical);
    if (kind == .edge or kind == .emboss) {
        var result = original;
        inline for (.{ "red", "green", "blue" }, 0..) |field, index| @field(result, field) = byte(channels[index] / 255 + (if (kind == .emboss) @as(f64, 128) else 0));
        return result;
    }
    if (alpha <= 0) return .transparent;
    var result: Color = .{ .alpha = if (kind == .sharpen) original.alpha else byte(alpha / total) };
    inline for (.{ "red", "green", "blue" }, 0..) |field, index| @field(result, field) = byte(channels[index] / alpha);
    return result;
}

pub fn levelsTable(black: u8, white: u8, gamma: f64) ![256]u8 {
    if (black >= white or !std.math.isFinite(gamma) or gamma <= 0 or gamma > 10) return error.InvalidEffectOptions;
    var table: [256]u8 = undefined;
    const span: f64 = @floatFromInt(white - black);
    for (&table, 0..) |*value, index| {
        const distance: f64 = @floatFromInt(std.math.clamp(index, black, white) - black);
        value.* = byte(255 * std.math.pow(f64, distance / span, 1 / gamma));
    }
    return table;
}

fn applyPointwise(source: Surface, kind: Kind, options: Options, selection: ?*const Selection, table: *const [256]u8) !Surface {
    var result = try source.clone();
    errdefer result.deinit();
    const hue_angle = options.amount * std.math.pi / 180;
    const hue_cosine = @cos(hue_angle);
    const hue_sine = @sin(hue_angle);
    for (source.tiles, 0..) |source_tile, tile_index| {
        const present = source_tile orelse continue;
        const mask_tile = if (selection) |mask| mask.mask.tiles[tile_index] else null;
        if (selection != null and mask_tile == null) continue;
        const tile_column = tile_index % source.columns;
        const tile_row = tile_index / source.columns;
        const left = tile_column * tile_side;
        const top = tile_row * tile_side;
        const width = @min(tile_side, @as(usize, source.width) - left);
        const height = @min(tile_side, @as(usize, source.height) - top);
        for (0..height) |row| {
            const source_row = present.pixels[row * tile_side ..][0..width];
            const output_row = try result.rowSlice(tile_index, row, 0, width);
            for (source_row, output_row, 0..) |original, *output, column| {
                const coverage = if (mask_tile) |mask| mask.pixels[row * tile_side + column].alpha else 255;
                if (coverage == 0) continue;
                var value = original;
                const red: f64 = @floatFromInt(original.red);
                const green: f64 = @floatFromInt(original.green);
                const blue: f64 = @floatFromInt(original.blue);
                const luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue;
                switch (kind) {
                    .curves, .levels => inline for (.{ "red", "green", "blue" }) |field| {
                        if (kind == .levels or options.channel == .rgb or std.mem.eql(u8, @tagName(options.channel), field)) @field(value, field) = table.*[@field(original, field)];
                    },
                    .invert => {
                        value.red = 255 - original.red;
                        value.green = 255 - original.green;
                        value.blue = 255 - original.blue;
                    },
                    .grayscale => {
                        value.red = byte(luminance);
                        value.green = value.red;
                        value.blue = value.red;
                    },
                    .sepia => {
                        value.red = byte(0.393 * red + 0.769 * green + 0.189 * blue);
                        value.green = byte(0.349 * red + 0.686 * green + 0.168 * blue);
                        value.blue = byte(0.272 * red + 0.534 * green + 0.131 * blue);
                    },
                    .hue => {
                        value.red = byte((0.213 + hue_cosine * 0.787 - hue_sine * 0.213) * red + (0.715 - hue_cosine * 0.715 - hue_sine * 0.715) * green + (0.072 - hue_cosine * 0.072 + hue_sine * 0.928) * blue);
                        value.green = byte((0.213 - hue_cosine * 0.213 + hue_sine * 0.143) * red + (0.715 + hue_cosine * 0.285 + hue_sine * 0.140) * green + (0.072 - hue_cosine * 0.072 - hue_sine * 0.283) * blue);
                        value.blue = byte((0.213 - hue_cosine * 0.213 - hue_sine * 0.787) * red + (0.715 - hue_cosine * 0.715 + hue_sine * 0.715) * green + (0.072 + hue_cosine * 0.928 + hue_sine * 0.072) * blue);
                    },
                    else => inline for (.{ "red", "green", "blue" }) |field| {
                        const channel: f64 = @floatFromInt(@field(original, field));
                        @field(value, field) = byte(switch (kind) {
                            .brightness => channel + options.amount,
                            .contrast => (channel - 127.5) * @max(0, 1 + options.amount / 100) + 127.5,
                            .saturation => luminance + (channel - luminance) * @max(0, options.amount),
                            .gamma => 255 * std.math.pow(f64, channel / 255, 1 / options.amount),
                            .threshold => if (luminance >= options.amount) @as(f64, 255) else 0,
                            .posterize => @round(channel / 255 * (options.amount - 1)) * 255 / (options.amount - 1),
                            else => unreachable,
                        });
                    },
                }
                output.* = mix(original, value, coverage);
            }
        }
    }
    return result;
}

fn applyVignette(source: Surface, options: Options, selection: ?*const Selection) !Surface {
    var result = try source.clone();
    errdefer result.deinit();
    for (source.tiles, 0..) |source_tile, tile_index| {
        const present = source_tile orelse continue;
        const mask_tile = if (selection) |mask| mask.mask.tiles[tile_index] else null;
        if (selection != null and mask_tile == null) continue;
        const tile_column = tile_index % source.columns;
        const tile_row = tile_index / source.columns;
        const left = tile_column * tile_side;
        const top = tile_row * tile_side;
        const width = @min(tile_side, @as(usize, source.width) - left);
        const height = @min(tile_side, @as(usize, source.height) - top);
        for (0..height) |row| {
            const normalized_vertical = (@as(f64, @floatFromInt(top + row)) + 0.5) / @as(f64, @floatFromInt(source.height)) * 2 - 1;
            const vertical_squared = normalized_vertical * normalized_vertical;
            const source_row = present.pixels[row * tile_side ..][0..width];
            const output_row = try result.rowSlice(tile_index, row, 0, width);
            for (source_row, output_row, 0..) |original, *output, column| {
                const coverage = if (mask_tile) |mask| mask.pixels[row * tile_side + column].alpha else 255;
                if (coverage == 0) continue;
                const normalized_horizontal = (@as(f64, @floatFromInt(left + column)) + 0.5) / @as(f64, @floatFromInt(source.width)) * 2 - 1;
                const factor = @max(0, 1 - options.amount * (normalized_horizontal * normalized_horizontal + vertical_squared));
                const value = Color.rgba(
                    byte(@as(f64, @floatFromInt(original.red)) * factor),
                    byte(@as(f64, @floatFromInt(original.green)) * factor),
                    byte(@as(f64, @floatFromInt(original.blue)) * factor),
                    original.alpha,
                );
                output.* = mix(original, value, coverage);
            }
        }
    }
    return result;
}

pub fn apply(source: Surface, kind: Kind, options: Options, selection: ?*const Selection) !Surface {
    const table: [256]u8 = switch (kind) {
        .curves => try curveTable(options.curve),
        .levels => try levelsTable(options.black, options.white, options.gamma),
        else => undefined,
    };
    if (!std.math.isFinite(options.amount) or @abs(options.amount) > 1000 or options.radius == 0 or options.radius > 32) return error.InvalidEffectOptions;
    if (selection) |mask| if (mask.mask.width != source.width or mask.mask.height != source.height) return error.DimensionMismatch;
    if (kind == .vignette) return applyVignette(source, options, selection);
    if (kind == .gamma and (options.amount <= 0 or options.amount > 10)) return error.InvalidEffectOptions;
    if (kind == .posterize and (options.amount < 2 or options.amount > 256)) return error.InvalidEffectOptions;
    if (switch (kind) {
        .curves, .levels, .invert, .grayscale, .sepia, .brightness, .contrast, .saturation, .hue, .gamma, .threshold, .posterize => true,
        else => false,
    }) return applyPointwise(source, kind, options, selection, &table);
    var result = try source.clone();
    errdefer result.deinit();
    var generator: std.Random.DefaultPrng = .init(options.seed);
    const random = generator.random();
    for (0..source.height) |row| for (0..source.width) |column| {
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        const coverage = if (selection) |mask| mask.coverage(horizontal, vertical) else 255;
        if (coverage == 0) continue;
        const original = source.get(horizontal, vertical);
        var value = original;
        const red: f64 = @floatFromInt(original.red);
        const green: f64 = @floatFromInt(original.green);
        const blue: f64 = @floatFromInt(original.blue);
        const luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue;
        switch (kind) {
            .curves, .levels => {
                inline for (.{ "red", "green", "blue" }) |field| {
                    if (kind == .levels or options.channel == .rgb or std.mem.eql(u8, @tagName(options.channel), field)) @field(value, field) = table[@field(original, field)];
                }
            },
            .invert => {
                value.red = 255 - original.red;
                value.green = 255 - original.green;
                value.blue = 255 - original.blue;
            },
            .grayscale => {
                value.red = byte(luminance);
                value.green = value.red;
                value.blue = value.red;
            },
            .sepia => {
                value.red = byte(0.393 * red + 0.769 * green + 0.189 * blue);
                value.green = byte(0.349 * red + 0.686 * green + 0.168 * blue);
                value.blue = byte(0.272 * red + 0.534 * green + 0.131 * blue);
            },
            .hue => {
                const angle = options.amount * std.math.pi / 180;
                const cosine = @cos(angle);
                const sine = @sin(angle);
                value.red = byte((0.213 + cosine * 0.787 - sine * 0.213) * red + (0.715 - cosine * 0.715 - sine * 0.715) * green + (0.072 - cosine * 0.072 + sine * 0.928) * blue);
                value.green = byte((0.213 - cosine * 0.213 + sine * 0.143) * red + (0.715 + cosine * 0.285 + sine * 0.140) * green + (0.072 - cosine * 0.072 - sine * 0.283) * blue);
                value.blue = byte((0.213 - cosine * 0.213 - sine * 0.787) * red + (0.715 - cosine * 0.715 + sine * 0.715) * green + (0.072 + cosine * 0.928 + sine * 0.072) * blue);
            },
            .box_blur, .gaussian_blur, .sharpen, .edge, .emboss => value = convolve(source, horizontal, vertical, kind, options.radius, options.amount),
            .pixelate => value = source.get(@intCast(column / options.radius * options.radius), @intCast(row / options.radius * options.radius)),
            .vignette => unreachable,
            else => inline for (.{ "red", "green", "blue" }) |field| {
                const channel: f64 = @floatFromInt(@field(original, field));
                @field(value, field) = byte(switch (kind) {
                    .brightness => channel + options.amount,
                    .contrast => (channel - 127.5) * @max(0, 1 + options.amount / 100) + 127.5,
                    .saturation => luminance + (channel - luminance) * @max(0, options.amount),
                    .gamma => 255 * std.math.pow(f64, channel / 255, 1 / options.amount),
                    .threshold => if (luminance >= options.amount) @as(f64, 255) else 0,
                    .posterize => @round(channel / 255 * (options.amount - 1)) * 255 / (options.amount - 1),
                    .noise => channel + (random.float(f64) * 2 - 1) * options.amount,
                    else => unreachable,
                });
            },
        }
        try result.set(horizontal, vertical, mix(original, value, coverage));
    };
    return result;
}

test "effect pipeline preserves source, selection and alpha; seeded noise repeats" {
    var source = try Surface.init(std.testing.allocator, 3, 1);
    defer source.deinit();
    try source.set(0, 0, Color.rgba(255, 0, 0, 128));
    var selection = try Selection.init(std.testing.allocator, 3, 1);
    defer selection.deinit();
    try selection.mask.set(0, 0, .white);
    var inverted = try apply(source, .invert, .{}, &selection);
    defer inverted.deinit();
    try std.testing.expect(inverted.get(0, 0).eql(Color.rgba(0, 255, 255, 128)));
    try std.testing.expect(source.get(0, 0).eql(Color.rgba(255, 0, 0, 128)));
    try std.testing.expect(inverted.get(1, 0).eql(.transparent));
    var blurred = try apply(source, .gaussian_blur, .{ .radius = 1 }, null);
    defer blurred.deinit();
    try std.testing.expectEqual(255, blurred.get(1, 0).red);
    for (std.enums.values(Kind)) |kind| {
        var output = try apply(source, kind, .{ .amount = 2, .radius = 1 }, null);
        defer output.deinit();
    }
    var first = try apply(source, .noise, .{ .amount = 20 }, null);
    defer first.deinit();
    var second = try apply(source, .noise, .{ .amount = 20 }, null);
    defer second.deinit();
    try std.testing.expect(first.get(0, 0).eql(second.get(0, 0)));
}

test "pointwise effects preserve tile boundaries and selection coverage" {
    var source = try Surface.init(std.testing.allocator, 65, 34);
    defer source.deinit();
    for (0..source.height) |row| for (0..source.width) |column| {
        try source.set(@intCast(column), @intCast(row), Color.rgba(@truncate(20 + column), @truncate(40 + row), @truncate(80 + column + row), @truncate(64 + (column * 3 + row * 5) % 192)));
    };
    var selection = try Selection.init(std.testing.allocator, source.width, source.height);
    defer selection.deinit();
    try selection.mask.set(0, 0, .{ .alpha = 255 });
    try selection.mask.set(31, 1, .{ .alpha = 128 });
    try selection.mask.set(32, 0, .{ .alpha = 64 });
    try selection.mask.set(64, 33, .{ .alpha = 192 });
    var adjusted = try apply(source, .brightness, .{ .amount = 20 }, &selection);
    defer adjusted.deinit();
    for (0..source.height) |row| for (0..source.width) |column| {
        const original = source.get(@intCast(column), @intCast(row));
        const value = Color.rgba(byte(@as(f64, @floatFromInt(original.red)) + 20), byte(@as(f64, @floatFromInt(original.green)) + 20), byte(@as(f64, @floatFromInt(original.blue)) + 20), original.alpha);
        const expected = mix(original, value, selection.coverage(@intCast(column), @intCast(row)));
        try std.testing.expectEqual(expected, adjusted.get(@intCast(column), @intCast(row)));
    };
    var inverted = try apply(source, .invert, .{}, null);
    defer inverted.deinit();
    for ([_][2]i32{ .{ 0, 0 }, .{ 31, 1 }, .{ 32, 0 }, .{ 64, 33 } }) |point| {
        const original = source.get(point[0], point[1]);
        try std.testing.expectEqual(Color.rgba(255 - original.red, 255 - original.green, 255 - original.blue, original.alpha), inverted.get(point[0], point[1]));
    }
}

test "vignette attenuation matches the per-channel reference" {
    const width = 65;
    const height = 34;
    const amount = 0.75;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    var selection = try Selection.init(std.testing.allocator, width, height);
    defer selection.deinit();
    for (0..height) |row| for (0..width) |column| {
        try source.set(@intCast(column), @intCast(row), Color.rgba(@truncate(20 + column * 17), @truncate(40 + row * 23), @truncate(80 + column * 11 + row * 7), 200));
        try selection.mask.set(@intCast(column), @intCast(row), .{ .alpha = @truncate((column * 41 + row * 29) % 256) });
    };
    var adjusted = try apply(source, .vignette, .{ .amount = amount }, &selection);
    defer adjusted.deinit();
    for (0..height) |row| for (0..width) |column| {
        const original = source.get(@intCast(column), @intCast(row));
        const horizontal = (@as(f64, @floatFromInt(column)) + 0.5) / @as(f64, width) * 2 - 1;
        const vertical = (@as(f64, @floatFromInt(row)) + 0.5) / @as(f64, height) * 2 - 1;
        const factor = @max(0, 1 - amount * (std.math.pow(f64, horizontal, 2) + std.math.pow(f64, vertical, 2)));
        const vignette = Color.rgba(byte(@as(f64, @floatFromInt(original.red)) * factor), byte(@as(f64, @floatFromInt(original.green)) * factor), byte(@as(f64, @floatFromInt(original.blue)) * factor), original.alpha);
        const coverage = selection.coverage(@intCast(column), @intCast(row));
        const expected = mix(original, vignette, coverage);
        try std.testing.expectEqual(expected, adjusted.get(@intCast(column), @intCast(row)));
    };
}

test "levels map black and white points with gamma and respect the selection" {
    var source = try Surface.init(std.testing.allocator, 4, 1);
    defer source.deinit();
    try source.set(0, 0, Color.rgba(0, 0, 0, 255));
    try source.set(1, 0, Color.rgba(64, 64, 64, 255));
    try source.set(2, 0, Color.rgba(192, 192, 192, 255));
    try source.set(3, 0, Color.rgba(255, 255, 255, 255));
    var selection = try Selection.init(std.testing.allocator, 4, 1);
    defer selection.deinit();
    try selection.mask.set(0, 0, .white);
    try selection.mask.set(1, 0, .white);
    var adjusted = try apply(source, .levels, .{ .black = 64, .white = 192, .gamma = 1 }, &selection);
    defer adjusted.deinit();
    try std.testing.expectEqual(@as(u8, 0), adjusted.get(1, 0).red);
    try std.testing.expectEqual(@as(u8, 192), adjusted.get(2, 0).red);
    try std.testing.expectEqual(@as(u8, 255), adjusted.get(3, 0).red);
    try std.testing.expectError(error.InvalidEffectOptions, apply(source, .levels, .{ .black = 200, .white = 100 }, null));
}

test "levels lookup clips the input range before gamma" {
    const lookup = try levelsTable(32, 224, 2);
    try std.testing.expectEqual(@as(u8, 0), lookup[31]);
    try std.testing.expectEqual(@as(u8, 128), lookup[80]);
    try std.testing.expectEqual(@as(u8, 255), lookup[225]);
    try std.testing.expectError(error.InvalidEffectOptions, levelsTable(32, 32, 1));
    try std.testing.expectError(error.InvalidEffectOptions, levelsTable(0, 255, 0));
}

test "histogram weights visible alpha and selected coverage" {
    var source = try Surface.init(std.testing.allocator, 2, 1);
    defer source.deinit();
    try source.set(0, 0, Color.rgba(200, 20, 10, 128));
    try source.set(1, 0, Color.rgba(200, 20, 10, 255));
    var selection = try Selection.init(std.testing.allocator, 2, 1);
    defer selection.deinit();
    try selection.mask.set(0, 0, .white);
    const stats = try histogram(source, &selection);
    try std.testing.expectEqual(@as(u64, 128), stats.total_weight);
    try std.testing.expectEqual(@as(u64, 128), stats.red[200]);
    try std.testing.expectEqual(@as(u64, 128), stats.luminance[58]);
}

test "histogram reads selection coverage per tile and skips unselected tiles" {
    var source = try Surface.init(std.testing.allocator, 64, 32);
    defer source.deinit();
    try source.fill(.{ .red = 90, .green = 90, .blue = 90, .alpha = 255 });
    var selection = try Selection.init(std.testing.allocator, 64, 32);
    defer selection.deinit();
    try selection.mask.set(33, 4, .{ .alpha = 255 });
    try selection.mask.set(40, 4, .{ .alpha = 255 });
    try selection.mask.set(41, 4, .{ .alpha = 51 });
    const stats = try histogram(source, &selection);
    try std.testing.expectEqual(@as(u64, 255 + 255 + 51), stats.total_weight);
    try std.testing.expectEqual(@as(u64, 255 + 255 + 51), stats.red[90]);
    try std.testing.expectEqual(@as(u64, 255 + 255 + 51), stats.luminance[90]);
}

test "curves interpolate control points and isolate selected channels" {
    var source = try Surface.init(std.testing.allocator, 1, 1);
    defer source.deinit();
    try source.set(0, 0, Color.rgba(64, 128, 192, 77));
    const points = [_]CurvePoint{ .{ .input = 0, .output = 0 }, .{ .input = 128, .output = 200 }, .{ .input = 255, .output = 255 } };
    var adjusted = try apply(source, .curves, .{ .curve = &points, .channel = .red }, null);
    defer adjusted.deinit();
    try std.testing.expect(adjusted.get(0, 0).red > 100 and adjusted.get(0, 0).red < 200);
    try std.testing.expectEqual(@as(u8, 128), adjusted.get(0, 0).green);
    try std.testing.expectEqual(@as(u8, 77), adjusted.get(0, 0).alpha);
    const table = try curveTable(&points);
    for (table[0..128], table[1..129]) |left, right| try std.testing.expect(left <= right);
    try std.testing.expectEqual(@as(u8, 0), table[0]);
    try std.testing.expectEqual(@as(u8, 255), table[255]);
    const local_reversal = [_]CurvePoint{ .{ .input = 0, .output = 0 }, .{ .input = 64, .output = 180 }, .{ .input = 128, .output = 90 }, .{ .input = 255, .output = 255 } };
    const reversal_table = try curveTable(&local_reversal);
    for (reversal_table[64..128], reversal_table[65..129]) |left, right| try std.testing.expect(left >= right);
    try std.testing.expectError(error.InvalidCurve, curveTable(&.{}));
}
