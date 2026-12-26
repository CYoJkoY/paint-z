const std = @import("std");
const Surface = @import("surface.zig").Surface;
const tile_side = @import("surface.zig").tile_side;
const Color = @import("color.zig").Color;
const scale = @import("color.zig").scale;
const blend = @import("blend.zig");
const max_stroke_points = 1_000_000;

pub const Point = struct { horizontal: f64, vertical: f64, pressure: f64 = 1 };
pub const Rect = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,

    pub fn contains(self: Rect, horizontal: i32, vertical: i32) bool {
        return horizontal >= self.left and horizontal < self.right and vertical >= self.top and vertical < self.bottom;
    }

    pub fn joined(self: Rect, other: Rect) Rect {
        return .{
            .left = @min(self.left, other.left),
            .top = @min(self.top, other.top),
            .right = @max(self.right, other.right),
            .bottom = @max(self.bottom, other.bottom),
        };
    }
};

pub const Tip = [64 * 64]u8;

pub const Brush = struct {
    color: Color = .black,
    diameter: f64 = 8,
    hardness: f64 = 1,
    opacity: u8 = 255,
    erase: bool = false,
    tone: ?Tone = null,
    selection: ?Rect = null,
    mask: ?*const @import("selection.zig").Selection = null,
    pixelated: bool = false,
    nib_aspect: f64 = 1,
    tip: ?*const Tip = null,
    spacing: u16 = 20,

    fn validate(self: Brush) !void {
        if (self.tone) |tone| try validateStrength(tone.strength);
        if (self.tip != null and (self.spacing == 0 or self.spacing > 1000)) return error.InvalidBrush;
        if (!std.math.isFinite(self.diameter) or self.diameter <= 0 or self.diameter > 32768 or !std.math.isFinite(self.hardness) or self.hardness < 0 or self.hardness > 1 or !std.math.isFinite(self.nib_aspect) or self.nib_aspect <= 0 or self.nib_aspect > 1) return error.InvalidBrush;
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

fn tipCoverage(tip: *const Tip, column: f64, row: f64, footprint: f64) f64 {
    if (column < 0 or column >= 64 or row < 0 or row >= 64) return 0;
    if (footprint < 2) return @as(f64, @floatFromInt(tip[@as(usize, @intFromFloat(row)) * 64 + @as(usize, @intFromFloat(column))])) / 255;
    const left: usize = @intFromFloat(@max(0, @round(column - footprint / 2)));
    const right: usize = @intFromFloat(@min(64, @round(column + footprint / 2)));
    const top: usize = @intFromFloat(@max(0, @round(row - footprint / 2)));
    const bottom: usize = @intFromFloat(@min(64, @round(row + footprint / 2)));
    var alpha: usize = 0;
    for (top..bottom) |line| {
        for (tip[line * 64 + left .. line * 64 + right]) |value| alpha += value;
    }
    return @as(f64, @floatFromInt(alpha)) / @as(f64, @floatFromInt(255 * (right - left) * (bottom - top)));
}

fn segmentCoverage(point: Point, start: Point, end: Point, brush: Brush) f64 {
    const delta_x = end.horizontal - start.horizontal;
    const delta_y = (end.vertical - start.vertical) / brush.nib_aspect;
    const from_x = point.horizontal - start.horizontal;
    const from_y = (point.vertical - start.vertical) / brush.nib_aspect;
    const length = delta_x * delta_x + delta_y * delta_y;
    const fraction = if (length == 0) 0 else std.math.clamp((from_x * delta_x + from_y * delta_y) / length, 0, 1);
    const pressure = start.pressure * (1 - fraction) + end.pressure * fraction;
    if (pressure == 0) return 0;
    const radius = brush.diameter * pressure / 2;
    const residual_x = from_x - delta_x * fraction;
    const residual_y = from_y - delta_y * fraction;
    if (brush.tip) |tip| {
        const tip_scale = 32 / @max(0.5, radius);
        const column = residual_x * tip_scale + 32;
        const row = residual_y * tip_scale + 32;
        return pressure * tipCoverage(tip, column, row, tip_scale);
    }
    const distance = residual_x * residual_x + residual_y * residual_y;
    if (brush.pixelated) return if (distance <= radius * radius) pressure else 0;
    if (brush.hardness == 1) {
        const inner_radius = radius - 0.5;
        if (inner_radius > 0 and distance <= inner_radius * inner_radius) return pressure;
        const outer_radius = radius + 0.5;
        if (distance >= outer_radius * outer_radius) return 0;
    }
    return pressure * std.math.clamp((radius + 0.5 - @sqrt(distance)) / @max(1, radius * (1 - brush.hardness)), 0, 1);
}

fn apply(surface: *Surface, horizontal: i32, vertical: i32, brush: Brush, coverage: u8) !void {
    if (coverage == 0) return;
    if (brush.selection) |selection| if (!selection.contains(horizontal, vertical)) return;
    const selected = if (brush.mask) |mask| mask.coverage(horizontal, vertical) else 255;
    const opacity = scale(scale(coverage, brush.opacity), selected);
    const original = surface.get(horizontal, vertical);
    try surface.set(horizontal, vertical, brushResult(original, brush, opacity));
}

fn brushResult(original: Color, brush: Brush, opacity: u8) Color {
    if (brush.tone) |tone| return tone.adjust(original, opacity);
    if (brush.erase) {
        var result = original;
        result.alpha = scale(result.alpha, 255 - @as(u32, scale(opacity, brush.color.alpha)));
        return if (result.alpha == 0) .transparent else result;
    }
    return blend.composite(original, brush.color, .normal, opacity);
}

const StrokeBounds = struct { left: usize, top: usize, right: usize, bottom: usize };

fn strokeBounds(surface: Surface, left: f64, top: f64, right: f64, bottom: f64, radius: f64) StrokeBounds {
    const width: f64 = @floatFromInt(surface.width);
    const height: f64 = @floatFromInt(surface.height);
    return .{
        .left = @intFromFloat(std.math.clamp(@floor(left - radius - 1), 0, width)),
        .right = @intFromFloat(std.math.clamp(@ceil(right + radius + 1), 0, width)),
        .top = @intFromFloat(std.math.clamp(@floor(top - radius - 1), 0, height)),
        .bottom = @intFromFloat(std.math.clamp(@ceil(bottom + radius + 1), 0, height)),
    };
}

fn segmentBounds(surface: Surface, start: Point, end: Point, radius: f64) StrokeBounds {
    return strokeBounds(surface, @min(start.horizontal, end.horizontal), @min(start.vertical, end.vertical), @max(start.horizontal, end.horizontal), @max(start.vertical, end.vertical), radius);
}

inline fn coverageAt(column: usize, row: usize, start: Point, end: Point, brush: Brush) u8 {
    const sample: Point = .{ .horizontal = @as(f64, @floatFromInt(column)) + 0.5, .vertical = @as(f64, @floatFromInt(row)) + 0.5 };
    return @intFromFloat(@round(255 * segmentCoverage(sample, start, end, brush)));
}

pub fn stroke(surface: *Surface, points: []const Point, brush: Brush) !void {
    try brush.validate();
    if (points.len == 0) return;
    if (brush.tip != null) {
        var base = try surface.clone();
        defer base.deinit();
        var coverage_map = try StrokeCoverage.init(base);
        defer coverage_map.deinit(surface.allocator);
        _ = try coverage_map.append(surface, base, brush, points);
        return;
    }
    if (points.len > max_stroke_points) return error.TooManyPoints;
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
    const bounds = strokeBounds(surface.*, left, top, right, bottom, radius);
    const width = bounds.right - bounds.left;
    const height = bounds.bottom - bounds.top;
    const coverage = try surface.allocator.alloc(u8, width * height);
    defer surface.allocator.free(coverage);
    @memset(coverage, 0);

    const segments = if (points.len == 1) 1 else points.len - 1;
    for (0..segments) |index| {
        const start = points[if (points.len == 1) 0 else index];
        const end = points[if (points.len == 1) 0 else index + 1];
        const segment = segmentBounds(surface.*, start, end, radius);
        for (segment.top..segment.bottom) |row| for (segment.left..segment.right) |column| {
            const value = coverageAt(column, row, start, end, brush);
            const slot = (row - bounds.top) * width + column - bounds.left;
            coverage[slot] = @max(coverage[slot], value);
        };
    }
    for (bounds.top..bounds.bottom) |row| for (bounds.left..bounds.right) |column| {
        const value = coverage[(row - bounds.top) * width + column - bounds.left];
        if (value != 0) try apply(surface, @intCast(column), @intCast(row), brush, value);
    };
}

pub const StrokeCoverage = struct {
    const Tile = [tile_side * tile_side]u8;

    tiles: []?*Tile,
    count: usize = 0,
    last: Point = undefined,
    dab: ?Rect = null,
    to_stamp: f64 = 0,

    pub fn init(surface: Surface) !StrokeCoverage {
        const tiles = try surface.allocator.alloc(?*Tile, surface.tiles.len);
        @memset(tiles, null);
        return .{ .tiles = tiles };
    }

    fn clear(self: *StrokeCoverage, allocator: std.mem.Allocator) void {
        for (self.tiles) |*slot| {
            if (slot.*) |tile| allocator.destroy(tile);
            slot.* = null;
        }
    }

    pub fn deinit(self: *StrokeCoverage, allocator: std.mem.Allocator) void {
        self.clear(allocator);
        allocator.free(self.tiles);
    }

    pub fn append(self: *StrokeCoverage, target: *Surface, base: Surface, brush: Brush, points: []const Point) !?Rect {
        try brush.validate();
        if (points.len > max_stroke_points - self.count) return error.TooManyPoints;
        for (points) |point| try validatePoint(point);
        if (points.len == 0) return null;
        const initial = self.count == 0;
        var dirty: ?Rect = null;
        if (brush.tip != null) {
            const step = @max(1, brush.diameter * @as(f64, @floatFromInt(brush.spacing)) / 100);
            var start = if (initial) points[0] else self.last;
            if (initial) {
                try self.addSegment(target, base, brush, start, start, &dirty);
                self.to_stamp = step;
            }
            for (points[if (initial) 1 else 0..]) |end| {
                const dx = end.horizontal - start.horizontal;
                const dy = end.vertical - start.vertical;
                const distance = @sqrt(dx * dx + dy * dy);
                while (self.to_stamp <= distance and distance > 0) : (self.to_stamp += step) {
                    const fraction = self.to_stamp / distance;
                    const stamp: Point = .{
                        .horizontal = start.horizontal + dx * fraction,
                        .vertical = start.vertical + dy * fraction,
                        .pressure = start.pressure + (end.pressure - start.pressure) * fraction,
                    };
                    try self.addSegment(target, base, brush, stamp, stamp, &dirty);
                }
                self.to_stamp -= distance;
                start = end;
            }
            self.count += points.len;
            self.last = points[points.len - 1];
            return dirty;
        }
        if (self.count == 1) {
            const reset = try base.clone();
            target.deinit();
            target.* = reset;
            self.clear(target.allocator);
            dirty = self.dab;
            self.dab = null;
        }
        if (initial and points.len == 1) {
            try self.addSegment(target, base, brush, points[0], points[0], &dirty);
            self.dab = dirty;
        } else {
            var start = if (initial) points[0] else self.last;
            for (points[if (initial) 1 else 0..]) |end| {
                try self.addSegment(target, base, brush, start, end, &dirty);
                start = end;
            }
        }
        self.count += points.len;
        self.last = points[points.len - 1];
        return dirty;
    }

    fn addSegment(self: *StrokeCoverage, target: *Surface, base: Surface, brush: Brush, start: Point, end: Point, dirty: *?Rect) !void {
        const bounds = segmentBounds(base, start, end, brush.diameter / 2);
        if (bounds.left == bounds.right or bounds.top == bounds.bottom) return;
        for (bounds.top / tile_side..(bounds.bottom - 1) / tile_side + 1) |tile_row| {
            for (bounds.left / tile_side..(bounds.right - 1) / tile_side + 1) |tile_column| {
                const origin_x = tile_column * tile_side;
                const origin_y = tile_row * tile_side;
                const index = tile_row * base.columns + tile_column;
                const source = base.tiles[index];
                var coverage = self.tiles[index];
                var changed = false;
                var writable: ?[]Color = null;
                for (@max(bounds.top, origin_y)..@min(bounds.bottom, origin_y + tile_side)) |row| {
                    for (@max(bounds.left, origin_x)..@min(bounds.right, origin_x + tile_side)) |column| {
                        const value = coverageAt(column, row, start, end, brush);
                        if (value == 0) continue;
                        const slot = (row - origin_y) * tile_side + column - origin_x;
                        if (coverage) |tile| {
                            if (value <= tile[slot]) continue;
                        }
                        const horizontal: i32 = @intCast(column);
                        const vertical: i32 = @intCast(row);
                        if (brush.selection) |selection| if (!selection.contains(horizontal, vertical)) continue;
                        const selected = if (brush.mask) |mask| mask.coverage(horizontal, vertical) else 255;
                        if (coverage == null) {
                            const tile = try target.allocator.create(Tile);
                            tile.* = @splat(0);
                            self.tiles[index] = tile;
                            coverage = tile;
                        }
                        coverage.?[slot] = value;
                        const opacity = scale(scale(value, brush.opacity), selected);
                        const original: Color = if (source) |tile| tile.pixels[slot] else .transparent;
                        const result = brushResult(original, brush, opacity);
                        const current: Color = if (target.tiles[index]) |tile| tile.pixels[slot] else .transparent;
                        if (current.eql(result)) continue;
                        if (writable == null) writable = try target.writableTile(index);
                        writable.?[slot] = result;
                        changed = true;
                    }
                }
                if (!changed) continue;
                const rect: Rect = .{
                    .left = @intCast(origin_x),
                    .top = @intCast(origin_y),
                    .right = @intCast(@min(base.width, origin_x + tile_side)),
                    .bottom = @intCast(@min(base.height, origin_y + tile_side)),
                };
                dirty.* = if (dirty.*) |previous| previous.joined(rect) else rect;
            }
        }
    }
};

test "hard brush squared-distance fast path preserves antialiased coverage" {
    const start: Point = .{ .horizontal = 4.25, .vertical = 3.5, .pressure = 0.35 };
    const end: Point = .{ .horizontal = 12.75, .vertical = 8.5, .pressure = 0.9 };
    for ([_]f64{ 0.4, 1, 2, 8, 32 }) |diameter| {
        const brush: Brush = .{ .diameter = diameter, .hardness = 1 };
        for (0..24) |row| for (0..24) |column| {
            const sample: Point = .{ .horizontal = @as(f64, @floatFromInt(column)) + 0.5, .vertical = @as(f64, @floatFromInt(row)) + 0.5 };
            const delta_x = end.horizontal - start.horizontal;
            const delta_y = end.vertical - start.vertical;
            const length_squared = delta_x * delta_x + delta_y * delta_y;
            const fraction = std.math.clamp(((sample.horizontal - start.horizontal) * delta_x + (sample.vertical - start.vertical) * delta_y) / length_squared, 0, 1);
            const pressure = start.pressure * (1 - fraction) + end.pressure * fraction;
            const radius = diameter * pressure / 2;
            const distance = @sqrt(distanceSquared(sample, start, end));
            const expected = pressure * std.math.clamp(radius + 0.5 - distance, 0, 1);
            try std.testing.expectApproxEqAbs(expected, segmentCoverage(sample, start, end, brush), 1e-12);
        };
    }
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
    for (coverage.tiles, 0..) |tile, tile_index| {
        const coverage_tile = tile orelse continue;
        const tile_column = tile_index % coverage.columns;
        const tile_row = tile_index / coverage.columns;
        const origin_x = tile_column * tile_side;
        const origin_y = tile_row * tile_side;
        const tile_width = @min(tile_side, @as(usize, destination.width) - origin_x);
        const tile_height = @min(tile_side, @as(usize, destination.height) - origin_y);
        for (0..tile_height) |local_y| for (0..tile_width) |local_x| {
            const horizontal: i32 = @intCast(origin_x + local_x);
            const vertical: i32 = @intCast(origin_y + local_y);
            const weight = coverage_tile.pixels[local_y * tile_side + local_x].alpha;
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
}

pub const Shape = enum { rectangle, ellipse };

pub fn shape(surface: *Surface, bounds: Rect, kind: Shape, filled: bool, brush: Brush) !void {
    try brush.validate();
    if (bounds.left >= bounds.right or bounds.top >= bounds.bottom) return error.InvalidRectangle;
    // Integer bounds put every pixel of a filled rectangle at least half a
    // pixel from its edges, so its coverage is exactly full everywhere and the
    // float distance, clamp, and rounding can be skipped entirely.
    if (kind == .rectangle and filled and brush.mask == null and brush.selection == null) return solidRect(surface, bounds, brush);
    return geometricShape(surface, bounds, kind, filled, brush);
}

noinline fn geometricShape(surface: *Surface, bounds: Rect, kind: Shape, filled: bool, brush: Brush) !void {
    const width = @as(f64, @floatFromInt(@as(i64, bounds.right) - bounds.left));
    const height = @as(f64, @floatFromInt(@as(i64, bounds.bottom) - bounds.top));
    const center_horizontal = @as(f64, @floatFromInt(bounds.left)) + width / 2;
    const center_vertical = @as(f64, @floatFromInt(bounds.top)) + height / 2;
    const first_row: usize = @intCast(std.math.clamp(bounds.top, 0, @as(i32, @intCast(surface.height))));
    const last_row: usize = @intCast(std.math.clamp(bounds.bottom, 0, @as(i32, @intCast(surface.height))));
    const first_column: usize = @intCast(std.math.clamp(bounds.left, 0, @as(i32, @intCast(surface.width))));
    const last_column: usize = @intCast(std.math.clamp(bounds.right, 0, @as(i32, @intCast(surface.width))));
    for (first_row..last_row) |row| {
        const vertical: f64 = @as(f64, @floatFromInt(row)) + 0.5;
        const vertical_distance = switch (kind) {
            .rectangle => height / 2 - @abs(vertical - center_vertical),
            .ellipse => (vertical - center_vertical) / (height / 2),
        };
        const vertical_distance_squared = if (kind == .ellipse) vertical_distance * vertical_distance else 0;
        var column = first_column;
        while (column < last_column) {
            // Pixels inside one tile row segment share a tile, so the segment is
            // resolved once instead of through per-pixel bounds and tile lookups.
            const tile_start = column % tile_side;
            const end = @min(last_column, column + tile_side - tile_start);
            var opacities: [tile_side]u8 = @splat(0);
            var has_coverage = false;
            for (column..end) |current| {
                const horizontal: f64 = @as(f64, @floatFromInt(current)) + 0.5;
                const distance = switch (kind) {
                    .rectangle => @min(width / 2 - @abs(horizontal - center_horizontal), vertical_distance),
                    .ellipse => blk: {
                        const normalized_horizontal = (horizontal - center_horizontal) / (width / 2);
                        break :blk (1 - @sqrt(normalized_horizontal * normalized_horizontal + vertical_distance_squared)) * @min(width, height) / 2;
                    },
                };
                var coverage = std.math.clamp(distance + 0.5, 0, 1);
                if (!filled) coverage *= std.math.clamp(brush.diameter + 0.5 - distance, 0, 1);
                const covered: u8 = @intFromFloat(@round(coverage * 255));
                if (covered == 0) continue;
                if (brush.selection) |selection| if (!selection.contains(@intCast(current), @intCast(row))) continue;
                const mask = if (brush.mask) |selection_mask| selection_mask.coverage(@intCast(current), @intCast(row)) else 255;
                const opacity = scale(scale(covered, brush.opacity), mask);
                if (opacity == 0) continue;
                opacities[current - column] = opacity;
                has_coverage = true;
            }
            if (!has_coverage) {
                column = end;
                continue;
            }
            const segment = try surface.rowSlice((row / tile_side) * surface.columns + column / tile_side, row % tile_side, tile_start, end - column);
            for (segment, column..end) |*pixel, current| {
                const opacity = opacities[current - column];
                if (opacity == 0) continue;
                const original = pixel.*;
                if (brush.erase) {
                    var result = original;
                    result.alpha = scale(result.alpha, 255 - @as(u32, scale(opacity, brush.color.alpha)));
                    if (result.alpha == 0) result = .transparent;
                    pixel.* = result;
                } else if (opacity == 255 and brush.color.alpha == 255) {
                    pixel.* = brush.color;
                } else {
                    pixel.* = blend.composite(original, brush.color, .normal, opacity);
                }
            }
            column = end;
        }
    }
}

noinline fn solidRect(surface: *Surface, bounds: Rect, brush: Brush) !void {
    const last_row: usize = @intCast(std.math.clamp(bounds.bottom, 0, @as(i32, @intCast(surface.height))));
    const last_column: usize = @intCast(std.math.clamp(bounds.right, 0, @as(i32, @intCast(surface.width))));
    const erase_factor: u32 = 255 - @as(u32, scale(brush.opacity, brush.color.alpha));
    // An opaque, non-erasing brush replaces every covered pixel with its own
    // color, so the per-pixel source-over blend is skipped for whole segments.
    const replaces = !brush.erase and brush.opacity == 255 and brush.color.alpha == 255;
    var row: usize = @intCast(std.math.clamp(bounds.top, 0, @as(i32, @intCast(surface.height))));
    while (row < last_row) : (row += 1) {
        var column: usize = @intCast(std.math.clamp(bounds.left, 0, @as(i32, @intCast(surface.width))));
        while (column < last_column) {
            const end = @min(last_column, column + tile_side - column % tile_side);
            const segment = try surface.rowSlice((row / tile_side) * surface.columns + column / tile_side, row % tile_side, column % tile_side, end - column);
            if (replaces) {
                @memset(segment, brush.color);
            } else {
                for (segment) |*pixel| {
                    const original = pixel.*;
                    if (brush.erase) {
                        var result = original;
                        result.alpha = scale(result.alpha, erase_factor);
                        if (result.alpha == 0) result = .transparent;
                        pixel.* = result;
                    } else {
                        pixel.* = blend.composite(original, brush.color, .normal, brush.opacity);
                    }
                }
            }
            column = end;
        }
    }
}

fn similar(left: Color, right: Color, tolerance: u8) bool {
    if (tolerance == 0) return left.eql(right);
    inline for (.{ "red", "green", "blue", "alpha" }) |field| {
        if (@abs(@as(i16, @field(left, field)) - @as(i16, @field(right, field))) > tolerance) return false;
    }
    return true;
}

/// Returns true when every valid pixel is within `tolerance` per channel of `value`.
/// Unallocated tiles read as transparent pixels, matching `Surface.get`.
pub fn withinTolerance(surface: Surface, value: Color, tolerance: u8) bool {
    if (tolerance == 0) return surface.isUniform(value);
    const tolerance_value: i16 = tolerance;
    const matches_transparent = @max(@max(value.red, value.green), @max(value.blue, value.alpha)) <= tolerance_value;
    for (surface.tiles, 0..) |tile, index| {
        const tile_row = index / surface.columns;
        const tile_column = index % surface.columns;
        const width = @min(tile_side, @as(usize, surface.width) - tile_column * tile_side);
        const height = @min(tile_side, @as(usize, surface.height) - tile_row * tile_side);
        const pixels = if (tile) |present| &present.pixels else null;
        if (pixels) |tile_pixels| {
            for (0..height) |row| for (tile_pixels[row * tile_side ..][0..width]) |pixel| {
                if (@abs(@as(i16, pixel.red) - @as(i16, value.red)) > tolerance_value) return false;
                if (@abs(@as(i16, pixel.green) - @as(i16, value.green)) > tolerance_value) return false;
                if (@abs(@as(i16, pixel.blue) - @as(i16, value.blue)) > tolerance_value) return false;
                if (@abs(@as(i16, pixel.alpha) - @as(i16, value.alpha)) > tolerance_value) return false;
            };
        } else if (!matches_transparent) return false;
    }
    return true;
}

pub fn withinToleranceCorners(surface: Surface, value: Color, tolerance: u8) bool {
    const last_horizontal: i32 = @intCast(surface.width - 1);
    const last_vertical: i32 = @intCast(surface.height - 1);
    return similar(surface.get(0, 0), value, tolerance) and
        similar(surface.get(last_horizontal, 0), value, tolerance) and
        similar(surface.get(0, last_vertical), value, tolerance) and
        similar(surface.get(last_horizontal, last_vertical), value, tolerance);
}

test "tolerance check compares every valid source channel and treats empty tiles as transparent" {
    const target = Color.rgba(100, 50, 200, 255);
    const cases = [_]struct { value: Color, tolerance: u8, expected: bool }{
        .{ .value = target, .tolerance = 0, .expected = true },
        .{ .value = .{ .red = 101, .green = 50, .blue = 200, .alpha = 255 }, .tolerance = 1, .expected = true },
        .{ .value = .{ .red = 102, .green = 50, .blue = 200, .alpha = 255 }, .tolerance = 1, .expected = false },
        .{ .value = .{ .red = 100, .green = 51, .blue = 200, .alpha = 255 }, .tolerance = 1, .expected = true },
        .{ .value = .{ .red = 100, .green = 52, .blue = 200, .alpha = 255 }, .tolerance = 1, .expected = false },
        .{ .value = .{ .red = 100, .green = 50, .blue = 201, .alpha = 255 }, .tolerance = 1, .expected = true },
        .{ .value = .{ .red = 100, .green = 50, .blue = 202, .alpha = 255 }, .tolerance = 1, .expected = false },
        .{ .value = .{ .red = 100, .green = 50, .blue = 200, .alpha = 254 }, .tolerance = 1, .expected = true },
        .{ .value = .{ .red = 100, .green = 50, .blue = 200, .alpha = 253 }, .tolerance = 1, .expected = false },
    };
    for (cases) |case| {
        var surface = try Surface.init(std.testing.allocator, 71, 39);
        defer surface.deinit();
        try surface.fill(target);
        try surface.set(70, 38, case.value);
        try std.testing.expectEqual(case.expected, withinTolerance(surface, target, case.tolerance));
    }
    var sparse = try Surface.init(std.testing.allocator, 71, 39);
    defer sparse.deinit();
    try std.testing.expect(withinTolerance(sparse, .{ .red = 3, .green = 4, .blue = 5, .alpha = 4 }, 5));
    try std.testing.expect(withinTolerance(sparse, .transparent, 0));
    try std.testing.expect(!withinTolerance(sparse, .{ .red = 6, .green = 4, .blue = 5, .alpha = 4 }, 5));
    try sparse.fill(Color.rgba(250, 10, 20, 255));
    try std.testing.expect(withinTolerance(sparse, .{ .red = 245, .green = 15, .blue = 15, .alpha = 250 }, 5));
    try std.testing.expect(!withinTolerance(sparse, .{ .red = 245, .green = 15, .blue = 15, .alpha = 250 }, 4));
}

test "fill color similarity keeps the inclusive per-channel tolerance boundary" {
    const colors = [_]Color{
        .transparent,
        .white,
        .{ .green = 1 },
        .{ .alpha = 1 },
        .{ .red = 40, .green = 90, .blue = 210, .alpha = 255 },
        .{ .red = 41, .green = 89, .blue = 209, .alpha = 254 },
    };
    for (colors) |left| for (colors) |right| {
        const difference = @max(
            @max(@abs(@as(i16, left.red) - right.red), @abs(@as(i16, left.green) - right.green)),
            @max(@abs(@as(i16, left.blue) - right.blue), @abs(@as(i16, left.alpha) - right.alpha)),
        );
        for (0..256) |tolerance| {
            try std.testing.expectEqual(@as(i16, @intCast(tolerance)) >= difference, similar(left, right, @intCast(tolerance)));
        }
    };
}

const FillSpan = struct { row: usize, left: usize, right: usize };

fn findFillSpan(surface: *Surface, visited: []bool, visited_counts: []usize, target: Color, tolerance: u8, brush: Brush, row: usize, column: usize) ?FillSpan {
    const width: usize = surface.width;
    const index = row * width + column;
    if (visited[index]) return null;
    const horizontal: i32 = @intCast(column);
    const vertical: i32 = @intCast(row);
    if ((if (brush.selection) |selection| !selection.contains(horizontal, vertical) else false) or
        (if (brush.mask) |mask| !mask.contains(horizontal, vertical) else false) or
        !similar(surface.get(horizontal, vertical), target, tolerance))
    {
        visited[index] = true;
        visited_counts[row] += 1;
        return null;
    }
    var left = column;
    while (left > 0 and !visited[row * width + left - 1]) : (left -= 1) {
        const next_horizontal: i32 = @intCast(left - 1);
        if ((if (brush.selection) |selection| !selection.contains(next_horizontal, vertical) else false) or
            (if (brush.mask) |mask| !mask.contains(next_horizontal, vertical) else false) or
            !similar(surface.get(next_horizontal, vertical), target, tolerance)) break;
    }
    var right = column;
    while (right + 1 < width and !visited[row * width + right + 1]) : (right += 1) {
        const next_horizontal: i32 = @intCast(right + 1);
        if ((if (brush.selection) |selection| !selection.contains(next_horizontal, vertical) else false) or
            (if (brush.mask) |mask| !mask.contains(next_horizontal, vertical) else false) or
            !similar(surface.get(next_horizontal, vertical), target, tolerance)) break;
    }
    @memset(visited[row * width + left ..][0 .. right - left + 1], true);
    visited_counts[row] += right - left + 1;
    return .{ .row = row, .left = left, .right = right };
}

fn queueFillSpans(surface: *Surface, visited: []bool, visited_counts: []usize, target: Color, tolerance: u8, brush: Brush, row: usize, left: usize, right: usize, spans: *std.ArrayList(FillSpan)) !void {
    if (visited_counts[row] == surface.width) return;
    var column = left;
    while (column <= right) {
        if (findFillSpan(surface, visited, visited_counts, target, tolerance, brush, row, column)) |span| {
            try spans.append(surface.allocator, span);
            column = span.right + 1;
        } else column += 1;
    }
}

fn paintFillSpan(surface: *Surface, span: FillSpan, brush: Brush) !usize {
    var changed: usize = 0;
    var column = span.left;
    while (column <= span.right) {
        const tile_column = column / tile_side;
        const end = @min(span.right + 1, (tile_column + 1) * tile_side);
        const segment = try surface.rowSlice((span.row / tile_side) * surface.columns + tile_column, span.row % tile_side, column % tile_side, end - column);
        for (segment, column..) |*pixel, horizontal| {
            const selected = if (brush.mask) |mask| mask.coverage(@intCast(horizontal), @intCast(span.row)) else 255;
            const opacity = scale(scale(255, brush.opacity), selected);
            pixel.* = brushResult(pixel.*, brush, opacity);
            changed += 1;
        }
        column = end;
    }
    return changed;
}

pub fn floodFill(surface: *Surface, horizontal: i32, vertical: i32, brush: Brush, tolerance: u8) !usize {
    try brush.validate();
    if (horizontal < 0 or vertical < 0 or horizontal >= surface.width or vertical >= surface.height) return 0;
    if (brush.selection) |selection| if (!selection.contains(horizontal, vertical)) return 0;
    const target = surface.get(horizontal, vertical);
    if (tolerance == 0 and brush.selection == null and brush.mask == null and surface.isUniform(target)) {
        try surface.fill(brushResult(target, brush, brush.opacity));
        return @as(usize, surface.width) * surface.height;
    }
    const count = @as(usize, surface.width) * surface.height;
    const visited = try surface.allocator.alloc(bool, count);
    defer surface.allocator.free(visited);
    @memset(visited, false);
    const height: usize = surface.height;
    const visited_counts = try surface.allocator.alloc(usize, height);
    defer surface.allocator.free(visited_counts);
    @memset(visited_counts, 0);
    var spans: std.ArrayList(FillSpan) = .empty;
    defer spans.deinit(surface.allocator);
    const first = findFillSpan(surface, visited, visited_counts, target, tolerance, brush, @intCast(vertical), @intCast(horizontal)) orelse return 0;
    try spans.append(surface.allocator, first);
    var changed: usize = 0;
    while (spans.pop()) |span| {
        changed += try paintFillSpan(surface, span, brush);
        if (span.row > 0) try queueFillSpans(surface, visited, visited_counts, target, tolerance, brush, span.row - 1, span.left, span.right, &spans);
        if (span.row + 1 < height) try queueFillSpans(surface, visited, visited_counts, target, tolerance, brush, span.row + 1, span.left, span.right, &spans);
    }
    return changed;
}

pub fn gradient(surface: *Surface, start: Point, end: Point, first: Color, last: Color, selection: ?Rect) !void {
    return gradientMasked(surface, start, end, first, last, selection, null);
}

pub const GradientKind = enum { linear, radial, reflected, conic, diamond, spiral_cw, spiral_ccw };
pub const GradientRepeat = enum { none, wrap, mirror };
pub const GradientOptions = struct {
    kind: GradientKind = .linear,
    repeat: GradientRepeat = .none,
    dither: bool = false,
    transparency: bool = false,
    reverse: bool = false,
};
pub const GradientStop = struct { position: f64, color: Color };

pub fn gradientMasked(surface: *Surface, start: Point, end: Point, first: Color, last: Color, selection: ?Rect, mask: ?*const @import("selection.zig").Selection) !void {
    return gradientMaskedKind(surface, start, end, first, last, selection, mask, .linear);
}

pub fn gradientMaskedKind(surface: *Surface, start: Point, end: Point, first: Color, last: Color, selection: ?Rect, mask: ?*const @import("selection.zig").Selection, kind: GradientKind) !void {
    return gradientMaskedStops(surface, start, end, &.{ .{ .position = 0, .color = first }, .{ .position = 1, .color = last } }, selection, mask, kind, false);
}

pub fn gradientMaskedStops(surface: *Surface, start: Point, end: Point, stops: []const GradientStop, selection: ?Rect, mask: ?*const @import("selection.zig").Selection, kind: GradientKind, dither: bool) !void {
    return gradientWithOptions(surface, start, end, stops, selection, mask, .{ .kind = kind, .dither = dither });
}

pub fn gradientWithOptions(surface: *Surface, start: Point, end: Point, stops: []const GradientStop, selection: ?Rect, mask: ?*const @import("selection.zig").Selection, options: GradientOptions) !void {
    try validatePoint(start);
    try validatePoint(end);
    if (stops.len < 2 or stops[0].position != 0 or stops[stops.len - 1].position != 1) return error.InvalidGradientStops;
    for (stops, 0..) |stop, index| {
        if (!std.math.isFinite(stop.position) or stop.position < 0 or stop.position > 1 or (index > 0 and stop.position <= stops[index - 1].position)) return error.InvalidGradientStops;
    }
    const delta_horizontal = end.horizontal - start.horizontal;
    const delta_vertical = end.vertical - start.vertical;
    const length_squared = delta_horizontal * delta_horizontal + delta_vertical * delta_vertical;
    if (length_squared == 0) return error.InvalidGradient;
    const length = @sqrt(length_squared);
    const angle = std.math.atan2(delta_vertical, delta_horizontal);
    const width: usize = @intCast(surface.width);
    const allocator = surface.allocator;
    const row_original = try allocator.alloc(Color, width);
    defer allocator.free(row_original);
    const row_output = try allocator.alloc(Color, width);
    defer allocator.free(row_output);
    for (0..surface.height) |row| {
        loadRow(surface.*, row, row_original);
        @memcpy(row_output, row_original);
        for (0..width) |column| {
            const original = row_original[column];
            const center_horizontal = @as(f64, @floatFromInt(column)) + 0.5 - start.horizontal;
            const center_vertical = @as(f64, @floatFromInt(row)) + 0.5 - start.vertical;
            const projected = (center_horizontal * delta_horizontal + center_vertical * delta_vertical) / length_squared;
            const position = switch (options.kind) {
                .linear => projected,
                .reflected => @abs(projected),
                .diamond => @abs(projected) + @abs(center_vertical * delta_horizontal - center_horizontal * delta_vertical) / length_squared,
                .radial => @sqrt(center_horizontal * center_horizontal + center_vertical * center_vertical) / length,
                .conic, .spiral_cw, .spiral_ccw => angular: {
                    if (center_horizontal == 0 and center_vertical == 0) break :angular @as(f64, 0);
                    const turn = (std.math.atan2(center_vertical, center_horizontal) - angle) / (2 * std.math.pi);
                    const radius = @sqrt(center_horizontal * center_horizontal + center_vertical * center_vertical) / length;
                    const phase = switch (options.kind) {
                        .spiral_cw => radius - turn,
                        .spiral_ccw => radius + turn,
                        else => turn,
                    };
                    break :angular @mod(phase, 1) * (if (options.repeat == .mirror) @as(f64, 2) else 1);
                },
            };
            const fraction = switch (options.repeat) {
                .none => std.math.clamp(position, 0, 1),
                .wrap => @mod(position, 1),
                .mirror => 1 - @abs(@mod(position, 2) - 1),
            };
            var stop_index: usize = 1;
            while (stop_index + 1 < stops.len and fraction > stops[stop_index].position) : (stop_index += 1) {}
            const left = stops[stop_index - 1];
            const right = stops[stop_index];
            const local_fraction = std.math.clamp((fraction - left.position) / (right.position - left.position), 0, 1);
            const alpha = (1 - local_fraction) * @as(f64, @floatFromInt(left.color.alpha)) + local_fraction * @as(f64, @floatFromInt(right.color.alpha));
            const coverage: u8 = if (mask) |active| active.coverage(@intCast(column), @intCast(row)) else 255;
            if (options.transparency) {
                const start_alpha = @as(f64, @floatFromInt(stops[0].color.alpha));
                const end_alpha = @as(f64, @floatFromInt(stops[stops.len - 1].color.alpha));
                const start_fade = if (options.reverse) 255 - start_alpha else start_alpha;
                const end_fade = if (options.reverse) end_alpha else 255 - end_alpha;
                const fade = (1 - fraction) * start_fade + fraction * end_fade;
                const selected: u8 = if (selection) |rect| if (rect.contains(@intCast(column), @intCast(row))) 255 else 0 else 255;
                const weight = @as(f64, @floatFromInt(scale(coverage, selected))) / 255;
                const result_alpha: u8 = @intFromFloat(@round(@as(f64, @floatFromInt(original.alpha)) * (1 - weight + weight * fade / 255)));
                row_output[column] = .{ .red = original.red, .green = original.green, .blue = original.blue, .alpha = result_alpha };
                continue;
            }
            if (selection) |rect| if (!rect.contains(@intCast(column), @intCast(row))) continue;
            var value: Color = .{ .alpha = @intFromFloat(@round(alpha)) };
            if (alpha > 0) inline for (.{ "red", "green", "blue" }) |field| {
                const channel = ((1 - local_fraction) * @as(f64, @floatFromInt(@as(u32, @field(left.color, field)) * left.color.alpha)) + local_fraction * @as(f64, @floatFromInt(@as(u32, @field(right.color, field)) * right.color.alpha))) / alpha;
                @field(value, field) = @intFromFloat(@round(channel + if (options.dither) bayerOffset(column, row) else 0));
            };
            row_output[column] = if (coverage == 255 and value.alpha == 255) value else brushResult(original, .{ .color = value }, coverage);
        }
        const tile_row = row / tile_side;
        const local_row = row % tile_side;
        for (0..surface.columns) |tile_column| {
            const left = tile_column * tile_side;
            const segment_width = @min(tile_side, width - left);
            var changed = false;
            for (row_output[left..][0..segment_width], row_original[left..][0..segment_width]) |next, previous| if (!next.eql(previous)) {
                changed = true;
                break;
            };
            if (!changed) continue;
            const destination = try surface.rowSlice(tile_row * surface.columns + tile_column, local_row, 0, segment_width);
            @memcpy(destination, row_output[left..][0..segment_width]);
        }
    }
}

fn loadRow(source: Surface, row: usize, destination: []Color) void {
    @memset(destination, .transparent);
    const tile_row = row / tile_side;
    for (0..source.columns) |tile_column| {
        const left = tile_column * tile_side;
        const length = @min(tile_side, @as(usize, source.width) - left);
        const tile = source.tiles[tile_row * source.columns + tile_column] orelse continue;
        @memcpy(destination[left..][0..length], tile.pixels[(row % tile_side) * tile_side ..][0..length]);
    }
}

fn bayerOffset(column: usize, row: usize) f64 {
    const matrix = [8][8]u8{
        .{ 0, 48, 12, 60, 3, 51, 15, 63 }, .{ 32, 16, 44, 28, 35, 19, 47, 31 },
        .{ 8, 56, 4, 52, 11, 59, 7, 55 },  .{ 40, 24, 36, 20, 43, 27, 39, 23 },
        .{ 2, 50, 14, 62, 1, 49, 13, 61 }, .{ 34, 18, 46, 30, 33, 17, 45, 29 },
        .{ 10, 58, 6, 54, 9, 57, 5, 53 },  .{ 42, 26, 38, 22, 41, 25, 37, 21 },
    };
    return (@as(f64, @floatFromInt(matrix[row % 8][column % 8])) + 0.5) / 64 - 0.5;
}
pub fn fill(surface: *Surface, brush: Brush) !void {
    try brush.validate();
    for (0..surface.height) |row| for (0..surface.width) |column| try apply(surface, @intCast(column), @intCast(row), brush, 255);
}

pub fn cloneStamp(destination: *Surface, source: Surface, points: []const Point, offset_horizontal: i64, offset_vertical: i64, brush: Brush) !void {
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
        const mapped_horizontal = @as(i64, horizontal) +| offset_horizontal;
        const mapped_vertical = @as(i64, vertical) +| offset_vertical;
        if (mapped_horizontal < 0 or mapped_vertical < 0 or mapped_horizontal >= source.width or mapped_vertical >= source.height) continue;
        try destination.set(horizontal, vertical, blend.composite(destination.get(horizontal, vertical), snapshot.get(@intCast(mapped_horizontal), @intCast(mapped_vertical)), .normal, coverage.get(horizontal, vertical).alpha));
    };
}

pub const DodgeBurn = enum { dodge, burn };
pub const DodgeBurnRange = enum { all, highlights, midtones, shadows };
pub const lighting_strength = 100.0 / 255.0;

fn validateStrength(strength: f64) !void {
    if (!std.math.isFinite(strength) or strength < 0 or strength > 1) return error.InvalidStrength;
}

fn lightnessSum(color: Color) u16 {
    return @as(u16, @max(color.red, color.green, color.blue)) + @min(color.red, color.green, color.blue);
}

/// Lighten (`dodge`) or darken (`burn`) the painted pixels while preserving
/// their HSL hue and saturation, keeping alpha untouched. `strength` (0..1) is
/// the fraction of remaining lightness toward white or black at full coverage.
pub fn dodgeBurn(destination: *Surface, points: []const Point, mode: DodgeBurn, range: DodgeBurnRange, strength: f64, brush: Brush) !void {
    var tonal = brush;
    tonal.tone = .{ .mode = mode, .range = range, .strength = strength };
    try stroke(destination, points, tonal);
}

pub const Tone = struct {
    mode: DodgeBurn,
    range: DodgeBurnRange = .all,
    strength: f64 = lighting_strength,

    fn adjust(self: Tone, original: Color, weight: u8) Color {
        if (weight == 0 or original.alpha == 0) return original;
        const lightness = @as(f64, @floatFromInt(lightnessSum(original))) / 510;
        const tonal_weight = switch (self.range) {
            .all => 1,
            .shadows => 1 - smoothstep(0.18, 0.55, lightness),
            .midtones => smoothstep(0.12, 0.42, lightness) * (1 - smoothstep(0.58, 0.88, lightness)),
            .highlights => smoothstep(0.45, 0.82, lightness),
        };
        const amount = self.strength * @as(f64, @floatFromInt(weight)) / 255 * tonal_weight;
        if (amount == 0) return original;
        const target = if (self.mode == .dodge) lightness + (1 - lightness) * amount else lightness * (1 - amount);
        const envelope = 1 - @abs(2 * lightness - 1);
        const chroma_scale = if (envelope == 0) 0 else (1 - @abs(2 * target - 1)) / envelope;
        var shaded = original;
        inline for (.{ "red", "green", "blue" }) |field| {
            const channel = @as(f64, @floatFromInt(@field(original, field)));
            const adjusted = 255 * target + (channel - 255 * lightness) * chroma_scale;
            @field(shaded, field) = @intFromFloat(@round(std.math.clamp(adjusted, 0, 255)));
        }
        return shaded;
    }
};

const ReliefWindow = struct {
    sum: i64 = 0,
    slope: i64 = 0,

    fn slide(self: *ReliefWindow, radius: i32, leaving: i64, entering: i64) void {
        self.slope += (radius + 1) * leaving + radius * entering - self.sum;
        self.sum += entering - leaving;
    }
};

fn relief(color: Color) i64 {
    return @as(i64, color.alpha) * (1530 + lightnessSum(color));
}

pub fn autoLight(destination: *Surface, mask: ?*const @import("selection.zig").Selection, strength: f64) !bool {
    try validateStrength(strength);
    if (strength == 0) return false;
    var source = try destination.clone();
    defer source.deinit();
    const radius: i32 = @intCast(std.math.clamp(@min(source.width, source.height) / 24, 2, 48));
    const side: i64 = 2 * radius + 1;
    const peak = @divExact(side * (side * side - 1), 6) * relief(.white);
    const factor = strength / @as(f64, @floatFromInt(peak));
    const columns = try source.allocator.alloc(ReliefWindow, source.width);
    defer source.allocator.free(columns);
    @memset(columns, .{});
    var changed = false;
    var vertical = -radius;
    while (vertical < source.height) : (vertical += 1) {
        for (columns, 0..) |*column, index| {
            const horizontal: i32 = @intCast(index);
            column.slide(radius, relief(source.get(horizontal, vertical - radius - 1)), relief(source.get(horizontal, vertical + radius)));
        }
        if (vertical < 0) continue;
        var window: ReliefWindow = .{};
        var horizontal = -radius;
        while (horizontal < source.width) : (horizontal += 1) {
            const leaving: ReliefWindow = if (horizontal > radius) columns[@intCast(horizontal - radius - 1)] else .{};
            const entering: ReliefWindow = if (horizontal + radius < source.width) columns[@intCast(horizontal + radius)] else .{};
            window.slide(radius, leaving.sum, entering.sum);
            window.slope += entering.slope - leaving.slope;
            if (horizontal < 0 or window.slope == 0) continue;
            const original = source.get(horizontal, vertical);
            if (original.alpha == 0) continue;
            const weight = if (mask) |selection| selection.coverage(horizontal, vertical) else 255;
            const tone: Tone = .{
                .mode = if (window.slope > 0) .dodge else .burn,
                .strength = factor * @as(f64, @floatFromInt(@abs(window.slope))),
            };
            const result = tone.adjust(original, weight);
            if (result.eql(original)) continue;
            try destination.setChanged(horizontal, vertical, result);
            changed = true;
        }
    }
    return changed;
}

fn smoothstep(edge0: f64, edge1: f64, value: f64) f64 {
    const normalized = std.math.clamp((value - edge0) / (edge1 - edge0), 0, 1);
    return normalized * normalized * (3 - 2 * normalized);
}

pub const LiquifyMode = enum { push, pinch, bloat, twirl, smooth };

fn bilinear(surface: Surface, horizontal: f64, vertical: f64) Color {
    const column: i32 = @intFromFloat(@floor(horizontal));
    const row: i32 = @intFromFloat(@floor(vertical));
    const fraction_horizontal = horizontal - @floor(horizontal);
    const fraction_vertical = vertical - @floor(vertical);
    var alpha: f64 = 0;
    var channels: [3]f64 = @splat(0);
    for (0..2) |row_offset| for (0..2) |column_offset| {
        const weight = (if (column_offset == 0) 1 - fraction_horizontal else fraction_horizontal) * (if (row_offset == 0) 1 - fraction_vertical else fraction_vertical);
        if (weight == 0) continue;
        const value = surface.get(column + @as(i32, @intCast(column_offset)), row + @as(i32, @intCast(row_offset)));
        const weighted_alpha = @as(f64, @floatFromInt(value.alpha)) * weight;
        alpha += weighted_alpha;
        inline for (.{ "red", "green", "blue" }, 0..) |field, index| channels[index] += @as(f64, @floatFromInt(@field(value, field))) * weighted_alpha;
    };
    if (alpha < 0.5) return .transparent;
    var result: Color = .{ .alpha = @intFromFloat(@round(std.math.clamp(alpha, 0, 255))) };
    inline for (.{ "red", "green", "blue" }, 0..) |field, index| @field(result, field) = @intFromFloat(@round(std.math.clamp(channels[index] / alpha, 0, 255)));
    return result;
}

/// Warp painted pixels around a brush path: `push` drags them with the stroke,
/// `pinch` and `bloat` contract or expand toward the dab centre, `twirl`
/// rotates them around it and `smooth` averages them toward their neighbours.
/// Every dab reads the snapshot taken when the operation started, so the
/// result does not depend on the order in which pixels are visited.
pub fn liquify(destination: *Surface, points: []const Point, mode: LiquifyMode, strength: f64, brush: Brush) !void {
    try brush.validate();
    if (!std.math.isFinite(strength) or strength < 0 or strength > 1) return error.InvalidStrength;
    if (points.len == 0) return;
    if (points.len > 1_000_000) return error.TooManyPoints;
    for (points) |point| try validatePoint(point);
    var snapshot = try destination.clone();
    defer snapshot.deinit();
    const radius = brush.diameter / 2;
    if (radius < 0.5) return;
    const falloff = @max(0.5, radius * (1 - brush.hardness));
    var index: usize = 0;
    while (index < points.len) : (index += 1) {
        const start = points[index];
        const end = if (index + 1 < points.len) points[index + 1] else start;
        const center_horizontal = (start.horizontal + end.horizontal) / 2;
        const center_vertical = (start.vertical + end.vertical) / 2;
        const pressure = (start.pressure + end.pressure) / 2;
        const push_horizontal = end.horizontal - start.horizontal;
        const push_vertical = end.vertical - start.vertical;
        if (mode == .push and push_horizontal == 0 and push_vertical == 0) continue;
        const dab_radius = radius * pressure;
        if (dab_radius < 0.5) continue;
        const left: i32 = @intFromFloat(@max(0, @floor(center_horizontal - dab_radius)));
        const top: i32 = @intFromFloat(@max(0, @floor(center_vertical - dab_radius)));
        const right: i32 = @intFromFloat(@min(@as(f64, @floatFromInt(destination.width)), @ceil(center_horizontal + dab_radius)));
        const bottom: i32 = @intFromFloat(@min(@as(f64, @floatFromInt(destination.height)), @ceil(center_vertical + dab_radius)));
        for (@as(usize, @intCast(top))..@as(usize, @intCast(bottom))) |row| for (@as(usize, @intCast(left))..@as(usize, @intCast(right))) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            if (brush.selection) |selection| if (!selection.contains(horizontal, vertical)) continue;
            const selected = if (brush.mask) |mask| mask.coverage(horizontal, vertical) else 255;
            if (selected == 0) continue;
            const delta_horizontal = @as(f64, @floatFromInt(column)) + 0.5 - center_horizontal;
            const delta_vertical = @as(f64, @floatFromInt(row)) + 0.5 - center_vertical;
            const distance = @sqrt(delta_horizontal * delta_horizontal + delta_vertical * delta_vertical);
            if (distance >= dab_radius) continue;
            const weight = std.math.clamp((dab_radius + 0.5 - distance) / falloff, 0, 1) * strength * @as(f64, @floatFromInt(selected)) / 255;
            if (weight <= 0) continue;
            var source_horizontal = @as(f64, @floatFromInt(column)) + 0.5;
            var source_vertical = @as(f64, @floatFromInt(row)) + 0.5;
            switch (mode) {
                .push => {
                    source_horizontal -= push_horizontal * weight;
                    source_vertical -= push_vertical * weight;
                },
                .pinch, .bloat => {
                    const factor = if (mode == .pinch) 1 + weight else 1 / (1 + weight);
                    source_horizontal = center_horizontal + delta_horizontal * factor;
                    source_vertical = center_vertical + delta_vertical * factor;
                },
                .twirl => {
                    const angle = weight * std.math.pi / 2;
                    const cosine = @cos(angle);
                    const sine = @sin(angle);
                    source_horizontal = center_horizontal + delta_horizontal * cosine - delta_vertical * sine;
                    source_vertical = center_vertical + delta_horizontal * sine + delta_vertical * cosine;
                },
                .smooth => {
                    var sum: [4]f64 = @splat(0);
                    var count: f64 = 0;
                    for (0..3) |offset_y| for (0..3) |offset_x| {
                        const value = snapshot.get(horizontal + @as(i32, @intCast(offset_x)) - 1, vertical + @as(i32, @intCast(offset_y)) - 1);
                        if (value.alpha == 0) continue;
                        const alpha: f64 = @floatFromInt(value.alpha);
                        sum[0] += @as(f64, @floatFromInt(value.red)) * alpha;
                        sum[1] += @as(f64, @floatFromInt(value.green)) * alpha;
                        sum[2] += @as(f64, @floatFromInt(value.blue)) * alpha;
                        sum[3] += alpha;
                        count += 1;
                    };
                    if (count == 0) continue;
                    var averaged: Color = .{ .alpha = @intFromFloat(@round(sum[3] / count)) };
                    inline for (.{ "red", "green", "blue" }, 0..) |field, channel| @field(averaged, field) = @intFromFloat(@round(sum[channel] / sum[3]));
                    const original = snapshot.get(horizontal, vertical);
                    try destination.set(horizontal, vertical, mix(original, averaged, weight));
                    continue;
                },
            }
            const warped = bilinear(snapshot, source_horizontal - 0.5, source_vertical - 0.5);
            try destination.set(horizontal, vertical, if (mode == .push) mix(snapshot.get(horizontal, vertical), warped, weight) else warped);
        };
    }
}

fn mix(first: Color, second: Color, amount: f64) Color {
    var result: Color = .{};
    inline for (.{ "red", "green", "blue", "alpha" }) |field| {
        const value = @as(f64, @floatFromInt(@field(first, field))) * (1 - amount) + @as(f64, @floatFromInt(@field(second, field))) * amount;
        @field(result, field) = @intFromFloat(@round(std.math.clamp(value, 0, 255)));
    }
    return result;
}

test "liquify pushes, pinches and twirls inside the dab while leaving the rest intact" {
    var surface = try Surface.init(std.testing.allocator, 16, 16);
    defer surface.deinit();
    try surface.set(7, 8, .white);
    try surface.set(8, 8, .white);
    try surface.set(9, 8, .white);
    const dab = [_]Point{ .{ .horizontal = 8, .vertical = 8 }, .{ .horizontal = 10, .vertical = 8 } };
    try liquify(&surface, &dab, .push, 1, .{ .diameter = 9, .hardness = 1 });
    try std.testing.expectEqual(0, surface.get(7, 8).alpha);
    try std.testing.expectEqual(255, surface.get(9, 8).alpha);
    try std.testing.expectEqual(0, surface.get(0, 0).alpha);
    try liquify(&surface, &dab, .pinch, 1, .{ .diameter = 9, .hardness = 1 });
    try liquify(&surface, &dab, .twirl, 1, .{ .diameter = 9, .hardness = 1 });
    try liquify(&surface, &dab, .smooth, 1, .{ .diameter = 9, .hardness = 1 });
    try std.testing.expectError(error.InvalidStrength, liquify(&surface, &dab, .push, 2, .{ .diameter = 9 }));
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

test "full-width flood spans preserve every row across tile boundaries" {
    const width = 71;
    const height = 39;
    var surface = try Surface.init(std.testing.allocator, width, height);
    defer surface.deinit();
    for (0..height) |row| for (0..width) |column| try surface.set(@intCast(column), @intCast(row), .{ .red = 34, .green = 119, .blue = 200, .alpha = 255 });
    try std.testing.expectEqual(@as(usize, width * height), try floodFill(&surface, 0, 0, .{ .color = Color.rgba(255, 153, 68, 255) }, 0));
    for (0..height) |row| for (0..width) |column| try std.testing.expect(surface.get(@intCast(column), @intCast(row)).eql(Color.rgba(255, 153, 68, 255)));
}

test "uniform zero-tolerance flood uses the same brush result across tiles" {
    const width = 71;
    const height = 39;
    const original = Color.rgba(34, 119, 200, 255);
    const cases = [_]Brush{
        .{ .color = Color.rgba(230, 40, 120, 190), .opacity = 173 },
        .{ .color = Color.rgba(12, 190, 70, 128), .opacity = 91, .erase = true },
        .{ .color = .white, .opacity = 0 },
    };
    for (cases) |brush| {
        var actual = try Surface.init(std.testing.allocator, width, height);
        defer actual.deinit();
        try actual.fill(original);
        var expected = try actual.clone();
        defer expected.deinit();
        for (0..height) |row| for (0..width) |column| try apply(&expected, @intCast(column), @intCast(row), brush, 255);
        try std.testing.expectEqual(@as(usize, width * height), try floodFill(&actual, 0, 0, brush, 0));
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expect(expected.get(@intCast(column), @intCast(row)).eql(actual.get(@intCast(column), @intCast(row))));
        };
    }
}

test "nonzero-tolerance flood matches a per-pixel reference on a uniform region" {
    const width = 71;
    const height = 39;
    const brush: Brush = .{ .color = Color.rgba(220, 40, 120, 190), .opacity = 173 };
    var actual = try Surface.init(std.testing.allocator, width, height);
    defer actual.deinit();
    for (0..height) |row| for (0..width) |column| {
        try actual.set(@intCast(column), @intCast(row), .{
            .red = 100 + @as(u8, @intCast((column + row) % 4)),
            .green = 80,
            .blue = 60,
            .alpha = 255,
        });
    };
    var expected = try actual.clone();
    defer expected.deinit();
    for (0..height) |row| for (0..width) |column| {
        try apply(&expected, @intCast(column), @intCast(row), brush, 255);
    };
    try std.testing.expectEqual(@as(usize, width * height), try floodFill(&actual, 0, 0, brush, 3));
    for (0..height) |row| for (0..width) |column| {
        try std.testing.expect(expected.get(@intCast(column), @intCast(row)).eql(actual.get(@intCast(column), @intCast(row))));
    };
}

test "span flood fill matches the per-pixel reference across tiles and clips" {
    const Selection = @import("selection.zig").Selection;
    const width = 71;
    const height = 39;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    for (0..height) |row| for (0..width) |column| {
        const block = (column / 8 + row / 6) % 4;
        const base: u8 = @intCast(block * 48);
        try source.set(@intCast(column), @intCast(row), .{ .red = base + @as(u8, @intCast((column + row) % 4)), .green = base, .blue = base, .alpha = 255 });
    };
    var mask = try Selection.init(std.testing.allocator, width, height);
    defer mask.deinit();
    for (0..height) |row| for (0..width) |column| {
        const alpha: u8 = if ((column * 5 + row * 3) % 9 == 0) 0 else if ((column + row) % 7 == 0) 96 else 255;
        if (alpha != 0) try mask.mask.set(@intCast(column), @intCast(row), .{ .alpha = alpha });
    };
    const brush: Brush = .{
        .color = Color.rgba(230, 40, 120, 190),
        .opacity = 173,
        .selection = .{ .left = 3, .top = 2, .right = 68, .bottom = 37 },
        .mask = &mask,
    };
    var expected = try source.clone();
    defer expected.deinit();
    const count = @as(usize, width) * height;
    const visited = try std.testing.allocator.alloc(bool, count);
    defer std.testing.allocator.free(visited);
    @memset(visited, false);
    var queue: std.ArrayList(usize) = .empty;
    defer queue.deinit(std.testing.allocator);
    const seed_column: i32 = 7;
    const seed_row: i32 = 5;
    const target = expected.get(seed_column, seed_row);
    const seed = @as(usize, @intCast(seed_row)) * width + @as(usize, @intCast(seed_column));
    try queue.append(std.testing.allocator, seed);
    visited[seed] = true;
    var reference_changed: usize = 0;
    var cursor: usize = 0;
    while (cursor < queue.items.len) : (cursor += 1) {
        const index = queue.items[cursor];
        const column: i32 = @intCast(index % width);
        const row: i32 = @intCast(index / width);
        if (!brush.selection.?.contains(column, row) or !mask.contains(column, row) or !similar(expected.get(column, row), target, 3)) continue;
        try apply(&expected, column, row, brush, 255);
        reference_changed += 1;
        for ([_][2]i32{ .{ column - 1, row }, .{ column + 1, row }, .{ column, row - 1 }, .{ column, row + 1 } }) |neighbor| {
            if (neighbor[0] < 0 or neighbor[1] < 0 or neighbor[0] >= width or neighbor[1] >= height) continue;
            const next = @as(usize, @intCast(neighbor[1])) * width + @as(usize, @intCast(neighbor[0]));
            if (visited[next]) continue;
            try queue.append(std.testing.allocator, next);
            visited[next] = true;
        }
    }
    var actual = try source.clone();
    defer actual.deinit();
    try std.testing.expectEqual(reference_changed, try floodFill(&actual, seed_column, seed_row, brush, 3));
    for (0..height) |row| for (0..width) |column| {
        try std.testing.expect(expected.get(@intCast(column), @intCast(row)).eql(actual.get(@intCast(column), @intCast(row))));
    };
    try std.testing.expectEqual(@as(usize, 0), try floodFill(&actual, 2, 2, brush, 3));
}

test "ellipse outline and premultiplied gradient" {
    var surface = try Surface.init(std.testing.allocator, 10, 10);
    defer surface.deinit();
    try shape(&surface, .{ .left = 1, .top = 1, .right = 9, .bottom = 9 }, .ellipse, false, .{ .diameter = 1 });
    try std.testing.expectEqual(0, surface.get(5, 5).alpha);
    try gradient(&surface, .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 10, .vertical = 0 }, .transparent, Color.rgba(255, 0, 0, 255), null);
    try std.testing.expectEqual(255, surface.get(5, 5).red);
}

test "opaque solid rectangles replace pixels instead of blending them" {
    const width = 45;
    const height = 33;
    const bounds: Rect = .{ .left = -4, .top = 5, .right = 38, .bottom = 30 };
    const cases = [_]struct { brush: Brush, replaces: bool }{
        .{ .brush = .{ .color = Color.rgba(20, 200, 90, 255) }, .replaces = true },
        .{ .brush = .{ .color = Color.rgba(20, 200, 90, 255), .opacity = 254 }, .replaces = false },
        .{ .brush = .{ .color = Color.rgba(20, 200, 90, 254) }, .replaces = false },
        .{ .brush = .{ .color = Color.rgba(20, 200, 90, 255), .erase = true }, .replaces = false },
    };
    for (cases) |case| {
        var surface = try Surface.init(std.testing.allocator, width, height);
        defer surface.deinit();
        var reference = try Surface.init(std.testing.allocator, width, height);
        defer reference.deinit();
        for (0..height) |row| for (0..width) |column| {
            const pixel = Color.rgba(@truncate(column * 3), @truncate(row * 5), 77, @truncate(40 + column));
            try surface.set(@intCast(column), @intCast(row), pixel);
            try reference.set(@intCast(column), @intCast(row), pixel);
        };
        try shape(&surface, bounds, .rectangle, true, case.brush);
        for (0..height) |row| for (0..width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            const original = reference.get(horizontal, vertical);
            const inside = horizontal >= bounds.left and horizontal < bounds.right and vertical >= bounds.top and vertical < bounds.bottom;
            const expected = if (!inside) original else if (case.brush.erase) blk: {
                var erased = original;
                erased.alpha = scale(erased.alpha, 255 - @as(u32, scale(case.brush.opacity, case.brush.color.alpha)));
                if (erased.alpha == 0) break :blk Color.transparent;
                break :blk erased;
            } else blend.composite(original, case.brush.color, .normal, case.brush.opacity);
            if (case.replaces and inside) try std.testing.expectEqual(case.brush.color, expected);
            try std.testing.expectEqual(expected, surface.get(horizontal, vertical));
        };
    }
}

test "tile-row shape writing matches the per-pixel reference model" {
    const width = 71;
    const height = 45;
    const cases = [_]struct { bounds: Rect, kind: Shape, filled: bool, brush: Brush }{
        .{ .bounds = .{ .left = 3, .top = 2, .right = 64, .bottom = 39 }, .kind = .rectangle, .filled = true, .brush = .{ .color = Color.rgba(20, 200, 90, 255), .diameter = 4 } },
        .{ .bounds = .{ .left = -5, .top = 9, .right = 40, .bottom = 52 }, .kind = .ellipse, .filled = true, .brush = .{ .color = Color.rgba(240, 30, 10, 180), .diameter = 7, .opacity = 160 } },
        .{ .bounds = .{ .left = 2, .top = 3, .right = 68, .bottom = 42 }, .kind = .ellipse, .filled = true, .brush = .{ .color = Color.rgba(240, 30, 10, 255) } },
        .{ .bounds = .{ .left = 2, .top = 3, .right = 68, .bottom = 42 }, .kind = .ellipse, .filled = false, .brush = .{ .color = Color.rgba(240, 30, 10, 255), .diameter = 4 } },
        .{ .bounds = .{ .left = 4, .top = 6, .right = 66, .bottom = 40 }, .kind = .rectangle, .filled = false, .brush = .{ .color = Color.rgba(40, 180, 220, 255), .diameter = 4 } },
        .{ .bounds = .{ .left = 10, .top = -3, .right = 69, .bottom = 30 }, .kind = .ellipse, .filled = false, .brush = .{ .color = Color.rgba(10, 20, 250, 255), .diameter = 3, .hardness = 0.8 } },
        .{ .bounds = .{ .left = 30, .top = 12, .right = 33, .bottom = 15 }, .kind = .rectangle, .filled = false, .brush = .{ .color = Color.rgba(255, 255, 255, 255), .diameter = 2, .erase = true } },
        .{ .bounds = .{ .left = -2, .top = 5, .right = 68, .bottom = 44 }, .kind = .rectangle, .filled = true, .brush = .{ .color = Color.rgba(200, 120, 40, 200), .diameter = 6, .opacity = 90, .erase = true } },
        .{ .bounds = .{ .left = 7, .top = 4, .right = 60, .bottom = 41 }, .kind = .rectangle, .filled = true, .brush = .{ .color = Color.rgba(30, 90, 210, 160), .diameter = 5, .opacity = 70 } },
    };
    for (cases) |case| {
        var surface = try Surface.init(std.testing.allocator, width, height);
        defer surface.deinit();
        for (0..height) |row| for (0..width) |column| try surface.set(@intCast(column), @intCast(row), Color.rgba(@truncate(column * 3), @truncate(row * 5), 77, @truncate((column * 7 + row * 11) % 256)));
        var reference = try surface.clone();
        defer reference.deinit();
        try shape(&surface, case.bounds, case.kind, case.filled, case.brush);

        // Independent model: same geometry, but every pixel resolved through
        // the per-pixel accessors and the documented coverage formula.
        const shape_width = @as(f64, @floatFromInt(@as(i64, case.bounds.right) - case.bounds.left));
        const shape_height = @as(f64, @floatFromInt(@as(i64, case.bounds.bottom) - case.bounds.top));
        const center_horizontal = @as(f64, @floatFromInt(case.bounds.left)) + shape_width / 2;
        const center_vertical = @as(f64, @floatFromInt(case.bounds.top)) + shape_height / 2;
        for (0..height) |row| for (0..width) |column| {
            const horizontal: f64 = @as(f64, @floatFromInt(column)) + 0.5;
            const vertical: f64 = @as(f64, @floatFromInt(row)) + 0.5;
            const distance = switch (case.kind) {
                .rectangle => @min(shape_width / 2 - @abs(horizontal - center_horizontal), shape_height / 2 - @abs(vertical - center_vertical)),
                .ellipse => (1 - @sqrt(std.math.pow(f64, (horizontal - center_horizontal) / (shape_width / 2), 2) + std.math.pow(f64, (vertical - center_vertical) / (shape_height / 2), 2))) * @min(shape_width, shape_height) / 2,
            };
            const inside_box = column >= case.bounds.left and column < case.bounds.right and row >= case.bounds.top and row < case.bounds.bottom;
            var coverage = if (inside_box) std.math.clamp(distance + 0.5, 0, 1) else 0;
            if (!case.filled) coverage *= std.math.clamp(case.brush.diameter + 0.5 - distance, 0, 1);
            const covered: u8 = @intFromFloat(@round(coverage * 255));
            if (covered == 0) continue;
            const mask = if (case.brush.mask) |selection_mask| selection_mask.coverage(@intCast(column), @intCast(row)) else 255;
            const opacity = @import("color.zig").scale(@import("color.zig").scale(covered, case.brush.opacity), mask);
            const original = reference.get(@intCast(column), @intCast(row));
            const expected = if (case.brush.erase) blk: {
                var result = original;
                result.alpha = @import("color.zig").scale(result.alpha, 255 - @as(u32, @import("color.zig").scale(opacity, case.brush.color.alpha)));
                if (result.alpha == 0) break :blk Color.transparent;
                break :blk result;
            } else blend.composite(original, case.brush.color, .normal, opacity);
            try reference.set(@intCast(column), @intCast(row), expected);
        };
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(reference.get(@intCast(column), @intCast(row)), surface.get(@intCast(column), @intCast(row)));
        };
        try std.testing.expectEqual(reference.allocatedTiles(), surface.allocatedTiles());
    }
}

test "gradient kinds follow Paint.NET geometry and honour a soft selection mask" {
    var surface = try Surface.init(std.testing.allocator, 17, 17);
    defer surface.deinit();
    const start: Point = .{ .horizontal = 8.5, .vertical = 8.5 };
    const end: Point = .{ .horizontal = 16.5, .vertical = 8.5 };
    try gradientMaskedKind(&surface, start, end, .white, .black, null, null, .radial);
    try std.testing.expect(surface.get(8, 8).red > surface.get(12, 8).red);
    try std.testing.expect(surface.get(12, 8).red > surface.get(16, 8).red);
    try std.testing.expectEqual(0, surface.get(16, 8).red);
    try std.testing.expectEqual(255, surface.get(16, 8).alpha);

    try surface.fill(.transparent);
    try gradientMaskedKind(&surface, start, end, .white, .black, null, null, .reflected);
    try std.testing.expect(surface.get(8, 8).red >= surface.get(4, 8).red);
    try std.testing.expectEqual(surface.get(4, 8).red, surface.get(12, 8).red);

    try surface.fill(.transparent);
    try gradientMaskedKind(&surface, start, end, .white, .black, null, null, .conic);
    try std.testing.expect(!surface.get(16, 8).eql(.transparent));

    var selection = try @import("selection.zig").Selection.init(std.testing.allocator, 17, 17);
    defer selection.deinit();
    try selection.mask.set(2, 2, .{ .alpha = 128 });
    try surface.fill(.transparent);
    try gradientMaskedKind(&surface, .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 16, .vertical = 0 }, .white, .white, null, &selection, .linear);
    try std.testing.expectEqual(128, surface.get(2, 2).alpha);
    try std.testing.expectEqual(0, surface.get(3, 2).alpha);
    try std.testing.expectError(error.InvalidGradient, gradientMaskedKind(&surface, start, start, .white, .black, null, null, .radial));
}

test "diamond follows the drag axis and spiral directions are mirror images" {
    var surface = try Surface.init(std.testing.allocator, 17, 17);
    defer surface.deinit();
    const start: Point = .{ .horizontal = 8.5, .vertical = 8.5 };
    const end: Point = .{ .horizontal = 16.5, .vertical = 8.5 };
    try gradientMaskedKind(&surface, start, end, .black, .white, null, null, .diamond);
    try std.testing.expectEqual(128, surface.get(10, 10).red);
    try std.testing.expectEqual(surface.get(12, 8).red, surface.get(6, 6).red);
    try gradientMaskedKind(&surface, start, end, .black, .white, null, null, .spiral_cw);
    try std.testing.expectEqual(64, surface.get(8, 12).red);
    try std.testing.expectEqual(191, surface.get(8, 4).red);
    try gradientMaskedKind(&surface, start, end, .black, .white, null, null, .spiral_ccw);
    try std.testing.expectEqual(191, surface.get(8, 12).red);
    try std.testing.expectEqual(64, surface.get(8, 4).red);
}

test "gradient repetition handles negative positions and exact endpoints" {
    var surface = try Surface.init(std.testing.allocator, 13, 1);
    defer surface.deinit();
    const start: Point = .{ .horizontal = 4.5, .vertical = 0.5 };
    const end: Point = .{ .horizontal = 8.5, .vertical = 0.5 };
    const stops = [_]GradientStop{ .{ .position = 0, .color = .black }, .{ .position = 1, .color = .white } };
    try gradientWithOptions(&surface, start, end, &stops, null, null, .{ .repeat = .wrap });
    try std.testing.expectEqual(191, surface.get(3, 0).red);
    try std.testing.expectEqual(0, surface.get(8, 0).red);
    try std.testing.expectEqual(64, surface.get(9, 0).red);
    try gradientWithOptions(&surface, start, end, &stops, null, null, .{ .repeat = .mirror });
    try std.testing.expectEqual(64, surface.get(3, 0).red);
    try std.testing.expectEqual(255, surface.get(8, 0).red);
    try std.testing.expectEqual(191, surface.get(9, 0).red);
    try std.testing.expectEqual(0, surface.get(12, 0).red);
}

test "gradient colour stops interpolate and ordered dithering changes quantization" {
    var smooth = try Surface.init(std.testing.allocator, 16, 1);
    defer smooth.deinit();
    var dithered = try Surface.init(std.testing.allocator, 16, 1);
    defer dithered.deinit();
    const stops = [_]GradientStop{
        .{ .position = 0, .color = Color.rgba(0, 0, 0, 255) },
        .{ .position = 0.5, .color = Color.rgba(255, 0, 0, 255) },
        .{ .position = 1, .color = Color.rgba(255, 255, 255, 255) },
    };
    const start: Point = .{ .horizontal = 0, .vertical = 0.5 };
    const end: Point = .{ .horizontal = 16, .vertical = 0.5 };
    try gradientMaskedStops(&smooth, start, end, &stops, null, null, .linear, false);
    try gradientMaskedStops(&dithered, start, end, &stops, null, null, .linear, true);
    try std.testing.expectEqual(255, smooth.get(8, 0).red);
    try std.testing.expect(smooth.get(8, 0).green < smooth.get(15, 0).green);
    var differs = false;
    for (0..16) |column| if (!smooth.get(@intCast(column), 0).eql(dithered.get(@intCast(column), 0))) {
        differs = true;
        break;
    };
    try std.testing.expect(differs);
    try std.testing.expectError(error.InvalidGradientStops, gradientMaskedStops(&smooth, start, end, stops[0..1], null, null, .linear, false));
}

test "batched gradient writes match the per-pixel reference across tiles and options" {
    const Selection = @import("selection.zig").Selection;
    const width = 71;
    const height = 39;
    const cases = [_]GradientOptions{
        .{},
        .{ .kind = .radial },
        .{ .kind = .reflected, .repeat = .mirror },
        .{ .kind = .conic, .repeat = .wrap },
        .{ .kind = .diamond, .dither = true },
        .{ .kind = .spiral_cw, .repeat = .mirror, .dither = true },
        .{ .kind = .spiral_ccw, .repeat = .wrap },
        .{ .kind = .linear, .transparency = true, .reverse = true },
    };
    const stops = [_]GradientStop{
        .{ .position = 0, .color = Color.rgba(240, 24, 60, 220) },
        .{ .position = 0.37, .color = Color.rgba(20, 200, 90, 96) },
        .{ .position = 1, .color = Color.rgba(30, 60, 245, 255) },
    };
    const start: Point = .{ .horizontal = 17.5, .vertical = 13.5 };
    const end: Point = .{ .horizontal = 49.5, .vertical = 24.5 };
    var mask = try Selection.init(std.testing.allocator, width, height);
    defer mask.deinit();
    for (0..height) |row| for (0..width) |column| {
        const alpha: u8 = if ((column * 7 + row * 3) % 11 == 0) 0 else if ((column + row * 2) % 5 == 0) 112 else 255;
        if (alpha != 0) try mask.mask.set(@intCast(column), @intCast(row), .{ .alpha = alpha });
    };

    for (cases) |options| {
        var actual = try Surface.init(std.testing.allocator, width, height);
        defer actual.deinit();
        for (0..height) |row| for (0..width) |column| try actual.set(@intCast(column), @intCast(row), Color.rgba(@truncate(column * 3), @truncate(row * 5), 77, @truncate(90 + (column * 11 + row * 7) % 166)));
        var expected = try actual.clone();
        defer expected.deinit();

        try gradientWithOptions(&actual, start, end, &stops, .{ .left = 4, .top = 3, .right = 67, .bottom = 36 }, &mask, options);

        const delta_horizontal = end.horizontal - start.horizontal;
        const delta_vertical = end.vertical - start.vertical;
        const length_squared = delta_horizontal * delta_horizontal + delta_vertical * delta_vertical;
        const length = @sqrt(length_squared);
        const angle = std.math.atan2(delta_vertical, delta_horizontal);
        for (0..height) |row| for (0..width) |column| {
            const horizontal = @as(f64, @floatFromInt(column)) + 0.5 - start.horizontal;
            const vertical = @as(f64, @floatFromInt(row)) + 0.5 - start.vertical;
            const projected = (horizontal * delta_horizontal + vertical * delta_vertical) / length_squared;
            const position = switch (options.kind) {
                .linear => projected,
                .reflected => @abs(projected),
                .diamond => @abs(projected) + @abs(vertical * delta_horizontal - horizontal * delta_vertical) / length_squared,
                .radial => @sqrt(horizontal * horizontal + vertical * vertical) / length,
                .conic, .spiral_cw, .spiral_ccw => angular: {
                    if (horizontal == 0 and vertical == 0) break :angular @as(f64, 0);
                    const turn = (std.math.atan2(vertical, horizontal) - angle) / (2 * std.math.pi);
                    const radius = @sqrt(horizontal * horizontal + vertical * vertical) / length;
                    const phase = switch (options.kind) {
                        .spiral_cw => radius - turn,
                        .spiral_ccw => radius + turn,
                        else => turn,
                    };
                    break :angular @mod(phase, 1) * (if (options.repeat == .mirror) @as(f64, 2) else 1);
                },
            };
            const fraction = switch (options.repeat) {
                .none => std.math.clamp(position, 0, 1),
                .wrap => @mod(position, 1),
                .mirror => 1 - @abs(@mod(position, 2) - 1),
            };
            var stop_index: usize = 1;
            while (stop_index + 1 < stops.len and fraction > stops[stop_index].position) : (stop_index += 1) {}
            const left = stops[stop_index - 1];
            const right = stops[stop_index];
            const local_fraction = std.math.clamp((fraction - left.position) / (right.position - left.position), 0, 1);
            const alpha = (1 - local_fraction) * @as(f64, @floatFromInt(left.color.alpha)) + local_fraction * @as(f64, @floatFromInt(right.color.alpha));
            const horizontal_pixel: i32 = @intCast(column);
            const vertical_pixel: i32 = @intCast(row);
            const original = expected.get(horizontal_pixel, vertical_pixel);
            const coverage = mask.coverage(horizontal_pixel, vertical_pixel);
            if (options.transparency) {
                const start_alpha = @as(f64, @floatFromInt(stops[0].color.alpha));
                const end_alpha = @as(f64, @floatFromInt(stops[stops.len - 1].color.alpha));
                const start_fade = if (options.reverse) 255 - start_alpha else start_alpha;
                const end_fade = if (options.reverse) end_alpha else 255 - end_alpha;
                const fade = (1 - fraction) * start_fade + fraction * end_fade;
                const selected: u8 = if ((Rect{ .left = 4, .top = 3, .right = 67, .bottom = 36 }).contains(horizontal_pixel, vertical_pixel)) 255 else 0;
                const weight = @as(f64, @floatFromInt(scale(coverage, selected))) / 255;
                const result_alpha: u8 = @intFromFloat(@round(@as(f64, @floatFromInt(original.alpha)) * (1 - weight + weight * fade / 255)));
                try expected.set(horizontal_pixel, vertical_pixel, .{ .red = original.red, .green = original.green, .blue = original.blue, .alpha = result_alpha });
            } else {
                if (!(Rect{ .left = 4, .top = 3, .right = 67, .bottom = 36 }).contains(horizontal_pixel, vertical_pixel)) continue;
                var value: Color = .{ .alpha = @intFromFloat(@round(alpha)) };
                if (alpha > 0) inline for (.{ "red", "green", "blue" }) |field| {
                    const channel = ((1 - local_fraction) * @as(f64, @floatFromInt(@as(u32, @field(left.color, field)) * left.color.alpha)) + local_fraction * @as(f64, @floatFromInt(@as(u32, @field(right.color, field)) * right.color.alpha))) / alpha;
                    @field(value, field) = @intFromFloat(@round(channel + if (options.dither) bayerOffset(column, row) else 0));
                };
                try expected.set(horizontal_pixel, vertical_pixel, brushResult(original, .{ .color = value }, coverage));
            }
        };

        for (0..height) |row| for (0..width) |column| {
            try std.testing.expect(expected.get(@intCast(column), @intCast(row)).eql(actual.get(@intCast(column), @intCast(row))));
        };
        try std.testing.expectEqual(expected.allocatedTiles(), actual.allocatedTiles());
    }
}

test "transparency gradient fades alpha and keeps color" {
    var surface = try Surface.init(std.testing.allocator, 16, 2);
    defer surface.deinit();
    for (0..16) |column| try surface.set(@intCast(column), 0, Color.rgba(120, 60, 30, 255));
    const stops = [_]GradientStop{ .{ .position = 0, .color = Color.rgba(255, 0, 0, 255) }, .{ .position = 1, .color = Color.rgba(255, 0, 0, 255) } };
    try gradientWithOptions(&surface, .{ .horizontal = 0, .vertical = 0.5 }, .{ .horizontal = 16, .vertical = 0.5 }, &stops, null, null, .{ .transparency = true });
    try std.testing.expectEqual(@as(u8, 120), surface.get(0, 0).red);
    try std.testing.expect(surface.get(0, 0).alpha >= 240);
    try std.testing.expect(surface.get(15, 0).alpha <= 16);
    const middle = surface.get(8, 0);
    try std.testing.expectEqual(120, middle.red);
    try std.testing.expect(middle.alpha < 255 and middle.alpha > 0);
    for (0..16) |column| try surface.set(@intCast(column), 0, Color.rgba(120, 60, 30, 255));
    try gradientWithOptions(&surface, .{ .horizontal = 0, .vertical = 0.5 }, .{ .horizontal = 16, .vertical = 0.5 }, &stops, null, null, .{ .transparency = true, .reverse = true });
    try std.testing.expect(surface.get(0, 0).alpha <= 16);
    try std.testing.expect(surface.get(15, 0).alpha >= 239);
    const partial = [_]GradientStop{ .{ .position = 0, .color = Color.rgba(255, 0, 0, 255) }, .{ .position = 1, .color = Color.rgba(255, 0, 0, 191) } };
    for (0..16) |column| try surface.set(@intCast(column), 1, Color.rgba(10, 20, 30, 200));
    try gradientWithOptions(&surface, .{ .horizontal = 0, .vertical = 1.5 }, .{ .horizontal = 16, .vertical = 1.5 }, &partial, null, null, .{ .transparency = true });
    try std.testing.expect(surface.get(0, 1).alpha >= 190);
    try std.testing.expect(surface.get(15, 1).alpha <= 55);
    try std.testing.expectEqual(@as(u8, 10), surface.get(0, 1).red);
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
test "automatic lighting matches the directional relief kernel across tiles and a soft selection" {
    const Selection = @import("selection.zig").Selection;
    var source = try Surface.init(std.testing.allocator, 39, 14);
    defer source.deinit();
    var selection = try Selection.init(std.testing.allocator, source.width, source.height);
    defer selection.deinit();
    for (0..source.height) |row| for (0..source.width) |column| {
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        const color = Color.rgba(@intCast(column * 6), 60, 127, if (column < row or column == 32) 0 else if (row < 5) 150 else 255);
        try source.set(horizontal, vertical, color);
        if (row != 7) try selection.mask.set(horizontal, vertical, .{ .alpha = if (column < 16) 128 else 255 });
    };
    var result = try source.clone();
    defer result.deinit();
    try std.testing.expectError(error.InvalidStrength, autoLight(&result, null, std.math.nan(f64)));
    try std.testing.expect(!try autoLight(&result, null, 0));
    try std.testing.expect(try autoLight(&result, &selection, lighting_strength));
    for (0..source.height) |row| for (0..source.width) |column| {
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        var slope: i64 = 0;
        for (0..5) |offset_y| for (0..5) |offset_x| {
            const delta_x = @as(i32, @intCast(offset_x)) - 2;
            const delta_y = @as(i32, @intCast(offset_y)) - 2;
            slope += (delta_x + delta_y) * relief(source.get(horizontal + delta_x, vertical + delta_y));
        };
        const tone: Tone = .{
            .mode = if (slope > 0) .dodge else .burn,
            .strength = lighting_strength * @as(f64, @floatFromInt(@abs(slope))) / (20 * 2040 * 255),
        };
        const original = source.get(horizontal, vertical);
        const actual = result.get(horizontal, vertical);
        try std.testing.expectEqual(tone.adjust(original, selection.coverage(horizontal, vertical)), actual);
        try std.testing.expectEqual(original.alpha, actual.alpha);
    };
    try std.testing.expect(result.get(10, 0).green > source.get(10, 0).green);
    try std.testing.expect(result.get(38, 13).green < source.get(38, 13).green);
    try std.testing.expect(result.get(25, 8).red > source.get(25, 8).red);
}

test "live tone uses peak coverage once and preserves alpha and hidden RGB" {
    var base = try Surface.init(std.testing.allocator, 8, 5);
    defer base.deinit();
    try base.set(2, 2, Color.rgba(0, 0, 0, 128));
    try base.set(3, 2, Color.rgba(8, 9, 10, 0));
    try base.set(4, 2, .white);
    for ([_]DodgeBurn{ .dodge, .burn }) |mode| {
        var target = try base.clone();
        defer target.deinit();
        var coverage = try StrokeCoverage.init(base);
        defer coverage.deinit(std.testing.allocator);
        const brush: Brush = .{ .tone = .{ .mode = mode }, .hardness = 0.15, .diameter = 8 };
        const point: Point = .{ .horizontal = if (mode == .dodge) 2.5 else 4.5, .vertical = 2.5 };
        for (0..4) |_| _ = try coverage.append(&target, base, brush, &.{point});
        try std.testing.expectEqual(base.get(3, 2), target.get(3, 2));
        try std.testing.expectEqual(if (mode == .dodge) Color.rgba(100, 100, 100, 128) else base.get(2, 2), target.get(2, 2));
        try std.testing.expectEqual(if (mode == .burn) Color.rgba(155, 155, 155, 255) else base.get(4, 2), target.get(4, 2));
    }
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

test "dodge and burn respond to brush opacity and per-sample pressure" {
    var full = try Surface.init(std.testing.allocator, 5, 1);
    defer full.deinit();
    var low_pressure = try Surface.init(std.testing.allocator, 5, 1);
    defer low_pressure.deinit();
    var low_opacity = try Surface.init(std.testing.allocator, 5, 1);
    defer low_opacity.deinit();
    const base = Color.rgba(80, 120, 40, 255);
    try full.set(2, 0, base);
    try low_pressure.set(2, 0, base);
    try low_opacity.set(2, 0, base);
    const full_pressure = [_]Point{.{ .horizontal = 2.5, .vertical = 0.5, .pressure = 1 }};
    const quarter_pressure = [_]Point{.{ .horizontal = 2.5, .vertical = 0.5, .pressure = 0.25 }};
    try dodgeBurn(&full, &full_pressure, .dodge, .midtones, 1, .{ .diameter = 3, .hardness = 1 });
    try dodgeBurn(&low_pressure, &quarter_pressure, .dodge, .midtones, 1, .{ .diameter = 3, .hardness = 1 });
    try dodgeBurn(&low_opacity, &full_pressure, .dodge, .midtones, 1, .{ .diameter = 3, .hardness = 1, .opacity = 64 });
    try std.testing.expect(full.get(2, 0).red > low_pressure.get(2, 0).red);
    try std.testing.expect(full.get(2, 0).green > low_opacity.get(2, 0).green);
    try std.testing.expectEqual(base.alpha, low_pressure.get(2, 0).alpha);
    try std.testing.expectEqual(base.alpha, low_opacity.get(2, 0).alpha);
}

test "dodge preserves HSL hue and saturation across the lightness midpoint" {
    var surface = try Surface.init(std.testing.allocator, 3, 1);
    defer surface.deinit();
    const base = Color.rgba(80, 40, 20, 192);
    try surface.set(1, 0, base);
    const point = [_]Point{.{ .horizontal = 1.5, .vertical = 0.5 }};
    try dodgeBurn(&surface, &point, .dodge, .all, 0.5, .{ .diameter = 3, .hardness = 1 });
    const lightened = surface.get(1, 0);
    try std.testing.expect(lightened.eql(Color.rgba(214, 132, 91, 192)));
}

test "dodge tonal ranges follow HSL lightness, not luminance" {
    var shadows = try Surface.init(std.testing.allocator, 3, 1);
    defer shadows.deinit();
    var midtones = try Surface.init(std.testing.allocator, 3, 1);
    defer midtones.deinit();
    // Pure blue has low luminance but HSL lightness 0.5, so it belongs to midtones.
    try shadows.set(1, 0, Color.rgba(0, 0, 255, 255));
    try midtones.set(1, 0, Color.rgba(0, 0, 255, 255));
    const point = [_]Point{.{ .horizontal = 1.5, .vertical = 0.5 }};
    try dodgeBurn(&shadows, &point, .burn, .shadows, 1, .{ .diameter = 3, .hardness = 1 });
    try dodgeBurn(&midtones, &point, .burn, .midtones, 1, .{ .diameter = 3, .hardness = 1 });
    try std.testing.expect(midtones.get(1, 0).blue < shadows.get(1, 0).blue);
}

test "dodge can add highlights to saturated colors and black" {
    var surface = try Surface.init(std.testing.allocator, 5, 1);
    defer surface.deinit();
    try surface.set(0, 0, Color.rgba(255, 0, 0, 192));
    try surface.set(1, 0, Color.black);
    try surface.set(2, 0, Color.rgba(0, 0, 255, 128));
    try surface.set(3, 0, Color.white);
    const point = [_]Point{.{ .horizontal = 2.5, .vertical = 0.5 }};
    try dodgeBurn(&surface, &point, .dodge, .all, 0.25, .{ .diameter = 12 });
    try std.testing.expect(surface.get(0, 0).eql(Color.rgba(255, 64, 64, 192)));
    try std.testing.expect(surface.get(1, 0).eql(Color.rgba(64, 64, 64, 255)));
    try std.testing.expect(surface.get(2, 0).eql(Color.rgba(64, 64, 255, 128)));
    try std.testing.expect(surface.get(3, 0).eql(Color.white));
    try std.testing.expect(surface.get(4, 0).eql(Color.transparent));
    try dodgeBurn(&surface, &point, .burn, .all, 1, .{ .diameter = 12 });
    try std.testing.expect(surface.get(0, 0).eql(Color.rgba(0, 0, 0, 192)));
    try std.testing.expect(surface.get(3, 0).eql(Color.black));
}

test "tonal strokes respect feathered selections and do not stack within one gesture" {
    var surface = try Surface.init(std.testing.allocator, 3, 1);
    defer surface.deinit();
    var selection = try @import("selection.zig").Selection.init(std.testing.allocator, 3, 1);
    defer selection.deinit();
    try surface.fill(Color.rgba(80, 80, 80, 192));
    try selection.mask.set(0, 0, .white);
    try selection.mask.set(1, 0, .{ .alpha = 128 });
    const points = [_]Point{ .{ .horizontal = 0.5, .vertical = 0.5 }, .{ .horizontal = 2.5, .vertical = 0.5 }, .{ .horizontal = 0.5, .vertical = 0.5 } };
    const brush: Brush = .{ .diameter = 9, .mask = &selection };
    var single = try surface.clone();
    defer single.deinit();
    try dodgeBurn(&single, points[0..1], .dodge, .all, 0.5, brush);
    try dodgeBurn(&surface, &points, .dodge, .all, 0.5, brush);
    for (0..3) |column| try std.testing.expect(surface.get(@intCast(column), 0).eql(single.get(@intCast(column), 0)));
    try std.testing.expect(surface.get(0, 0).red > surface.get(1, 0).red);
    try std.testing.expect(surface.get(1, 0).red > surface.get(2, 0).red);
    try std.testing.expect(surface.get(2, 0).eql(Color.rgba(80, 80, 80, 192)));
    const first = surface.get(0, 0);
    try dodgeBurn(&surface, &points, .dodge, .all, 0, brush);
    try std.testing.expect(surface.get(0, 0).eql(first));
    try dodgeBurn(&surface, &points, .dodge, .all, 0.5, brush);
    try std.testing.expect(surface.get(0, 0).red > first.red);
}
