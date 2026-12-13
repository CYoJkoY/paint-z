const std = @import("std");
const Surface = @import("surface.zig").Surface;
const Color = @import("color.zig").Color;
const scale = @import("color.zig").scale;
const blend = @import("blend.zig");

pub const Point = struct { horizontal: f64, vertical: f64, pressure: f64 = 1 };
pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn contains(self: Rect, horizontal: i32, vertical: i32) bool {
        return horizontal >= self.left and horizontal < self.right and vertical >= self.top and vertical < self.bottom;
    }
};

pub const Brush = struct {
    color: Color = .black,
    diameter: f64 = 8,
    hardness: f64 = 1,
    opacity: u8 = 255,
    erase: bool = false,
    selection: ?Rect = null,
    mask: ?*const @import("selection.zig").Selection = null,
    pixelated: bool = false,

    fn validate(self: Brush) !void {
        if (!std.math.isFinite(self.diameter) or self.diameter <= 0 or self.diameter > 32768 or !std.math.isFinite(self.hardness) or self.hardness < 0 or self.hardness > 1) return error.InvalidBrush;
    }
};

fn validatePoint(point: Point) !void {
    if (!std.math.isFinite(point.pressure) or point.pressure < 0 or point.pressure > 1) return error.InvalidPressure;
    if (!std.math.isFinite(point.horizontal) or !std.math.isFinite(point.vertical) or @abs(point.horizontal) > 1_000_000 or @abs(point.vertical) > 1_000_000) return error.InvalidCoordinate;
}

fn distanceSquared(point: Point, start: Point, end: Point) f64 {
    const delta_horizontal = end.horizontal - start.horizontal;
    const delta_vertical = end.vertical - start.vertical;
    const length_squared = delta_horizontal * delta_horizontal + delta_vertical * delta_vertical;
    const fraction = if (length_squared == 0) 0 else std.math.clamp(((point.horizontal - start.horizontal) * delta_horizontal + (point.vertical - start.vertical) * delta_vertical) / length_squared, 0, 1);
    const horizontal = point.horizontal - start.horizontal - fraction * delta_horizontal;
    const vertical = point.vertical - start.vertical - fraction * delta_vertical;
    return horizontal * horizontal + vertical * vertical;
}

fn segmentCoverage(point: Point, start: Point, end: Point, brush: Brush) f64 {
    const delta_x = end.horizontal - start.horizontal;
    const delta_y = end.vertical - start.vertical;
    const length = delta_x * delta_x + delta_y * delta_y;
    const fraction = if (length == 0) 0 else std.math.clamp(((point.horizontal - start.horizontal) * delta_x + (point.vertical - start.vertical) * delta_y) / length, 0, 1);
    const pressure = start.pressure * (1 - fraction) + end.pressure * fraction;
    if (pressure == 0) return 0;
    const radius = brush.diameter * pressure / 2;
    const distance = distanceSquared(point, start, end);
    if (brush.pixelated) return if (distance <= radius * radius) pressure else 0;
    return pressure * std.math.clamp((radius + 0.5 - @sqrt(distance)) / @max(1, radius * (1 - brush.hardness)), 0, 1);
}

fn apply(surface: *Surface, horizontal: i32, vertical: i32, brush: Brush, coverage: u8) !void {
    if (coverage == 0) return;
    if (brush.selection) |selection| if (!selection.contains(horizontal, vertical)) return;
    const selected = if (brush.mask) |mask| mask.coverage(horizontal, vertical) else 255;
    const opacity = scale(scale(coverage, brush.opacity), selected);
    const original = surface.get(horizontal, vertical);
    if (brush.erase) {
        var result = original;
        result.alpha = scale(result.alpha, 255 - @as(u32, scale(opacity, brush.color.alpha)));
        if (result.alpha == 0) result = .transparent;
        try surface.set(horizontal, vertical, result);
    } else {
        try surface.set(horizontal, vertical, blend.composite(original, brush.color, .normal, opacity));
    }
}

pub fn stroke(surface: *Surface, points: []const Point, brush: Brush) !void {
    try brush.validate();
    if (points.len == 0) return;
    if (points.len > 1_000_000) return error.TooManyPoints;
    var left = points[0].horizontal;
    var right = left;
    var top = points[0].vertical;
    var bottom = top;
    for (points) |point| {
        try validatePoint(point);
        left = @min(left, point.horizontal);
        right = @max(right, point.horizontal);
        top = @min(top, point.vertical);
        bottom = @max(bottom, point.vertical);
    }
    const radius = brush.diameter / 2;
    const minimum_horizontal: usize = @intFromFloat(std.math.clamp(@floor(left - radius - 1), 0, @as(f64, @floatFromInt(surface.width))));
    const maximum_horizontal: usize = @intFromFloat(std.math.clamp(@ceil(right + radius + 1), 0, @as(f64, @floatFromInt(surface.width))));
    const minimum_vertical: usize = @intFromFloat(std.math.clamp(@floor(top - radius - 1), 0, @as(f64, @floatFromInt(surface.height))));
    const maximum_vertical: usize = @intFromFloat(std.math.clamp(@ceil(bottom + radius + 1), 0, @as(f64, @floatFromInt(surface.height))));
    for (minimum_vertical..maximum_vertical) |row| for (minimum_horizontal..maximum_horizontal) |column| {
        const sample: Point = .{ .horizontal = @as(f64, @floatFromInt(column)) + 0.5, .vertical = @as(f64, @floatFromInt(row)) + 0.5 };
        var coverage = segmentCoverage(sample, points[0], points[0], brush);
        for (points[0 .. points.len - 1], points[1..]) |start, end| coverage = @max(coverage, segmentCoverage(sample, start, end, brush));
        try apply(surface, @intCast(column), @intCast(row), brush, @intFromFloat(@round(255 * coverage)));
    };
}

pub fn retouch(destination: *Surface, points: []const Point, offset_x: i32, offset_y: i32, brush: Brush, healing: bool) !void {
    try brush.validate();
    if (points.len == 0) return;
    var snapshot = try destination.clone();
    defer snapshot.deinit();
    var coverage = try Surface.init(destination.allocator, destination.width, destination.height);
    defer coverage.deinit();
    var coverage_brush = brush;
    coverage_brush.color = .white;
    coverage_brush.erase = false;
    try stroke(&coverage, points, coverage_brush);
    const drag_x = points[points.len - 1].horizontal - points[0].horizontal;
    const drag_y = points[points.len - 1].vertical - points[0].vertical;
    if (@abs(@as(i64, offset_x)) > 1000000 or @abs(@as(i64, offset_y)) > 1000000) return error.InvalidCoordinate;
    const reach: i32 = @intFromFloat(@min(32, @max(1, brush.diameter / 2)));
    for (0..destination.height) |row| for (0..destination.width) |column| {
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        const weight = coverage.get(horizontal, vertical).alpha;
        if (weight == 0) continue;
        const source_x = horizontal + if (healing) offset_x else -@as(i32, @intFromFloat(@round(drag_x)));
        const source_y = vertical + if (healing) offset_y else -@as(i32, @intFromFloat(@round(drag_y)));
        if (source_x < 0 or source_y < 0 or source_x >= destination.width or source_y >= destination.height) continue;
        var value = snapshot.get(source_x, source_y);
        if (healing) {
            var source_sum: [3]i64 = @splat(0);
            var target_sum: [3]i64 = @splat(0);
            var count: i64 = 0;
            var delta_y: i32 = -reach;
            while (delta_y <= reach) : (delta_y += 1) {
                var delta_x: i32 = -reach;
                while (delta_x <= reach) : (delta_x += 1) {
                    const source = snapshot.get(source_x + delta_x, source_y + delta_y);
                    const target = snapshot.get(horizontal + delta_x, vertical + delta_y);
                    if (source.alpha == 0 or target.alpha == 0) continue;
                    inline for (.{ "red", "green", "blue" }, 0..) |field, index| {
                        source_sum[index] += @field(source, field);
                        target_sum[index] += @field(target, field);
                    }
                    count += 1;
                }
            }
            if (count > 0) inline for (.{ "red", "green", "blue" }, 0..) |field, index| {
                @field(value, field) = @intCast(std.math.clamp(@as(i64, @field(value, field)) + @divTrunc(target_sum[index] - source_sum[index], count), 0, 255));
            };
        }
        try destination.set(horizontal, vertical, blend.composite(snapshot.get(horizontal, vertical), value, .normal, weight));
    };
}

pub const Shape = enum { rectangle, ellipse };

pub fn shape(surface: *Surface, bounds: Rect, kind: Shape, filled: bool, brush: Brush) !void {
    try brush.validate();
    if (bounds.left >= bounds.right or bounds.top >= bounds.bottom) return error.InvalidRectangle;
    const width = @as(f64, @floatFromInt(@as(i64, bounds.right) - bounds.left));
    const height = @as(f64, @floatFromInt(@as(i64, bounds.bottom) - bounds.top));
    const center_horizontal = @as(f64, @floatFromInt(bounds.left)) + width / 2;
    const center_vertical = @as(f64, @floatFromInt(bounds.top)) + height / 2;
    const first_row: usize = @intCast(std.math.clamp(bounds.top, 0, @as(i32, @intCast(surface.height))));
    const last_row: usize = @intCast(std.math.clamp(bounds.bottom, 0, @as(i32, @intCast(surface.height))));
    const first_column: usize = @intCast(std.math.clamp(bounds.left, 0, @as(i32, @intCast(surface.width))));
    const last_column: usize = @intCast(std.math.clamp(bounds.right, 0, @as(i32, @intCast(surface.width))));
    for (first_row..last_row) |row| for (first_column..last_column) |column| {
        const horizontal: f64 = @as(f64, @floatFromInt(column)) + 0.5;
        const vertical: f64 = @as(f64, @floatFromInt(row)) + 0.5;
        const distance = switch (kind) {
            .rectangle => @min(width / 2 - @abs(horizontal - center_horizontal), height / 2 - @abs(vertical - center_vertical)),
            .ellipse => (1 - @sqrt(std.math.pow(f64, (horizontal - center_horizontal) / (width / 2), 2) + std.math.pow(f64, (vertical - center_vertical) / (height / 2), 2))) * @min(width, height) / 2,
        };
        var coverage = std.math.clamp(distance + 0.5, 0, 1);
        if (!filled) coverage *= std.math.clamp(brush.diameter + 0.5 - distance, 0, 1);
        try apply(surface, @intCast(column), @intCast(row), brush, @intFromFloat(@round(coverage * 255)));
    };
}

fn similar(left: Color, right: Color, tolerance: u8) bool {
    inline for (.{ "red", "green", "blue", "alpha" }) |field| {
        if (@abs(@as(i16, @field(left, field)) - @as(i16, @field(right, field))) > tolerance) return false;
    }
    return true;
}

pub fn floodFill(surface: *Surface, horizontal: i32, vertical: i32, brush: Brush, tolerance: u8) !usize {
    try brush.validate();
    if (horizontal < 0 or vertical < 0 or horizontal >= surface.width or vertical >= surface.height) return 0;
    if (brush.selection) |selection| if (!selection.contains(horizontal, vertical)) return 0;
    const target = surface.get(horizontal, vertical);
    const count = @as(usize, surface.width) * surface.height;
    const visited = try surface.allocator.alloc(bool, count);
    defer surface.allocator.free(visited);
    @memset(visited, false);
    var queue: std.ArrayList(usize) = .empty;
    defer queue.deinit(surface.allocator);
    const seed = @as(usize, @intCast(vertical)) * surface.width + @as(usize, @intCast(horizontal));
    try queue.append(surface.allocator, seed);
    visited[seed] = true;
    var cursor: usize = 0;
    var changed: usize = 0;
    while (cursor < queue.items.len) : (cursor += 1) {
        const index = queue.items[cursor];
        const column: i32 = @intCast(index % surface.width);
        const row: i32 = @intCast(index / surface.width);
        if (brush.selection) |selection| if (!selection.contains(column, row)) continue;
        if (brush.mask) |mask| if (!mask.contains(column, row)) continue;
        if (!similar(surface.get(column, row), target, tolerance)) continue;
        try apply(surface, column, row, brush, 255);
        changed += 1;
        const neighbors = [_][2]i32{ .{ column - 1, row }, .{ column + 1, row }, .{ column, row - 1 }, .{ column, row + 1 } };
        for (neighbors) |neighbor| {
            if (neighbor[0] < 0 or neighbor[1] < 0 or neighbor[0] >= surface.width or neighbor[1] >= surface.height) continue;
            const next = @as(usize, @intCast(neighbor[1])) * surface.width + @as(usize, @intCast(neighbor[0]));
            if (visited[next]) continue;
            try queue.append(surface.allocator, next);
            visited[next] = true;
        }
    }
    return changed;
}

pub fn gradient(surface: *Surface, start: Point, end: Point, first: Color, last: Color, selection: ?Rect) !void {
    return gradientMasked(surface, start, end, first, last, selection, null);
}

pub fn gradientMasked(surface: *Surface, start: Point, end: Point, first: Color, last: Color, selection: ?Rect, mask: ?*const @import("selection.zig").Selection) !void {
    try validatePoint(start);
    try validatePoint(end);
    const delta_horizontal = end.horizontal - start.horizontal;
    const delta_vertical = end.vertical - start.vertical;
    const length_squared = delta_horizontal * delta_horizontal + delta_vertical * delta_vertical;
    if (length_squared == 0) return error.InvalidGradient;
    for (0..surface.height) |row| for (0..surface.width) |column| {
        const fraction = std.math.clamp(((@as(f64, @floatFromInt(column)) + 0.5 - start.horizontal) * delta_horizontal + (@as(f64, @floatFromInt(row)) + 0.5 - start.vertical) * delta_vertical) / length_squared, 0, 1);
        const alpha = (1 - fraction) * @as(f64, @floatFromInt(first.alpha)) + fraction * @as(f64, @floatFromInt(last.alpha));
        var value: Color = .{ .alpha = @intFromFloat(@round(alpha)) };
        if (alpha > 0) inline for (.{ "red", "green", "blue" }) |field| {
            @field(value, field) = @intFromFloat(@round(((1 - fraction) * @as(f64, @floatFromInt(@as(u32, @field(first, field)) * first.alpha)) + fraction * @as(f64, @floatFromInt(@as(u32, @field(last, field)) * last.alpha))) / alpha));
        };
        try apply(surface, @intCast(column), @intCast(row), .{ .color = value, .selection = selection, .mask = mask }, 255);
    };
}

pub fn fill(surface: *Surface, brush: Brush) !void {
    try brush.validate();
    for (0..surface.height) |row| for (0..surface.width) |column| try apply(surface, @intCast(column), @intCast(row), brush, 255);
}

pub fn cloneStamp(destination: *Surface, source: Surface, points: []const Point, offset_horizontal: i32, offset_vertical: i32, brush: Brush) !void {
    var snapshot = try source.clone();
    defer snapshot.deinit();
    var coverage = try Surface.init(destination.allocator, destination.width, destination.height);
    defer coverage.deinit();
    var stencil = brush;
    stencil.color = .white;
    stencil.erase = false;
    try stroke(&coverage, points, stencil);
    for (0..destination.height) |row| for (0..destination.width) |column| {
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        const mapped_horizontal = @as(i64, horizontal) + offset_horizontal;
        const mapped_vertical = @as(i64, vertical) + offset_vertical;
        if (mapped_horizontal < 0 or mapped_vertical < 0 or mapped_horizontal >= source.width or mapped_vertical >= source.height) continue;
        try destination.set(horizontal, vertical, blend.composite(destination.get(horizontal, vertical), snapshot.get(@intCast(mapped_horizontal), @intCast(mapped_vertical)), .normal, coverage.get(horizontal, vertical).alpha));
    };
}

pub const DodgeBurn = enum { dodge, burn };
pub const DodgeBurnRange = enum { highlights, midtones, shadows };

/// Lighten (`dodge`) or darken (`burn`) the painted pixels toward white or
/// black without moving their hue, keeping alpha untouched. `strength`
/// (0..1) is the maximum lightness change at full brush coverage.
pub fn dodgeBurn(destination: *Surface, points: []const Point, mode: DodgeBurn, range: DodgeBurnRange, strength: f64, brush: Brush) !void {
    try brush.validate();
    if (!std.math.isFinite(strength) or strength < 0 or strength > 1) return error.InvalidStrength;
    if (points.len == 0) return;
    var coverage = try Surface.init(destination.allocator, destination.width, destination.height);
    defer coverage.deinit();
    var stencil = brush;
    stencil.color = .white;
    stencil.erase = false;
    try stroke(&coverage, points, stencil);
    for (0..destination.height) |row| for (0..destination.width) |column| {
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        const weight = coverage.get(horizontal, vertical).alpha;
        if (weight == 0) continue;
        const original = destination.get(horizontal, vertical);
        if (original.alpha == 0) continue;
        const luminance = (0.2126 * @as(f64, @floatFromInt(original.red)) + 0.7152 * @as(f64, @floatFromInt(original.green)) + 0.0722 * @as(f64, @floatFromInt(original.blue))) / 255;
        const tonal_weight = switch (range) {
            .shadows => 1 - smoothstep(0.18, 0.55, luminance),
            .midtones => smoothstep(0.12, 0.42, luminance) * (1 - smoothstep(0.58, 0.88, luminance)),
            .highlights => smoothstep(0.45, 0.82, luminance),
        };
        const amount = strength * @as(f64, @floatFromInt(weight)) / 255 * tonal_weight;
        var shaded = original;
        inline for (.{ "red", "green", "blue" }) |field| {
            const value = @as(f64, @floatFromInt(@field(original, field)));
            const target: f64 = if (mode == .dodge) 255 else 0;
            @field(shaded, field) = @intFromFloat(@round(std.math.clamp(value + (target - value) * amount, 0, 255)));
        }
        try destination.set(horizontal, vertical, shaded);
    };
}

fn smoothstep(edge0: f64, edge1: f64, value: f64) f64 {
    const normalized = std.math.clamp((value - edge0) / (edge1 - edge0), 0, 1);
    return normalized * normalized * (3 - 2 * normalized);
}

test "continuous brush coverage does not accumulate at overlapping path segments" {
    var surface = try Surface.init(std.testing.allocator, 20, 20);
    defer surface.deinit();
    const points = [_]Point{ .{ .horizontal = 2.5, .vertical = 5.5 }, .{ .horizontal = 16.5, .vertical = 5.5 }, .{ .horizontal = 2.5, .vertical = 5.5 } };
    try stroke(&surface, &points, .{ .diameter = 3, .color = Color.rgba(255, 0, 0, 128) });
    try std.testing.expectEqual(128, surface.get(8, 5).alpha);
    try stroke(&surface, &points, .{ .diameter = 3, .erase = true });
    try std.testing.expect(surface.get(8, 5).eql(.transparent));
    try std.testing.expectError(error.InvalidBrush, stroke(&surface, &points, .{ .diameter = std.math.nan(f64) }));
}

test "fill remains inside connected component and selection" {
    var surface = try Surface.init(std.testing.allocator, 9, 5);
    defer surface.deinit();
    try shape(&surface, .{ .left = 4, .top = 0, .right = 5, .bottom = 5 }, .rectangle, true, .{});
    try std.testing.expectEqual(20, try floodFill(&surface, 0, 0, .{ .color = .white }, 0));
    try std.testing.expect(surface.get(5, 0).eql(.transparent));
    try std.testing.expect(surface.get(3, 0).eql(.white));
    try std.testing.expectEqual(4, try floodFill(&surface, 6, 1, .{ .color = .white, .selection = .{ .left = 6, .top = 1, .right = 8, .bottom = 3 } }, 0));
}

test "ellipse outline and premultiplied gradient" {
    var surface = try Surface.init(std.testing.allocator, 10, 10);
    defer surface.deinit();
    try shape(&surface, .{ .left = 1, .top = 1, .right = 9, .bottom = 9 }, .ellipse, false, .{ .diameter = 1 });
    try std.testing.expectEqual(0, surface.get(5, 5).alpha);
    try gradient(&surface, .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 10, .vertical = 0 }, .transparent, Color.rgba(255, 0, 0, 255), null);
    try std.testing.expectEqual(255, surface.get(5, 5).red);
}

test "stroke uses per-sample pressure and retouch tools alter only painted pixels" {
    var surface = try Surface.init(std.testing.allocator, 24, 12);
    defer surface.deinit();
    try fill(&surface, .{ .color = Color.rgba(100, 100, 100, 255) });
    const untouched = surface.get(0, 0);
    const points = [_]Point{ .{ .horizontal = 2.5, .vertical = 6.5, .pressure = 1 }, .{ .horizontal = 20.5, .vertical = 6.5, .pressure = 0.1 } };
    try stroke(&surface, &points, .{ .diameter = 8, .hardness = 1, .color = .black });
    try std.testing.expect(surface.get(3, 6).red < surface.get(19, 6).red);
    try surface.set(8, 6, .{ .red = 255, .alpha = 255 });
    const before = surface.get(12, 6);
    const dab = [_]Point{.{ .horizontal = 12.5, .vertical = 6.5, .pressure = 1 }};
    try retouch(&surface, &dab, -4, 0, .{ .diameter = 3, .hardness = 1 }, true);
    try std.testing.expect(!surface.get(12, 6).eql(before));
    try std.testing.expect(surface.get(0, 0).eql(untouched));
}
test "dodge and burn change lightness only under the brush" {
    var surface = try Surface.init(std.testing.allocator, 16, 8);
    defer surface.deinit();
    const base = Color.rgba(80, 120, 40, 200);
    try surface.set(8, 4, base);
    const untouched = surface.get(0, 0);
    const dab = [_]Point{.{ .horizontal = 8.5, .vertical = 4.5, .pressure = 1 }};
    try dodgeBurn(&surface, &dab, .dodge, .midtones, 1, .{ .diameter = 3, .hardness = 1 });
    const lightened = surface.get(8, 4);
    try std.testing.expect(lightened.red > base.red and lightened.green > base.green and lightened.blue > base.blue);
    try std.testing.expectEqual(base.alpha, lightened.alpha);
    try dodgeBurn(&surface, &dab, .burn, .highlights, 1, .{ .diameter = 3, .hardness = 1 });
    try dodgeBurn(&surface, &dab, .burn, .highlights, 1, .{ .diameter = 3, .hardness = 1 });
    const darkened = surface.get(8, 4);
    try std.testing.expect(darkened.red < lightened.red and darkened.green < lightened.green and darkened.blue < lightened.blue);
    try std.testing.expectEqual(base.alpha, darkened.alpha);
    try std.testing.expect(surface.get(0, 0).eql(untouched));
    try std.testing.expectError(error.InvalidStrength, dodgeBurn(&surface, &dab, .dodge, .midtones, 2, .{ .diameter = 3 }));
}

test "dodge and burn tonal ranges protect pixels outside their band" {
    var surface = try Surface.init(std.testing.allocator, 9, 3);
    defer surface.deinit();
    try surface.set(2, 1, Color.rgba(30, 30, 30, 255));
    try surface.set(4, 1, Color.rgba(100, 100, 100, 255));
    try surface.set(6, 1, Color.rgba(230, 230, 230, 255));
    const points = [_]Point{.{ .horizontal = 4.5, .vertical = 1.5 }};
    try dodgeBurn(&surface, &points, .dodge, .highlights, 1, .{ .diameter = 9, .hardness = 1 });
    try std.testing.expectEqual(30, surface.get(2, 1).red);
    try std.testing.expectEqual(100, surface.get(4, 1).red);
    try std.testing.expect(surface.get(6, 1).red > 230);
}
