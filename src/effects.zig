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
    return histogramWithLuminance(source, selection, true);
}

pub fn histogramWithLuminance(source: Surface, selection: ?*const Selection, include_luminance: bool) !Histogram {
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
            if (include_luminance) {
                const luminance: u8 = @intFromFloat(@round(0.2126 * @as(f64, @floatFromInt(pixel.red)) + 0.7152 * @as(f64, @floatFromInt(pixel.green)) + 0.0722 * @as(f64, @floatFromInt(pixel.blue))));
                result.luminance[luminance] += weight;
            }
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

const BlurSum = struct { alpha: u32 = 0, red: u32 = 0, green: u32 = 0, blue: u32 = 0 };
const GaussianSum = struct { alpha: f64 = 0, red: f64 = 0, green: f64 = 0, blue: f64 = 0 };

fn addBlurSample(sum: *BlurSum, pixel: Color) void {
    sum.alpha += pixel.alpha;
    sum.red += @as(u32, pixel.red) * pixel.alpha;
    sum.green += @as(u32, pixel.green) * pixel.alpha;
    sum.blue += @as(u32, pixel.blue) * pixel.alpha;
}

fn subtractBlurSample(sum: *BlurSum, pixel: Color) void {
    sum.alpha -= pixel.alpha;
    sum.red -= @as(u32, pixel.red) * pixel.alpha;
    sum.green -= @as(u32, pixel.green) * pixel.alpha;
    sum.blue -= @as(u32, pixel.blue) * pixel.alpha;
}

fn addGaussianSample(sum: *GaussianSum, pixel: Color, weight: f64) void {
    sum.alpha += @as(f64, @floatFromInt(pixel.alpha)) * weight;
    sum.red += @as(f64, @floatFromInt(@as(u32, pixel.red) * pixel.alpha)) * weight;
    sum.green += @as(f64, @floatFromInt(@as(u32, pixel.green) * pixel.alpha)) * weight;
    sum.blue += @as(f64, @floatFromInt(@as(u32, pixel.blue) * pixel.alpha)) * weight;
}

fn addGaussianSum(sum: *GaussianSum, sample: GaussianSum, weight: f64) void {
    sum.alpha += sample.alpha * weight;
    sum.red += sample.red * weight;
    sum.green += sample.green * weight;
    sum.blue += sample.blue * weight;
}

fn gaussianWeight(offset: i32, radius: u8) f64 {
    const squared_radius = @as(f64, @floatFromInt(radius)) * @as(f64, @floatFromInt(radius));
    return @exp(-@as(f64, @floatFromInt(offset * offset)) / @max(0.5, squared_radius / 2));
}

fn horizontalGaussianSums(pixels: []const Color, radius: i32, weights: []const f64, sums: []GaussianSum) void {
    const width: i32 = @intCast(pixels.len);
    for (pixels, 0..) |_, column| {
        var sum: GaussianSum = .{};
        const horizontal: i32 = @intCast(column);
        if (horizontal >= radius and horizontal + radius < width) {
            const left: usize = column - @as(usize, @intCast(radius));
            for (pixels[left..][0..weights.len], weights) |pixel, weight| addGaussianSample(&sum, pixel, weight);
        } else {
            var offset: i32 = -radius;
            while (offset <= radius) : (offset += 1) {
                addGaussianSample(&sum, pixels[@intCast(std.math.clamp(horizontal + offset, 0, width - 1))], weights[@intCast(offset + radius)]);
            }
        }
        sums[column] = sum;
    }
}

fn gaussianBlur(source: Surface, radius: u8, selection: ?*const Selection) !Surface {
    const width: usize = @intCast(source.width);
    const height: usize = @intCast(source.height);
    const reach: usize = radius;
    const window = reach * 2 + 1;
    const allocator = source.allocator;
    const rows = try allocator.alloc(GaussianSum, width * window);
    defer allocator.free(rows);
    const vertical_weights = try allocator.alloc(f64, window);
    defer allocator.free(vertical_weights);
    for (vertical_weights, 0..) |*weight, index| weight.* = gaussianWeight(@as(i32, @intCast(index)) - @as(i32, @intCast(reach)), radius);
    var weight_total: f64 = 0;
    for (vertical_weights) |weight| weight_total += weight;
    const slot_order = try allocator.alloc(usize, window);
    defer allocator.free(slot_order);
    var result = try source.clone();
    errdefer result.deinit();
    const vertical_sums = try allocator.alloc(GaussianSum, width);
    defer allocator.free(vertical_sums);
    const row_pixels = try allocator.alloc(Color, width);
    defer allocator.free(row_pixels);

    var oldest_slot: usize = 0;
    for (0..window) |offset| {
        const row = if (offset < reach) 0 else @min(offset - reach, height - 1);
        const slot = offset * width;
        loadRow(source, row, row_pixels);
        horizontalGaussianSums(row_pixels, @intCast(reach), vertical_weights, rows[slot .. slot + width]);
    }

    for (0..height) |row| {
        const tile_row = row / tile_side;
        const local_row = row % tile_side;
        const vertical_total = weight_total;
        @memset(vertical_sums, .{});
        for (vertical_weights, 0..) |weight, offset| {
            slot_order[offset] = (oldest_slot + offset) % window;
            const row_sums = rows[slot_order[offset] * width ..][0..width];
            for (row_sums, vertical_sums) |sample, *sum| {
                sum.alpha += sample.alpha * weight;
                sum.red += sample.red * weight;
                sum.green += sample.green * weight;
                sum.blue += sample.blue * weight;
            }
        }
        for (0..source.columns) |tile_column| {
            const tile_index = tile_row * source.columns + tile_column;
            const left = tile_column * tile_side;
            if (left >= width) break;
            const length = @min(tile_side, width - left);
            const source_tile = source.tiles[tile_index];
            const mask_tile = if (selection) |mask| mask.mask.tiles[tile_index] else null;
            if (selection != null and mask_tile == null) continue;
            var values: [tile_side]Color = @splat(.{});
            var changed = false;
            for (values[0..length], 0..) |*pixel, column| {
                const coverage = if (mask_tile) |mask| mask.pixels[local_row * tile_side + column].alpha else 255;
                const original: Color = if (source_tile) |tile| tile.pixels[local_row * tile_side + column] else .{};
                if (coverage == 0) {
                    pixel.* = original;
                    continue;
                }
                const sum = vertical_sums[left + column];
                var blurred: Color = .transparent;
                const alpha = sum.alpha / (weight_total * vertical_total);
                if (sum.alpha > 0) {
                    blurred = .{ .alpha = byte(alpha), .red = byte(sum.red / sum.alpha), .green = byte(sum.green / sum.alpha), .blue = byte(sum.blue / sum.alpha) };
                }
                pixel.* = mix(original, blurred, coverage);
                changed = changed or !pixel.eql(original);
            }
            if (changed) {
                const output = try result.rowSlice(tile_index, local_row, 0, length);
                @memcpy(output, values[0..length]);
            }
        }
        if (row + 1 >= height) break;
        const incoming_row = @min(row + reach + 1, height - 1);
        const slot = oldest_slot * width;
        loadRow(source, incoming_row, row_pixels);
        horizontalGaussianSums(row_pixels, @intCast(reach), vertical_weights, rows[slot .. slot + width]);
        oldest_slot = (oldest_slot + 1) % window;
    }
    return result;
}

fn horizontalBlurSums(pixels: []const Color, radius: i32, sums: []BlurSum) void {
    const width: i32 = @intCast(pixels.len);
    var sum: BlurSum = .{};
    var offset: i32 = -radius;
    while (offset <= radius) : (offset += 1) addBlurSample(&sum, pixels[@intCast(std.math.clamp(offset, 0, width - 1))]);
    for (0..@intCast(width)) |column| {
        sums[column] = sum;
        const position: i32 = @intCast(column);
        const outgoing = std.math.clamp(position - radius, 0, width - 1);
        const incoming = std.math.clamp(position + radius + 1, 0, width - 1);
        subtractBlurSample(&sum, pixels[@intCast(outgoing)]);
        addBlurSample(&sum, pixels[@intCast(incoming)]);
    }
}

fn boxBlur(source: Surface, radius: u8, selection: ?*const Selection) !Surface {
    const width: usize = @intCast(source.width);
    const height: usize = @intCast(source.height);
    const reach: usize = radius;
    const window = reach * 2 + 1;
    const allocator = source.allocator;
    const rows = try allocator.alloc(BlurSum, width * window);
    defer allocator.free(rows);
    var result = try source.clone();
    errdefer result.deinit();
    const vertical: []BlurSum = try allocator.alloc(BlurSum, width);
    defer allocator.free(vertical);
    @memset(vertical, .{});
    const row_pixels = try allocator.alloc(Color, width);
    defer allocator.free(row_pixels);

    var oldest_slot: usize = 0;
    for (0..window) |offset| {
        const row = if (offset < reach) 0 else @min(offset - reach, height - 1);
        const slot = offset * width;
        loadRow(source, row, row_pixels);
        horizontalBlurSums(row_pixels, @intCast(reach), rows[slot .. slot + width]);
        for (rows[slot .. slot + width], vertical) |sum, *total| {
            total.alpha += sum.alpha;
            total.red += sum.red;
            total.green += sum.green;
            total.blue += sum.blue;
        }
    }

    const total_samples: f64 = @floatFromInt(window * window);
    for (0..height) |row| {
        const tile_row = row / tile_side;
        const local_row = row % tile_side;
        for (0..source.columns) |tile_column| {
            const tile_index = tile_row * source.columns + tile_column;
            const left = tile_column * tile_side;
            if (left >= width) break;
            const length = @min(tile_side, width - left);
            const source_tile = source.tiles[tile_index];
            const mask_tile = if (selection) |mask| mask.mask.tiles[tile_index] else null;
            if (selection != null and mask_tile == null) continue;
            var values: [tile_side]Color = @splat(.{});
            var changed = false;
            for (values[0..length], 0..) |*pixel, column| {
                const coverage = if (mask_tile) |mask| mask.pixels[local_row * tile_side + column].alpha else 255;
                const original: Color = if (source_tile) |tile| tile.pixels[local_row * tile_side + column] else .{};
                if (coverage == 0) {
                    pixel.* = original;
                    continue;
                }
                const sum = vertical[left + column];
                var blurred: Color = .transparent;
                if (sum.alpha != 0) {
                    blurred = .{ .alpha = byte(@as(f64, @floatFromInt(sum.alpha)) / total_samples) };
                    blurred.red = byte(@as(f64, @floatFromInt(sum.red)) / sum.alpha);
                    blurred.green = byte(@as(f64, @floatFromInt(sum.green)) / sum.alpha);
                    blurred.blue = byte(@as(f64, @floatFromInt(sum.blue)) / sum.alpha);
                }
                pixel.* = mix(original, blurred, coverage);
                changed = changed or !pixel.eql(original);
            }
            if (changed) {
                const output = try result.rowSlice(tile_index, local_row, 0, length);
                @memcpy(output, values[0..length]);
            }
        }
        if (row + 1 >= height) break;
        const outgoing_row = if (row + 1 > reach) row - reach else 0;
        const incoming_row = @min(row + reach + 1, height - 1);
        const slot = oldest_slot * width;
        if (incoming_row != outgoing_row) {
            for (rows[slot .. slot + width], vertical) |sum, *total| {
                total.alpha -= sum.alpha;
                total.red -= sum.red;
                total.green -= sum.green;
                total.blue -= sum.blue;
            }
            loadRow(source, incoming_row, row_pixels);
            horizontalBlurSums(row_pixels, @intCast(reach), rows[slot .. slot + width]);
            for (rows[slot .. slot + width], vertical) |sum, *total| {
                total.alpha += sum.alpha;
                total.red += sum.red;
                total.green += sum.green;
                total.blue += sum.blue;
            }
        }
        oldest_slot = (oldest_slot + 1) % window;
    }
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

fn pointwiseTable(kind: Kind, options: Options) ![256]u8 {
    var table: [256]u8 = undefined;
    switch (kind) {
        .curves => return curveTable(options.curve),
        .levels => return levelsTable(options.black, options.white, options.gamma),
        .brightness => {
            for (&table, 0..) |*value, index| value.* = byte(@as(f64, @floatFromInt(index)) + options.amount);
        },
        .contrast => {
            const factor = @max(0, 1 + options.amount / 100);
            for (&table, 0..) |*value, index| value.* = byte((@as(f64, @floatFromInt(index)) - 127.5) * factor + 127.5);
        },
        .gamma => {
            for (&table, 0..) |*value, index| value.* = byte(255 * std.math.pow(f64, @as(f64, @floatFromInt(index)) / 255, 1 / options.amount));
        },
        .posterize => {
            for (&table, 0..) |*value, index| value.* = byte(@round(@as(f64, @floatFromInt(index)) / 255 * (options.amount - 1)) * 255 / (options.amount - 1));
        },
        else => @memset(&table, 0),
    }
    return table;
}

fn applyTableEffect(source: Surface, kind: Kind, options: Options, selection: ?*const Selection, table: *const [256]u8) !Surface {
    var result = try source.clone();
    errdefer result.deinit();
    const table_channels: [3]bool = .{
        kind == .levels or options.channel == .rgb or options.channel == .red,
        kind == .levels or options.channel == .rgb or options.channel == .green,
        kind == .levels or options.channel == .rgb or options.channel == .blue,
    };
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
                inline for (.{ "red", "green", "blue" }, table_channels) |field, enabled| {
                    if (enabled) @field(value, field) = table.*[@field(original, field)];
                }
                output.* = if (coverage == 255) value else mix(original, value, coverage);
            }
        }
    }
    return result;
}

fn applyPointwise(source: Surface, kind: Kind, options: Options, selection: ?*const Selection, table: *const [256]u8) !Surface {
    return switch (kind) {
        .curves, .levels, .brightness, .contrast, .gamma, .posterize => applyTableEffect(source, kind, options, selection, table),
        .invert => applyPointwiseKind(.invert, source, options, selection),
        .grayscale => applyPointwiseKind(.grayscale, source, options, selection),
        .sepia, .hue, .saturation => applyGenericPointwise(source, kind, options, selection),
        .threshold => applyPointwiseKind(.threshold, source, options, selection),
        else => unreachable,
    };
}

const PointwiseSettings = struct {
    amount: f64,
};

fn pointwiseSettings(options: Options) PointwiseSettings {
    return .{ .amount = options.amount };
}

fn pointwisePixel(comptime kind: Kind, original: Color, settings: PointwiseSettings) Color {
    var value = original;
    switch (kind) {
        .invert => {
            value.red = 255 - original.red;
            value.green = 255 - original.green;
            value.blue = 255 - original.blue;
        },
        .grayscale => {
            const luminance = 0.2126 * @as(f64, @floatFromInt(original.red)) + 0.7152 * @as(f64, @floatFromInt(original.green)) + 0.0722 * @as(f64, @floatFromInt(original.blue));
            value.red = byte(luminance);
            value.green = value.red;
            value.blue = value.red;
        },
        .threshold => {
            const luminance = 0.2126 * @as(f64, @floatFromInt(original.red)) + 0.7152 * @as(f64, @floatFromInt(original.green)) + 0.0722 * @as(f64, @floatFromInt(original.blue));
            const channel: u8 = if (luminance >= settings.amount) 255 else 0;
            value.red = channel;
            value.green = channel;
            value.blue = channel;
        },
        else => unreachable,
    }
    return value;
}

fn applyGenericPointwise(source: Surface, kind: Kind, options: Options, selection: ?*const Selection) !Surface {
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
                const red: f64 = @floatFromInt(original.red);
                const green: f64 = @floatFromInt(original.green);
                const blue: f64 = @floatFromInt(original.blue);
                var value = original;
                switch (kind) {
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
                    .saturation => {
                        const luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue;
                        const amount = @max(0, options.amount);
                        value.red = byte(luminance + (red - luminance) * amount);
                        value.green = byte(luminance + (green - luminance) * amount);
                        value.blue = byte(luminance + (blue - luminance) * amount);
                    },
                    else => unreachable,
                }
                output.* = if (coverage == 255) value else mix(original, value, coverage);
            }
        }
    }
    return result;
}

fn applyPointwiseKind(comptime kind: Kind, source: Surface, options: Options, selection: ?*const Selection) !Surface {
    var result = try source.clone();
    errdefer result.deinit();
    const settings = pointwiseSettings(options);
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
            if (mask_tile) |mask| {
                for (source_row, output_row, 0..) |original, *output, column| {
                    const coverage = mask.pixels[row * tile_side + column].alpha;
                    if (coverage == 0) continue;
                    const value = pointwisePixel(kind, original, settings);
                    output.* = if (coverage == 255) value else mix(original, value, coverage);
                }
            } else {
                for (source_row, output_row) |original, *output| {
                    output.* = pointwisePixel(kind, original, settings);
                }
            }
        }
    }
    return result;
}

fn applyVignette(source: Surface, options: Options, selection: ?*const Selection) !Surface {
    var result = try source.clone();
    errdefer result.deinit();
    const tile_rows = (@as(usize, source.height) + tile_side - 1) / tile_side;
    for (0..source.columns) |tile_column| {
        const left = tile_column * tile_side;
        const width = @min(tile_side, @as(usize, source.width) - left);
        var horizontal_squared: [tile_side]f64 = undefined;
        for (horizontal_squared[0..width], 0..) |*value, column| {
            const normalized_horizontal = (@as(f64, @floatFromInt(left + column)) + 0.5) / @as(f64, @floatFromInt(source.width)) * 2 - 1;
            value.* = normalized_horizontal * normalized_horizontal;
        }
        for (0..tile_rows) |tile_row| {
            const tile_index = tile_row * source.columns + tile_column;
            const present = source.tiles[tile_index] orelse continue;
            const mask_tile = if (selection) |mask| mask.mask.tiles[tile_index] else null;
            if (selection != null and mask_tile == null) continue;
            const top = tile_row * tile_side;
            const height = @min(tile_side, @as(usize, source.height) - top);
            for (0..height) |row| {
                const normalized_vertical = (@as(f64, @floatFromInt(top + row)) + 0.5) / @as(f64, @floatFromInt(source.height)) * 2 - 1;
                const vertical_squared = normalized_vertical * normalized_vertical;
                const source_row = present.pixels[row * tile_side ..][0..width];
                const output_row = try result.rowSlice(tile_index, row, 0, width);
                for (source_row, output_row, 0..) |original, *output, column| {
                    const coverage = if (mask_tile) |mask| mask.pixels[row * tile_side + column].alpha else 255;
                    if (coverage == 0) continue;
                    const factor = @max(0, 1 - options.amount * (horizontal_squared[column] + vertical_squared));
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
    }
    return result;
}

fn applyNoise(source: Surface, options: Options, selection: ?*const Selection) !Surface {
    var result = try source.clone();
    errdefer result.deinit();
    const width: usize = source.width;
    const height: usize = source.height;
    const allocator = source.allocator;
    const row = try allocator.alloc(Color, width);
    defer allocator.free(row);
    var generator: std.Random.DefaultPrng = .init(options.seed);
    const random = generator.random();
    for (0..height) |vertical| {
        loadRow(source, vertical, row);
        const tile_row = vertical / tile_side;
        const local_row = vertical % tile_side;
        for (0..source.columns) |tile_column| {
            const left = tile_column * tile_side;
            const segment_width = @min(tile_side, width - left);
            const tile_index = tile_row * source.columns + tile_column;
            const mask_tile = if (selection) |mask| mask.mask.tiles[tile_index] else null;
            if (selection != null and mask_tile == null) continue;
            for (0..segment_width) |offset| {
                const coverage: u8 = if (mask_tile) |mask| mask.pixels[local_row * tile_side + offset].alpha else 255;
                if (coverage == 0) continue;
                const original = row[left + offset];
                var value = original;
                inline for (.{ "red", "green", "blue" }) |field| {
                    const channel: f64 = @floatFromInt(@field(original, field));
                    @field(value, field) = byte(channel + (random.float(f64) * 2 - 1) * options.amount);
                }
                row[left + offset] = mix(original, value, coverage);
            }
            const slice = row[left..][0..segment_width];
            var changed = false;
            for (slice, 0..) |pixel, offset| {
                const previous = if (source.tiles[tile_index]) |tile| tile.pixels[local_row * tile_side + offset] else Color.transparent;
                if (!pixel.eql(previous)) {
                    changed = true;
                    break;
                }
            }
            if (!changed) continue;
            const destination = try result.rowSlice(tile_index, local_row, 0, segment_width);
            @memcpy(destination, slice);
        }
    }
    return result;
}

fn applyPixelate(source: Surface, radius: u8, selection: ?*const Selection) !Surface {
    var result = try source.clone();
    errdefer result.deinit();
    const width: usize = source.width;
    const height: usize = source.height;
    const row = try source.allocator.alloc(Color, width);
    defer source.allocator.free(row);
    const samples = try source.allocator.alloc(Color, width);
    defer source.allocator.free(samples);
    const output = try source.allocator.alloc(Color, width);
    defer source.allocator.free(output);
    const mask_row = if (selection != null) try source.allocator.alloc(Color, width) else null;
    defer if (mask_row) |pixels| source.allocator.free(pixels);
    for (0..height) |vertical| {
        if (vertical % radius == 0) {
            loadRow(source, vertical, samples);
            var column_start: usize = 0;
            while (column_start < width) {
                const block_left = column_start / radius * radius;
                const block_right = @min(block_left + radius, width);
                @memset(samples[column_start..block_right], samples[block_left]);
                column_start = block_right;
            }
        }
        loadRow(source, vertical, row);
        if (mask_row) |pixels| loadRow(selection.?.mask, vertical, pixels);
        for (0..width) |column| {
            const original = row[column];
            const coverage = if (mask_row) |pixels| pixels[column].alpha else 255;
            output[column] = if (coverage == 0) original else mix(original, samples[column], coverage);
        }
        const tile_row = vertical / tile_side;
        const local_row = vertical % tile_side;
        for (0..source.columns) |tile_column| {
            const tile_left = tile_column * tile_side;
            const segment_width = @min(tile_side, width - tile_left);
            const source_tile = source.tiles[tile_row * source.columns + tile_column];
            var changed = false;
            for (output[tile_left..][0..segment_width], 0..) |pixel, offset| {
                const previous = if (source_tile) |tile| tile.pixels[local_row * tile_side + offset] else Color.transparent;
                if (!pixel.eql(previous)) {
                    changed = true;
                    break;
                }
            }
            if (!changed) continue;
            const destination = try result.rowSlice(tile_row * source.columns + tile_column, local_row, 0, segment_width);
            @memcpy(destination, output[tile_left..][0..segment_width]);
        }
    }
    return result;
}

fn loadRow(source: Surface, row: usize, destination: []Color) void {
    @memset(destination, .transparent);
    const tile_row = row / tile_side;
    const local_row = row % tile_side;
    for (0..source.columns) |tile_column| {
        const left = tile_column * tile_side;
        const width = @min(tile_side, @as(usize, source.width) - left);
        const tile = source.tiles[tile_row * source.columns + tile_column] orelse continue;
        @memcpy(destination[left..][0..width], tile.pixels[local_row * tile_side ..][0..width]);
    }
}

fn convolveRows(rows: [3][]const Color, horizontal: usize, kind: Kind, amount: f64) Color {
    var alpha: f64 = 0;
    var channels: [3]f64 = @splat(0);
    var offset_vertical: i32 = -1;
    while (offset_vertical <= 1) : (offset_vertical += 1) {
        var offset_horizontal: i32 = -1;
        while (offset_horizontal <= 1) : (offset_horizontal += 1) {
            const column = if (offset_horizontal < 0 and horizontal == 0)
                0
            else if (offset_horizontal > 0 and horizontal + 1 >= rows[1].len)
                rows[1].len - 1
            else
                @as(usize, @intCast(@as(i32, @intCast(horizontal)) + offset_horizontal));
            const sample = rows[@intCast(offset_vertical + 1)][column];
            const center = offset_horizontal == 0 and offset_vertical == 0;
            const weight: f64 = switch (kind) {
                .sharpen => if (center) 1 + 8 * amount else -amount,
                .edge => if (center) 8 else -1,
                .emboss => @floatFromInt(offset_horizontal + offset_vertical),
                else => unreachable,
            };
            alpha += @as(f64, @floatFromInt(sample.alpha)) * weight;
            inline for (.{ "red", "green", "blue" }, 0..) |field, index| channels[index] += @as(f64, @floatFromInt(@as(u32, @field(sample, field)) * sample.alpha)) * weight;
        }
    }
    const original = rows[1][horizontal];
    if (kind == .edge or kind == .emboss) {
        var result = original;
        inline for (.{ "red", "green", "blue" }, 0..) |field, index| @field(result, field) = byte(channels[index] / 255 + (if (kind == .emboss) @as(f64, 128) else 0));
        return result;
    }
    if (alpha <= 0) return .transparent;
    var result: Color = .{ .alpha = original.alpha };
    inline for (.{ "red", "green", "blue" }, 0..) |field, index| @field(result, field) = byte(channels[index] / alpha);
    return result;
}

fn applyConvolution(source: Surface, kind: Kind, options: Options, selection: ?*const Selection) !Surface {
    var result = try source.clone();
    errdefer result.deinit();
    const width: usize = source.width;
    var rows = try source.allocator.alloc(Color, width * 3);
    defer source.allocator.free(rows);
    var output = try source.allocator.alloc(Color, width);
    defer source.allocator.free(output);
    const mask_row = if (selection != null) try source.allocator.alloc(Color, width) else null;
    defer if (mask_row) |row| source.allocator.free(row);
    for (0..source.height) |row| {
        loadRow(source, if (row == 0) 0 else row - 1, rows[0..width]);
        loadRow(source, row, rows[width .. width * 2]);
        loadRow(source, if (row + 1 == source.height) row else row + 1, rows[width * 2 ..]);
        if (mask_row) |mask| loadRow(selection.?.mask, row, mask);
        const row_views: [3][]const Color = .{ rows[0..width], rows[width .. width * 2], rows[width * 2 ..] };
        for (0..width) |column| {
            const original = row_views[1][column];
            const coverage = if (mask_row) |mask| mask[column].alpha else 255;
            output[column] = if (coverage == 0) original else mix(original, convolveRows(row_views, column, kind, options.amount), coverage);
        }
        const tile_row = row / tile_side;
        const local_row = row % tile_side;
        for (0..source.columns) |tile_column| {
            const left = tile_column * tile_side;
            const segment_width = @min(tile_side, width - left);
            var changed = false;
            for (output[left..][0..segment_width], row_views[1][left..][0..segment_width]) |next, previous| if (!next.eql(previous)) {
                changed = true;
                break;
            };
            if (!changed) continue;
            const tile_index = tile_row * source.columns + tile_column;
            const destination = try result.rowSlice(tile_index, local_row, 0, segment_width);
            @memcpy(destination, output[left..][0..segment_width]);
        }
    }
    return result;
}

pub fn apply(source: Surface, kind: Kind, options: Options, selection: ?*const Selection) !Surface {
    if (!std.math.isFinite(options.amount) or @abs(options.amount) > 1000 or options.radius == 0 or options.radius > 32) return error.InvalidEffectOptions;
    if (selection) |mask| if (mask.mask.width != source.width or mask.mask.height != source.height) return error.DimensionMismatch;
    if (kind == .vignette) return applyVignette(source, options, selection);
    if (kind == .gamma and (options.amount <= 0 or options.amount > 10)) return error.InvalidEffectOptions;
    if (kind == .posterize and (options.amount < 2 or options.amount > 256)) return error.InvalidEffectOptions;
    const table = try pointwiseTable(kind, options);
    if (kind == .box_blur) return boxBlur(source, options.radius, selection);
    if (kind == .gaussian_blur) return gaussianBlur(source, options.radius, selection);
    if (kind == .sharpen or kind == .edge or kind == .emboss) return applyConvolution(source, kind, options, selection);
    if (kind == .noise) return applyNoise(source, options, selection);
    if (kind == .pixelate) return applyPixelate(source, options.radius, selection);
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
            .box_blur, .gaussian_blur, .sharpen, .edge, .emboss => unreachable,
            .pixelate => unreachable,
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

test "pixelate block processing matches the pixel reference across tiles and selection" {
    const width = 65;
    const height = 34;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    var selection = try Selection.init(std.testing.allocator, width, height);
    defer selection.deinit();
    var generator: std.Random.DefaultPrng = .init(71);
    const random = generator.random();
    for (0..height) |row| for (0..width) |column| {
        if (column / tile_side != 1 or row / tile_side != 0) {
            try source.set(@intCast(column), @intCast(row), Color.rgba(random.int(u8), random.int(u8), random.int(u8), random.int(u8)));
        }
        try selection.mask.set(@intCast(column), @intCast(row), Color.rgba(0, 0, 0, random.int(u8)));
    };
    const source_before = try std.testing.allocator.alloc(Color, width * height);
    defer std.testing.allocator.free(source_before);
    for (0..height) |row| for (0..width) |column| {
        source_before[row * width + column] = source.get(@intCast(column), @intCast(row));
    };
    for ([_]u8{ 1, 8, 31, 32 }) |radius| {
        var actual = try apply(source, .pixelate, .{ .radius = radius }, &selection);
        defer actual.deinit();
        for (0..height) |row| for (0..width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            const original = source.get(horizontal, vertical);
            const sample = source.get(@intCast(column / radius * radius), @intCast(row / radius * radius));
            const expected = mix(original, sample, selection.coverage(horizontal, vertical));
            try std.testing.expect(actual.get(horizontal, vertical).eql(expected));
        };
        var unselected = try apply(source, .pixelate, .{ .radius = radius }, null);
        defer unselected.deinit();
        for (0..height) |row| for (0..width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            const sample = source.get(@intCast(column / radius * radius), @intCast(row / radius * radius));
            try std.testing.expect(unselected.get(horizontal, vertical).eql(sample));
        };
    }
    for (0..height) |row| for (0..width) |column| {
        try std.testing.expect(source.get(@intCast(column), @intCast(row)).eql(source_before[row * width + column]));
    };
}

test "box blur matches the square neighbourhood reference across tiles" {
    const width = 65;
    const height = 34;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    var generator: std.Random.DefaultPrng = .init(23);
    const random = generator.random();
    for (0..height) |row| for (0..width) |column| {
        try source.set(@intCast(column), @intCast(row), Color.rgba(random.int(u8), random.int(u8), random.int(u8), random.int(u8)));
    };
    for ([_]u8{ 1, 4, 17 }) |radius| {
        var blurred = try apply(source, .box_blur, .{ .radius = radius }, null);
        defer blurred.deinit();
        const reach: i32 = radius;
        const total: f64 = @floatFromInt((reach * 2 + 1) * (reach * 2 + 1));
        for (0..height) |row| for (0..width) |column| {
            var alpha: u32 = 0;
            var channels: [3]u32 = @splat(0);
            var offset_vertical: i32 = -reach;
            while (offset_vertical <= reach) : (offset_vertical += 1) {
                var offset_horizontal: i32 = -reach;
                while (offset_horizontal <= reach) : (offset_horizontal += 1) {
                    const sample = source.get(std.math.clamp(@as(i32, @intCast(column)) + offset_horizontal, 0, width - 1), std.math.clamp(@as(i32, @intCast(row)) + offset_vertical, 0, height - 1));
                    alpha += sample.alpha;
                    channels[0] += @as(u32, sample.red) * sample.alpha;
                    channels[1] += @as(u32, sample.green) * sample.alpha;
                    channels[2] += @as(u32, sample.blue) * sample.alpha;
                }
            }
            var expected: Color = .transparent;
            if (alpha != 0) expected = .{ .alpha = byte(@as(f64, @floatFromInt(alpha)) / total), .red = byte(@as(f64, @floatFromInt(channels[0])) / alpha), .green = byte(@as(f64, @floatFromInt(channels[1])) / alpha), .blue = byte(@as(f64, @floatFromInt(channels[2])) / alpha) };
            try std.testing.expect(blurred.get(@intCast(column), @intCast(row)).eql(expected));
        };
    }
}

test "separable blurs preserve the neighborhood reference" {
    const width = 65;
    const height = 34;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    var selection = try Selection.init(std.testing.allocator, width, height);
    defer selection.deinit();
    for (0..height) |row| for (0..width) |column| {
        try source.set(@intCast(column), @intCast(row), Color.rgba(@truncate(20 + column * 3), @truncate(40 + row * 5), @truncate(80 + column + row * 2), @truncate(32 + (column * 7 + row * 11) % 224)));
    };
    for ([_][3]usize{ .{ 0, 0, 255 }, .{ 31, 1, 128 }, .{ 32, 32, 64 }, .{ 64, 33, 192 } }) |point| {
        try selection.mask.set(@intCast(point[0]), @intCast(point[1]), .{ .alpha = @intCast(point[2]) });
    }
    for ([_]Kind{ .box_blur, .gaussian_blur }) |kind| {
        var adjusted = try apply(source, kind, .{ .radius = 3 }, &selection);
        defer adjusted.deinit();
        for (0..height) |row| for (0..width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            const original = source.get(horizontal, vertical);
            const expected = mix(original, convolve(source, horizontal, vertical, kind, 3, 0), selection.coverage(horizontal, vertical));
            try std.testing.expectEqual(expected, adjusted.get(horizontal, vertical));
        };
    }
}

test "convolution effects preserve the reference across tile edges and selection masks" {
    const width = 65;
    const height = 34;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    var selection = try Selection.init(std.testing.allocator, width, height);
    defer selection.deinit();
    for (0..height) |row| for (0..width) |column| {
        if ((column + row) % 7 == 0) continue;
        try source.set(@intCast(column), @intCast(row), Color.rgba(@truncate(20 + column * 3), @truncate(40 + row * 5), @truncate(80 + column + row * 2), @truncate(32 + (column * 7 + row * 11) % 224)));
    };
    for ([_][3]usize{ .{ 0, 0, 255 }, .{ 31, 1, 128 }, .{ 32, 32, 64 }, .{ 64, 33, 192 } }) |point| {
        try selection.mask.set(@intCast(point[0]), @intCast(point[1]), .{ .alpha = @intCast(point[2]) });
    }
    for ([_]Kind{ .sharpen, .edge, .emboss }) |kind| {
        for ([_]?*const Selection{ null, &selection }) |mask| {
            var adjusted = try apply(source, kind, .{ .amount = 0.75 }, mask);
            defer adjusted.deinit();
            for (0..height) |row| for (0..width) |column| {
                const horizontal: i32 = @intCast(column);
                const vertical: i32 = @intCast(row);
                const original = source.get(horizontal, vertical);
                const expected = mix(original, convolve(source, horizontal, vertical, kind, 2, 0.75), if (mask) |active| active.coverage(horizontal, vertical) else 255);
                try std.testing.expectEqual(expected, adjusted.get(horizontal, vertical));
            };
        }
    }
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

test "pointwise lookup tables match scalar formulas" {
    const brightness = try pointwiseTable(.brightness, .{ .amount = 20 });
    const contrast = try pointwiseTable(.contrast, .{ .amount = 25 });
    const gamma = try pointwiseTable(.gamma, .{ .amount = 2 });
    const posterize = try pointwiseTable(.posterize, .{ .amount = 6 });
    for (0..256) |index| {
        const channel: f64 = @floatFromInt(index);
        try std.testing.expectEqual(byte(channel + 20), brightness[index]);
        try std.testing.expectEqual(byte((channel - 127.5) * 1.25 + 127.5), contrast[index]);
        try std.testing.expectEqual(byte(255 * std.math.pow(f64, channel / 255, 0.5)), gamma[index]);
        try std.testing.expectEqual(byte(@round(channel / 255 * 5) * 255 / 5), posterize[index]);
    }
}

test "non-table pointwise effects match scalar formulas across tiles and partial coverage" {
    const width = 65;
    const height = 34;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    var selection = try Selection.init(std.testing.allocator, width, height);
    defer selection.deinit();
    var source_snapshot: [width * height]Color = undefined;
    for (0..height) |row| for (0..width) |column| {
        const pixel = Color.rgba(@truncate(column * 7 + row), @truncate(row * 9 + 3), @truncate(column * 5 + row * 11), @truncate(40 + (column + row * 3) % 216));
        source_snapshot[row * width + column] = pixel;
        try source.set(@intCast(column), @intCast(row), pixel);
        if ((column + row) % 11 != 0) {
            try selection.mask.set(@intCast(column), @intCast(row), .{ .alpha = @truncate((column * 41 + row * 29) % 256) });
        }
    };
    try selection.mask.set(0, 0, .{ .alpha = 255 });
    try selection.mask.set(32, 0, .{ .alpha = 128 });
    const degrees: f64 = 45;
    const angle: f64 = degrees * std.math.pi / 180;
    const cosine = @cos(angle);
    const sine = @sin(angle);
    const cases = [_]struct { kind: Kind, options: Options }{
        .{ .kind = .invert, .options = .{} },
        .{ .kind = .grayscale, .options = .{} },
        .{ .kind = .sepia, .options = .{} },
        .{ .kind = .hue, .options = .{ .amount = 45 } },
        .{ .kind = .saturation, .options = .{ .amount = 1 } },
        .{ .kind = .threshold, .options = .{ .amount = 128 } },
    };
    for (cases) |item| {
        for ([_]?*const Selection{ null, &selection }) |mask| {
            var adjusted = try apply(source, item.kind, item.options, mask);
            defer adjusted.deinit();
            for (0..height) |row| for (0..width) |column| {
                const original = source.get(@intCast(column), @intCast(row));
                const red: f64 = @floatFromInt(original.red);
                const green: f64 = @floatFromInt(original.green);
                const blue: f64 = @floatFromInt(original.blue);
                const luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue;
                var value = original;
                switch (item.kind) {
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
                        value.red = byte((0.213 + cosine * 0.787 - sine * 0.213) * red + (0.715 - cosine * 0.715 - sine * 0.715) * green + (0.072 - cosine * 0.072 + sine * 0.928) * blue);
                        value.green = byte((0.213 - cosine * 0.213 + sine * 0.143) * red + (0.715 + cosine * 0.285 + sine * 0.140) * green + (0.072 - cosine * 0.072 - sine * 0.283) * blue);
                        value.blue = byte((0.213 - cosine * 0.213 - sine * 0.787) * red + (0.715 - cosine * 0.715 + sine * 0.715) * green + (0.072 + cosine * 0.928 + sine * 0.072) * blue);
                    },
                    .saturation => {
                        value.red = byte(luminance + (red - luminance) * 1);
                        value.green = byte(luminance + (green - luminance) * 1);
                        value.blue = byte(luminance + (blue - luminance) * 1);
                    },
                    .threshold => value = Color.rgba(if (luminance >= 128) 255 else 0, if (luminance >= 128) 255 else 0, if (luminance >= 128) 255 else 0, original.alpha),
                    else => unreachable,
                }
                const coverage = if (mask) |active| active.coverage(@intCast(column), @intCast(row)) else 255;
                try std.testing.expectEqual(mix(original, value, coverage), adjusted.get(@intCast(column), @intCast(row)));
                try std.testing.expectEqual(source_snapshot[row * width + column], source.get(@intCast(column), @intCast(row)));
            };
        }
    }

    var sparse_source = try Surface.init(std.testing.allocator, width, height);
    defer sparse_source.deinit();
    try sparse_source.set(1, 1, Color.rgba(20, 80, 140, 96));
    try sparse_source.set(64, 33, Color.rgba(220, 30, 90, 192));
    var empty_selection = try Selection.init(std.testing.allocator, width, height);
    defer empty_selection.deinit();
    var sparse_selection = try Selection.init(std.testing.allocator, width, height);
    defer sparse_selection.deinit();
    try sparse_selection.mask.set(1, 1, .{ .alpha = 128 });
    var sparse_snapshot: [width * height]Color = undefined;
    for (0..height) |row| for (0..width) |column| {
        sparse_snapshot[row * width + column] = sparse_source.get(@intCast(column), @intCast(row));
    };
    for (cases) |item| {
        var empty_adjusted = try apply(sparse_source, item.kind, item.options, &empty_selection);
        defer empty_adjusted.deinit();
        for (0..height) |row| for (0..width) |column| {
            const original = sparse_snapshot[row * width + column];
            try std.testing.expectEqual(original, empty_adjusted.get(@intCast(column), @intCast(row)));
            try std.testing.expectEqual(original, sparse_source.get(@intCast(column), @intCast(row)));
        };
        for ([_]?*const Selection{ null, &sparse_selection }) |mask| {
            var adjusted = try apply(sparse_source, item.kind, item.options, mask);
            defer adjusted.deinit();
            for (0..height) |row| for (0..width) |column| {
                const original = sparse_source.get(@intCast(column), @intCast(row));
                if (mask) |active| {
                    if (active.coverage(@intCast(column), @intCast(row)) == 0 or column != 1 or row != 1) {
                        try std.testing.expectEqual(original, adjusted.get(@intCast(column), @intCast(row)));
                    }
                }
                try std.testing.expectEqual(sparse_snapshot[row * width + column], sparse_source.get(@intCast(column), @intCast(row)));
            };
        }
    }
}

test "pointwise effects honor single-channel selection and partial coverage" {
    const width = 35;
    const height = 34;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    var selection = try Selection.init(std.testing.allocator, width, height);
    defer selection.deinit();
    for (0..height) |row| for (0..width) |column| {
        try source.set(@intCast(column), @intCast(row), Color.rgba(@truncate(column * 7 + row), @truncate(row * 9 + 3), @truncate(column * 5 + row * 11), @truncate(120 + (column + row) % 136)));
        try selection.mask.set(@intCast(column), @intCast(row), .{ .alpha = @truncate((column * 41 + row * 29) % 256) });
    };
    for (std.enums.values(Kind)) |kind| {
        if (kind != .brightness and kind != .contrast and kind != .gamma and kind != .posterize and kind != .levels and kind != .curves) continue;
        var options: Options = .{ .amount = 6 };
        if (kind == .gamma) options.amount = 2;
        if (kind == .curves) options.curve = &.{ .{ .input = 0, .output = 20 }, .{ .input = 255, .output = 220 } };
        const table = try pointwiseTable(kind, options);
        for (std.enums.values(Channel)) |channel| {
            options.channel = channel;
            {
                var adjusted = try apply(source, kind, options, &selection);
                defer adjusted.deinit();
                for (0..height) |row| for (0..width) |column| {
                    const original = source.get(@intCast(column), @intCast(row));
                    var value = original;
                    inline for (.{ "red", "green", "blue" }, .{ Channel.red, Channel.green, Channel.blue }) |field, selected_channel| {
                        if (kind == .levels or channel == .rgb or channel == selected_channel) @field(value, field) = table[@field(original, field)];
                    }
                    try std.testing.expectEqual(mix(original, value, selection.coverage(@intCast(column), @intCast(row))), adjusted.get(@intCast(column), @intCast(row)));
                };
            }
        }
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

test "RGB histogram mode skips luminance bins while retaining weighted RGB totals" {
    var source = try Surface.init(std.testing.allocator, 2, 1);
    defer source.deinit();
    try source.set(0, 0, Color.rgba(200, 20, 10, 128));
    try source.set(1, 0, Color.rgba(40, 80, 120, 255));
    const stats = try histogramWithLuminance(source, null, false);
    try std.testing.expectEqual(@as(u64, 383), stats.total_weight);
    try std.testing.expectEqual(@as(u64, 128), stats.red[200]);
    try std.testing.expectEqual(@as(u64, 255), stats.green[80]);
    try std.testing.expectEqual(@as(u64, 0), stats.luminance[58]);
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
