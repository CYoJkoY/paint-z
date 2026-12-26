const std = @import("std");
const Surface = @import("surface.zig").Surface;
const Document = @import("document.zig").Document;
const Color = @import("color.zig").Color;
const Rect = @import("tools.zig").Rect;
const Point = @import("tools.zig").Point;

pub const Filter = enum { nearest, bilinear, bicubic };
const Edge = enum { clamp, transparent };
pub const Affine = struct {
    horizontal: f64 = 0,
    vertical: f64 = 0,
    scale_x: f64 = 1,
    scale_y: f64 = 1,
    angle: f64 = 0,
    filter: Filter = .bilinear,

    fn validate(self: Affine) !void {
        inline for (.{ "horizontal", "vertical", "scale_x", "scale_y", "angle" }) |field| {
            if (!std.math.isFinite(@field(self, field))) return error.InvalidTransform;
        }
        if (@abs(self.horizontal) > 1000000 or @abs(self.vertical) > 1000000 or @abs(self.angle) > 360000 or
            @abs(self.scale_x) < 0.001 or @abs(self.scale_y) < 0.001 or @abs(self.scale_x) > 1000 or @abs(self.scale_y) > 1000) return error.InvalidTransform;
    }
};

pub const Perspective = struct {
    corners: [4]Point,
    filter: Filter = .bilinear,

    pub fn fromBounds(bounds: Rect) Perspective {
        return .{ .corners = .{
            .{ .horizontal = @floatFromInt(bounds.left), .vertical = @floatFromInt(bounds.top) },
            .{ .horizontal = @floatFromInt(bounds.right), .vertical = @floatFromInt(bounds.top) },
            .{ .horizontal = @floatFromInt(bounds.right), .vertical = @floatFromInt(bounds.bottom) },
            .{ .horizontal = @floatFromInt(bounds.left), .vertical = @floatFromInt(bounds.bottom) },
        } };
    }

    fn validate(corners: [4]Point) !void {
        for (corners) |point| {
            if (!std.math.isFinite(point.horizontal) or !std.math.isFinite(point.vertical) or
                @abs(point.horizontal) > 1000000 or @abs(point.vertical) > 1000000) return error.InvalidTransform;
        }
        var orientation: f64 = 0;
        for (0..4) |index| {
            const first = corners[index];
            const second = corners[(index + 1) % 4];
            const third = corners[(index + 2) % 4];
            const cross = (second.horizontal - first.horizontal) * (third.vertical - second.vertical) - (second.vertical - first.vertical) * (third.horizontal - second.horizontal);
            if (@abs(cross) < 0.000001 or (index > 0 and cross * orientation <= 0)) return error.InvalidTransform;
            orientation = cross;
        }
    }

    fn inverse(self: Perspective) !Mapping {
        try validate(self.corners);
        var equations: [8][9]f64 = undefined;
        const unit = [4][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
        for (self.corners, unit, 0..) |point, coordinate, index| {
            const horizontal = coordinate[0];
            const vertical = coordinate[1];
            equations[index * 2] = .{ horizontal, vertical, 1, 0, 0, 0, -point.horizontal * horizontal, -point.horizontal * vertical, point.horizontal };
            equations[index * 2 + 1] = .{ 0, 0, 0, horizontal, vertical, 1, -point.vertical * horizontal, -point.vertical * vertical, point.vertical };
        }
        for (0..8) |column| {
            var pivot = column;
            for (column + 1..8) |row| {
                if (@abs(equations[row][column]) > @abs(equations[pivot][column])) pivot = row;
            }
            if (@abs(equations[pivot][column]) < 0.000000000001) return error.InvalidTransform;
            std.mem.swap([9]f64, &equations[pivot], &equations[column]);
            const divisor = equations[column][column];
            for (column..9) |entry| equations[column][entry] /= divisor;
            for (0..8) |row| {
                if (row == column) continue;
                const factor = equations[row][column];
                for (column..9) |entry| equations[row][entry] -= factor * equations[column][entry];
            }
        }
        const forward: [9]f64 = .{ equations[0][8], equations[1][8], equations[2][8], equations[3][8], equations[4][8], equations[5][8], equations[6][8], equations[7][8], 1 };
        for (unit) |coordinate| {
            if (forward[6] * coordinate[0] + forward[7] * coordinate[1] + 1 <= 0.000000000001) return error.InvalidTransform;
        }
        return .{ .matrix = .{
            forward[4] - forward[5] * forward[7],              forward[2] * forward[7] - forward[1],              forward[1] * forward[5] - forward[2] * forward[4],
            forward[5] * forward[6] - forward[3],              forward[0] - forward[2] * forward[6],              forward[2] * forward[3] - forward[0] * forward[5],
            forward[3] * forward[7] - forward[4] * forward[6], forward[1] * forward[6] - forward[0] * forward[7], forward[0] * forward[4] - forward[1] * forward[3],
        } };
    }
};

pub const GridWarp = struct {
    /// Row-major control points of an (columns + 1) x (rows + 1) lattice.
    /// A 3x3 lattice is the classic nine-handle warp; larger lattices give a
    /// finer mesh with a continuous bilinear mapping across cell edges.
    points: []const Point,
    columns: usize,
    rows: usize,
    filter: Filter = .bilinear,
};

const Mapping = struct {
    matrix: [9]f64,

    fn at(self: Mapping, horizontal: f64, vertical: f64) ?Point {
        const matrix = self.matrix;
        const denominator = matrix[6] * horizontal + matrix[7] * vertical + matrix[8];
        if (@abs(denominator) < 0.000000000001) return null;
        const result: Point = .{
            .horizontal = (matrix[0] * horizontal + matrix[1] * vertical + matrix[2]) / denominator,
            .vertical = (matrix[3] * horizontal + matrix[4] * vertical + matrix[5]) / denominator,
        };
        if (!std.math.isFinite(result.horizontal) or !std.math.isFinite(result.vertical)) return null;
        return result;
    }
};

const GridCell = struct {
    top_left: Point,
    horizontal: f64,
    vertical: f64,
    down_horizontal: f64,
    down_vertical: f64,
    twist_horizontal: f64,
    twist_vertical: f64,
    minimum_horizontal: f64,
    minimum_vertical: f64,
    maximum_horizontal: f64,
    maximum_vertical: f64,

    fn init(top_left: Point, top_right: Point, bottom_right: Point, bottom_left: Point) GridCell {
        return .{
            .top_left = top_left,
            .horizontal = top_right.horizontal - top_left.horizontal,
            .vertical = top_right.vertical - top_left.vertical,
            .down_horizontal = bottom_left.horizontal - top_left.horizontal,
            .down_vertical = bottom_left.vertical - top_left.vertical,
            .twist_horizontal = top_left.horizontal - top_right.horizontal + bottom_right.horizontal - bottom_left.horizontal,
            .twist_vertical = top_left.vertical - top_right.vertical + bottom_right.vertical - bottom_left.vertical,
            .minimum_horizontal = @min(@min(top_left.horizontal, top_right.horizontal), @min(bottom_right.horizontal, bottom_left.horizontal)),
            .minimum_vertical = @min(@min(top_left.vertical, top_right.vertical), @min(bottom_right.vertical, bottom_left.vertical)),
            .maximum_horizontal = @max(@max(top_left.horizontal, top_right.horizontal), @max(bottom_right.horizontal, bottom_left.horizontal)),
            .maximum_vertical = @max(@max(top_left.vertical, top_right.vertical), @max(bottom_right.vertical, bottom_left.vertical)),
        };
    }

    fn contains(self: GridCell, target: Point) bool {
        return target.horizontal >= self.minimum_horizontal - 0.001 and target.horizontal <= self.maximum_horizontal + 0.001 and
            target.vertical >= self.minimum_vertical - 0.001 and target.vertical <= self.maximum_vertical + 0.001;
    }

    fn inverse(self: GridCell, target: Point) ?Point {
        const top_left = self.top_left;
        const horizontal = self.horizontal;
        const vertical = self.vertical;
        const down_horizontal = self.down_horizontal;
        const down_vertical = self.down_vertical;
        const twist_horizontal = self.twist_horizontal;
        const twist_vertical = self.twist_vertical;
        var u: f64 = 0.5;
        var v: f64 = 0.5;
        for (0..12) |_| {
            const mapped_horizontal = top_left.horizontal + horizontal * u + down_horizontal * v + twist_horizontal * u * v;
            const mapped_vertical = top_left.vertical + vertical * u + down_vertical * v + twist_vertical * u * v;
            const error_horizontal = mapped_horizontal - target.horizontal;
            const error_vertical = mapped_vertical - target.vertical;
            if (@max(@abs(error_horizontal), @abs(error_vertical)) < 0.000001) return .{ .horizontal = u, .vertical = v };
            const derivative_uu = horizontal + twist_horizontal * v;
            const derivative_uv = down_horizontal + twist_horizontal * u;
            const derivative_vu = vertical + twist_vertical * v;
            const derivative_vv = down_vertical + twist_vertical * u;
            const determinant = derivative_uu * derivative_vv - derivative_uv * derivative_vu;
            if (!std.math.isFinite(determinant) or @abs(determinant) < 0.000000000001) return null;
            const delta_u = (error_horizontal * derivative_vv - error_vertical * derivative_uv) / determinant;
            const delta_v = (derivative_uu * error_vertical - derivative_vu * error_horizontal) / determinant;
            u -= delta_u;
            v -= delta_v;
            if (!std.math.isFinite(u) or !std.math.isFinite(v) or @abs(u) > 4 or @abs(v) > 4) return null;
        }
        const mapped_horizontal = top_left.horizontal + horizontal * u + down_horizontal * v + twist_horizontal * u * v;
        const mapped_vertical = top_left.vertical + vertical * u + down_vertical * v + twist_vertical * u * v;
        if (@max(@abs(mapped_horizontal - target.horizontal), @abs(mapped_vertical - target.vertical)) > 0.0001) return null;
        return .{ .horizontal = u, .vertical = v };
    }
};

fn inverseBilinear(top_left: Point, top_right: Point, bottom_right: Point, bottom_left: Point, target: Point) ?Point {
    return GridCell.init(top_left, top_right, bottom_right, bottom_left).inverse(target);
}

pub const Operation = union(enum) {
    resize: struct { width: u32, height: u32, filter: Filter = .bilinear },
    crop: Rect,
    flip_horizontal,
    flip_vertical,
    rotate_clockwise,
};

pub const Handle = union(enum) {
    corner: struct { horizontal: f64, vertical: f64, anchor_horizontal: f64, anchor_vertical: f64 },
    edge: struct { side: enum { left, right, top, bottom }, position: f64 },
    rotation: @import("tools.zig").Point,
};

pub fn hitHandle(bounds: Rect, horizontal: f64, vertical: f64, reach: f64) ?Handle {
    if (reach <= 0 or !std.math.isFinite(horizontal) or !std.math.isFinite(vertical)) return null;
    const left: f64 = @floatFromInt(bounds.left);
    const top: f64 = @floatFromInt(bounds.top);
    const right: f64 = @floatFromInt(bounds.right);
    const bottom: f64 = @floatFromInt(bounds.bottom);
    const near = struct {
        fn at(value: f64, target: f64, reach_value: f64) bool {
            return @abs(value - target) <= reach_value;
        }
    }.at;
    const corners = [_][4]f64{ .{ left, top, right, bottom }, .{ right, top, left, bottom }, .{ left, bottom, right, top }, .{ right, bottom, left, top } };
    for (corners) |corner| {
        if (near(horizontal, corner[0], reach) and near(vertical, corner[1], reach)) return .{ .corner = .{ .horizontal = corner[0], .vertical = corner[1], .anchor_horizontal = corner[2], .anchor_vertical = corner[3] } };
    }
    const inside_horizontal = horizontal >= left - reach and horizontal <= right + reach;
    const inside_vertical = vertical >= top - reach and vertical <= bottom + reach;
    if (inside_horizontal and near(vertical, top, reach)) return .{ .edge = .{ .side = .top, .position = horizontal } };
    if (inside_horizontal and near(vertical, bottom, reach)) return .{ .edge = .{ .side = .bottom, .position = horizontal } };
    if (inside_vertical and near(horizontal, left, reach)) return .{ .edge = .{ .side = .left, .position = vertical } };
    if (inside_vertical and near(horizontal, right, reach)) return .{ .edge = .{ .side = .right, .position = vertical } };
    return null;
}

pub fn dragAffine(bounds: Rect, handle: Handle, horizontal: f64, vertical: f64) Affine {
    var result: Affine = .{};
    const width: f64 = @floatFromInt(@as(i64, bounds.right) - bounds.left);
    const height: f64 = @floatFromInt(@as(i64, bounds.bottom) - bounds.top);
    switch (handle) {
        .rotation => |start| {
            const center_x = @as(f64, @floatFromInt(bounds.left)) + width / 2;
            const center_y = @as(f64, @floatFromInt(bounds.top)) + height / 2;
            result.angle = (std.math.atan2(vertical - center_y, horizontal - center_x) - std.math.atan2(start.vertical - center_y, start.horizontal - center_x)) * 180 / std.math.pi;
        },
        .corner => |corner| {
            const span_x = corner.horizontal - corner.anchor_horizontal;
            const span_y = corner.vertical - corner.anchor_vertical;
            result.scale_x = std.math.clamp(if (@abs(span_x) < 0.001) 1 else (horizontal - corner.anchor_horizontal) / span_x, 0.01, 1000);
            result.scale_y = std.math.clamp(if (@abs(span_y) < 0.001) 1 else (vertical - corner.anchor_vertical) / span_y, 0.01, 1000);
            const center_horizontal = corner.anchor_horizontal + span_x / 2;
            const center_vertical = corner.anchor_vertical + span_y / 2;
            result.horizontal = (corner.anchor_horizontal - center_horizontal) * (1 - result.scale_x);
            result.vertical = (corner.anchor_vertical - center_vertical) * (1 - result.scale_y);
        },
        .edge => |edge| {
            switch (edge.side) {
                .left, .right => {
                    const anchor = if (edge.side == .left) @as(f64, @floatFromInt(bounds.right)) else @as(f64, @floatFromInt(bounds.left));
                    result.scale_x = std.math.clamp(if (width < 0.001) 1 else @abs(horizontal - anchor) / width, 0.01, 1000);
                    result.horizontal = (anchor - (anchor + if (edge.side == .left) -width / 2 else width / 2)) * (1 - result.scale_x);
                },
                .top, .bottom => {
                    const anchor = if (edge.side == .top) @as(f64, @floatFromInt(bounds.bottom)) else @as(f64, @floatFromInt(bounds.top));
                    result.scale_y = std.math.clamp(if (height < 0.001) 1 else @abs(vertical - anchor) / height, 0.01, 1000);
                    result.vertical = (anchor - (anchor + if (edge.side == .top) -height / 2 else height / 2)) * (1 - result.scale_y);
                },
            }
        },
    }
    return result;
}

fn cubic(distance: f64) f64 {
    const absolute = @abs(distance);
    if (absolute <= 1) return (1.5 * absolute - 2.5) * absolute * absolute + 1;
    if (absolute < 2) return ((-0.5 * absolute + 2.5) * absolute - 4) * absolute + 2;
    return 0;
}

fn read(source: Surface, horizontal: i32, vertical: i32, edge: Edge) Color {
    return source.get(if (edge == .clamp) std.math.clamp(horizontal, 0, @as(i32, @intCast(source.width)) - 1) else horizontal, if (edge == .clamp) std.math.clamp(vertical, 0, @as(i32, @intCast(source.height)) - 1) else vertical);
}

fn sample(source: Surface, horizontal: f64, vertical: f64, filter: Filter, edge: Edge) Color {
    if (edge == .transparent and (horizontal < -2 or vertical < -2 or horizontal > @as(f64, @floatFromInt(source.width)) + 1 or vertical > @as(f64, @floatFromInt(source.height)) + 1)) return .transparent;
    const mapped_horizontal = if (edge == .clamp) std.math.clamp(horizontal, 0, @as(f64, @floatFromInt(source.width - 1))) else horizontal;
    const mapped_vertical = if (edge == .clamp) std.math.clamp(vertical, 0, @as(f64, @floatFromInt(source.height - 1))) else vertical;
    if (filter == .nearest) return read(source, @intFromFloat(@floor(mapped_horizontal + 0.5)), @intFromFloat(@floor(mapped_vertical + 0.5)), edge);
    const column: i32 = @intFromFloat(@floor(mapped_horizontal));
    const row: i32 = @intFromFloat(@floor(mapped_vertical));
    const fraction_horizontal = mapped_horizontal - @floor(mapped_horizontal);
    const fraction_vertical = mapped_vertical - @floor(mapped_vertical);
    var alpha: f64 = 0;
    var channels: [3]f64 = @splat(0);
    const minimum: i32 = if (filter == .bicubic) -1 else 0;
    const maximum: i32 = if (filter == .bicubic) 2 else 1;
    var offset_y = minimum;
    while (offset_y <= maximum) : (offset_y += 1) {
        var offset_x = minimum;
        while (offset_x <= maximum) : (offset_x += 1) {
            const weight_x = if (filter == .bicubic) cubic(@as(f64, @floatFromInt(offset_x)) - fraction_horizontal) else if (offset_x == 0) 1 - fraction_horizontal else fraction_horizontal;
            const weight_y = if (filter == .bicubic) cubic(@as(f64, @floatFromInt(offset_y)) - fraction_vertical) else if (offset_y == 0) 1 - fraction_vertical else fraction_vertical;
            const value = read(source, column + offset_x, row + offset_y, edge);
            const weighted_alpha = @as(f64, @floatFromInt(value.alpha)) * weight_x * weight_y;
            alpha += weighted_alpha;
            inline for (.{ "red", "green", "blue" }, 0..) |field, index| channels[index] += @as(f64, @floatFromInt(@field(value, field))) * weighted_alpha;
        }
    }
    if (alpha < 0.5) return .transparent;
    var result: Color = .{ .alpha = @intFromFloat(@round(std.math.clamp(alpha, 0, 255))) };
    inline for (.{ "red", "green", "blue" }, 0..) |field, index| @field(result, field) = @intFromFloat(@round(std.math.clamp(channels[index] / alpha, 0, 255)));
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
                break :value sample(source, mapped_horizontal, mapped_vertical, resize.filter, .clamp);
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

pub fn thumbnail(source: Surface, maximum: u32) !Surface {
    if (maximum == 0) return error.InvalidTransform;
    const longest = @max(source.width, source.height);
    const width = @max(1, (@as(u64, source.width) * maximum + longest / 2) / longest);
    const height = @max(1, (@as(u64, source.height) * maximum + longest / 2) / longest);
    if (maximum < longest) {
        var result = try Surface.init(source.allocator, @intCast(width), @intCast(height));
        errdefer result.deinit();
        for (0..result.height) |row| for (0..result.width) |column| {
            const pixel = areaSample(source, column, row, result.width, result.height);
            if (pixel.alpha != 0) try result.set(@intCast(column), @intCast(row), pixel);
        };
        return result;
    }
    return surface(source, .{ .resize = .{ .width = @intCast(width), .height = @intCast(height) } });
}

fn areaSample(source: Surface, column: usize, row: usize, width: usize, height: usize) Color {
    const side = @import("surface.zig").tile_side;
    const left = column * source.width;
    const right = left + source.width;
    const top = row * source.height;
    const bottom = top + source.height;
    const first_x = left / width;
    const first_y = top / height;
    const end_x = (right - 1) / width + 1;
    const end_y = (bottom - 1) / height + 1;
    var red: u64 = 0;
    var green: u64 = 0;
    var blue: u64 = 0;
    var alpha: u64 = 0;
    for (first_y / side..(end_y - 1) / side + 1) |tile_y| {
        for (first_x / side..(end_x - 1) / side + 1) |tile_x| {
            const tile = tile_y * source.columns + tile_x;
            if (!source.hasAllocatedTile(tile)) continue;
            const start = @max(first_x, tile_x * side);
            const length = @min(end_x, (tile_x + 1) * side) - start;
            for (@max(first_y, tile_y * side)..@min(end_y, (tile_y + 1) * side)) |vertical| {
                const coverage_y = @min(bottom, (vertical + 1) * height) - @max(top, vertical * height);
                for (source.readRowSlice(tile, vertical % side, start % side, length), start..) |pixel, horizontal| {
                    if (pixel.alpha == 0) continue;
                    const coverage_x = @min(right, (horizontal + 1) * width) - @max(left, horizontal * width);
                    const weight = @as(u64, pixel.alpha) * coverage_x * coverage_y;
                    alpha += weight;
                    red += weight * pixel.red;
                    green += weight * pixel.green;
                    blue += weight * pixel.blue;
                }
            }
        }
    }
    if (alpha == 0) return .transparent;
    const area = source.width * source.height;
    return Color.rgba(@intCast((red + alpha / 2) / alpha), @intCast((green + alpha / 2) / alpha), @intCast((blue + alpha / 2) / alpha), @intCast((alpha + area / 2) / area));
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

pub fn selected(source: *Document, operation: Affine, selection_only: bool) !void {
    try operation.validate();
    if (selection_only and source.selection == null) return error.NoSelection;
    const bounds = if (source.selection) |selection| selection.bounds() orelse return error.EmptySelection else Rect{ .left = 0, .top = 0, .right = @intCast(source.width), .bottom = @intCast(source.height) };
    if (!selection_only) _ = try source.editablePixels();
    if (operation.horizontal == 0 and operation.vertical == 0 and operation.scale_x == 1 and operation.scale_y == 1 and @mod(operation.angle, 360) == 0) return;
    const width: f64 = @floatFromInt(bounds.right - bounds.left);
    const height: f64 = @floatFromInt(bounds.bottom - bounds.top);
    const center_x = @as(f64, @floatFromInt(bounds.left)) + width / 2 + operation.horizontal;
    const center_y = @as(f64, @floatFromInt(bounds.top)) + height / 2 + operation.vertical;
    const radians = @mod(operation.angle, 360) * std.math.pi / 180;
    const cosine = @cos(radians);
    const sine = @sin(radians);
    try selectedMapped(source, bounds, .{ .matrix = .{
        cosine / operation.scale_x / width, sine / operation.scale_x / width,    0.5 - (center_x * cosine + center_y * sine) / operation.scale_x / width,
        -sine / operation.scale_y / height, cosine / operation.scale_y / height, 0.5 + (center_x * sine - center_y * cosine) / operation.scale_y / height,
        0,                                  0,                                   1,
    } }, operation.filter, selection_only);
}

pub fn perspective(source: *Document, operation: Perspective, selection_only: bool) !void {
    const mapping = try operation.inverse();
    if (selection_only and source.selection == null) return error.NoSelection;
    const bounds = if (source.selection) |selection| selection.bounds() orelse return error.EmptySelection else Rect{ .left = 0, .top = 0, .right = @intCast(source.width), .bottom = @intCast(source.height) };
    if (!selection_only) _ = try source.editablePixels();
    try selectedMapped(source, bounds, mapping, operation.filter, selection_only);
}

pub fn gridWarp(source: *Document, operation: GridWarp) !void {
    if (operation.columns == 0 or operation.rows == 0 or operation.columns > 64 or operation.rows > 64) return error.InvalidTransform;
    const expected = (operation.columns + 1) * (operation.rows + 1);
    if (operation.points.len != expected) return error.InvalidTransform;
    for (operation.points) |point| {
        if (!std.math.isFinite(point.horizontal) or !std.math.isFinite(point.vertical) or
            @abs(point.horizontal) > 1000000 or @abs(point.vertical) > 1000000) return error.InvalidTransform;
    }
    const original_document = source.*;
    _ = try source.editablePixels();
    const stride = operation.columns + 1;
    for (0..operation.rows) |row| for (0..operation.columns) |column| {
        const top_left = operation.points[row * stride + column];
        const top_right = operation.points[row * stride + column + 1];
        const bottom_right = operation.points[(row + 1) * stride + column + 1];
        const bottom_left = operation.points[(row + 1) * stride + column];
        try Perspective.validate(.{ top_left, top_right, bottom_right, bottom_left });
    };
    const cells = try original_document.allocator.alloc(GridCell, operation.rows * operation.columns);
    defer original_document.allocator.free(cells);
    for (0..operation.rows) |row| for (0..operation.columns) |column| {
        cells[row * operation.columns + column] = GridCell.init(
            operation.points[row * stride + column],
            operation.points[row * stride + column + 1],
            operation.points[(row + 1) * stride + column + 1],
            operation.points[(row + 1) * stride + column],
        );
    };
    var working = try original_document.clone();
    errdefer working.deinit();
    const active = original_document.active;
    var warped = try Surface.init(original_document.allocator, original_document.layers.items[active].pixels.width, original_document.layers.items[active].pixels.height);
    defer warped.deinit();
    const offset = original_document.offset(active);
    for (0..warped.height) |row| for (0..warped.width) |column| {
        const target_x = @as(f64, @floatFromInt(column)) + @as(f64, @floatFromInt(offset.horizontal)) + 0.5;
        const target_y = @as(f64, @floatFromInt(row)) + @as(f64, @floatFromInt(offset.vertical)) + 0.5;
        const target: Point = .{ .horizontal = target_x, .vertical = target_y };
        var value = original_document.layers.items[active].pixels.get(@intCast(column), @intCast(row));
        var found = false;
        for (0..operation.rows) |grid_y| for (0..operation.columns) |grid_x| {
            const cell = cells[grid_y * operation.columns + grid_x];
            if (!cell.contains(target)) continue;
            const uv = cell.inverse(target) orelse continue;
            if (uv.horizontal < 0 or uv.horizontal > 1 or uv.vertical < 0 or uv.vertical > 1) continue;
            const source_x = (@as(f64, @floatFromInt(grid_x)) + uv.horizontal) * @as(f64, @floatFromInt(original_document.width)) / @as(f64, @floatFromInt(operation.columns)) - 0.5 - @as(f64, @floatFromInt(offset.horizontal));
            const source_y = (@as(f64, @floatFromInt(grid_y)) + uv.vertical) * @as(f64, @floatFromInt(original_document.height)) / @as(f64, @floatFromInt(operation.rows)) - 0.5 - @as(f64, @floatFromInt(offset.vertical));
            value = sample(original_document.layers.items[active].pixels, source_x, source_y, operation.filter, .transparent);
            found = true;
            break;
        };
        const global_x = @as(i32, @intCast(column)) + offset.horizontal;
        const global_y = @as(i32, @intCast(row)) + offset.vertical;
        if (original_document.selection) |selection| {
            const coverage = selection.coverage(global_x, global_y);
            if (coverage < 255) value = blendForSelection(original_document.layers.items[active].pixels.get(@intCast(column), @intCast(row)), value, coverage);
        }
        if (!found and original_document.selection != null and original_document.selection.?.coverage(global_x, global_y) < 255) value = original_document.layers.items[active].pixels.get(@intCast(column), @intCast(row));
        try warped.set(@intCast(column), @intCast(row), value);
    };
    working.layers.items[active].pixels.deinit();
    working.layers.items[active].pixels = try warped.clone();
    source.deinit();
    source.* = working;
}

fn blendForSelection(original: Color, transformed: Color, coverage: u8) Color {
    return @import("blend.zig").composite(original, transformed, .normal, coverage);
}

fn selectedMapped(source: *Document, bounds: Rect, mapping: Mapping, filter: Filter, selection_only: bool) !void {
    var working = try source.clone();
    errdefer working.deinit();
    const width: u32 = @intCast(bounds.right - bounds.left);
    const height: u32 = @intCast(bounds.bottom - bounds.top);
    var cutout = try Surface.init(source.allocator, width, height);
    defer cutout.deinit();
    var mask = try Surface.init(source.allocator, width, height);
    defer mask.deinit();
    const offset = source.offset(source.active);
    for (0..height) |row| for (0..width) |column| {
        const horizontal = bounds.left + @as(i32, @intCast(column));
        const vertical = bounds.top + @as(i32, @intCast(row));
        const coverage = if (source.selection) |selection| selection.coverage(horizontal, vertical) else 255;
        try mask.set(@intCast(column), @intCast(row), .{ .alpha = coverage });
        if (!selection_only) {
            const original = source.activePixels().get(horizontal - offset.horizontal, vertical - offset.vertical);
            var retained = original;
            retained.alpha = @import("color.zig").scale(original.alpha, 255 - @as(u32, coverage));
            try working.activePixels().set(horizontal - offset.horizontal, vertical - offset.vertical, if (retained.alpha == 0) .transparent else retained);
            var moved = original;
            moved.alpha = @import("color.zig").scale(original.alpha, coverage);
            try cutout.set(@intCast(column), @intCast(row), if (moved.alpha == 0) .transparent else moved);
        }
    };
    var next_selection = try @import("selection.zig").Selection.init(source.allocator, source.width, source.height);
    defer next_selection.deinit();
    for (0..source.height) |row| for (0..source.width) |column| {
        const coordinate = mapping.at(@as(f64, @floatFromInt(column)) + 0.5, @as(f64, @floatFromInt(row)) + 0.5) orelse continue;
        const mapped_x = coordinate.horizontal * @as(f64, @floatFromInt(width)) - 0.5;
        const mapped_y = coordinate.vertical * @as(f64, @floatFromInt(height)) - 0.5;
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        if (source.selection != null) try next_selection.mask.set(horizontal, vertical, .{ .alpha = sample(mask, mapped_x, mapped_y, filter, .transparent).alpha });
        if (!selection_only) {
            const value = sample(cutout, mapped_x, mapped_y, filter, .transparent);
            const local_x = horizontal - offset.horizontal;
            const local_y = vertical - offset.vertical;
            if (value.alpha != 0) try working.activePixels().set(local_x, local_y, @import("blend.zig").composite(working.activePixels().get(local_x, local_y), value, .normal, 255));
        }
    };
    if (source.selection != null) try working.setSelection(next_selection);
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

test "thumbnail fits inside its box while preserving aspect ratio" {
    var source = try Surface.init(std.testing.allocator, 64, 16);
    defer source.deinit();
    try source.set(0, 0, Color.rgba(10, 20, 30, 255));
    var wide = try thumbnail(source, 32);
    defer wide.deinit();
    try std.testing.expectEqual(@as(u32, 32), wide.width);
    try std.testing.expectEqual(@as(u32, 8), wide.height);
    try std.testing.expectEqual(@as(u8, 10), wide.get(0, 0).red);
    var tall = try thumbnail(source, 64);
    defer tall.deinit();
    try std.testing.expectEqual(@as(u32, 64), tall.width);
    try std.testing.expectEqual(@as(u32, 16), tall.height);
    var tiny = try Surface.init(std.testing.allocator, 3, 2);
    defer tiny.deinit();
    var enlarged = try thumbnail(tiny, 16);
    defer enlarged.deinit();
    try std.testing.expectEqual(@as(u32, 16), enlarged.width);
    try std.testing.expectEqual(@as(u32, 11), enlarged.height);
}

test "thumbnail integrates thin strokes across sparse tiles and ignores transparent RGB" {
    var source = try Surface.init(std.testing.allocator, 129, 1);
    defer source.deinit();
    try source.set(0, 0, Color.rgba(255, 0, 0, 255));
    try source.set(1, 0, Color.rgba(0, 255, 0, 0));
    try source.set(64, 0, Color.rgba(0, 0, 255, 128));
    var preview = try thumbnail(source, 2);
    defer preview.deinit();
    try std.testing.expectEqual(1, preview.height);
    try std.testing.expectEqual(Color.rgba(204, 0, 51, 5), preview.get(0, 0));
    try std.testing.expectEqual(Color.rgba(0, 0, 255, 1), preview.get(1, 0));
}

test "three by three grid warp keeps an undistorted image unchanged" {
    var canvas = try Document.init(std.testing.allocator, 4, 4);
    defer canvas.deinit();
    for (0..4) |row| for (0..4) |column| try canvas.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@intCast(column * 60), @intCast(row * 60), 0, 255));
    try gridWarp(&canvas, .{ .columns = 2, .rows = 2, .points = &.{
        .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 2, .vertical = 0 }, .{ .horizontal = 4, .vertical = 0 },
        .{ .horizontal = 0, .vertical = 2 }, .{ .horizontal = 2, .vertical = 2 }, .{ .horizontal = 4, .vertical = 2 },
        .{ .horizontal = 0, .vertical = 4 }, .{ .horizontal = 2, .vertical = 4 }, .{ .horizontal = 4, .vertical = 4 },
    }, .filter = .nearest });
    for (0..4) |row| for (0..4) |column| try std.testing.expect(canvas.activePixels().get(@intCast(column), @intCast(row)).eql(Color.rgba(@intCast(column * 60), @intCast(row * 60), 0, 255)));
}

test "three by three grid warp moves pixels when its center handle moves" {
    var canvas = try Document.init(std.testing.allocator, 8, 8);
    defer canvas.deinit();
    for (0..8) |row| for (0..8) |column| try canvas.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@intCast(column * 30), @intCast(row * 30), 0, 255));
    var before = try canvas.clone();
    defer before.deinit();
    var points = [9]Point{
        .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 4, .vertical = 0 }, .{ .horizontal = 8, .vertical = 0 },
        .{ .horizontal = 0, .vertical = 4 }, .{ .horizontal = 4, .vertical = 4 }, .{ .horizontal = 8, .vertical = 4 },
        .{ .horizontal = 0, .vertical = 8 }, .{ .horizontal = 4, .vertical = 8 }, .{ .horizontal = 8, .vertical = 8 },
    };
    points[4].horizontal = 5;
    try gridWarp(&canvas, .{ .columns = 2, .rows = 2, .points = &points, .filter = .nearest });
    var changed: usize = 0;
    for (0..8) |row| for (0..8) |column| {
        if (!canvas.activePixels().get(@intCast(column), @intCast(row)).eql(before.activePixels().get(@intCast(column), @intCast(row)))) changed += 1;
    };
    try std.testing.expect(changed > 0);
}

test "three by three grid warp preserves unselected pixels and handles layer offsets" {
    var canvas = try Document.init(std.testing.allocator, 8, 8);
    defer canvas.deinit();
    canvas.layers.items[0].offset_x = 2;
    canvas.layers.items[0].offset_y = 1;
    for (0..8) |row| for (0..8) |column| try canvas.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@intCast(column * 30), @intCast(row * 30), 0, 255));
    var before = try canvas.clone();
    defer before.deinit();
    var selection = try @import("selection.zig").Selection.init(std.testing.allocator, 8, 8);
    defer selection.deinit();
    try selection.rectangle(.{ .left = 3, .top = 2, .right = 7, .bottom = 6 }, false);
    try canvas.setSelection(selection);
    var points = [9]Point{
        .{ .horizontal = 2, .vertical = 1 }, .{ .horizontal = 6, .vertical = 1 }, .{ .horizontal = 10, .vertical = 1 },
        .{ .horizontal = 2, .vertical = 5 }, .{ .horizontal = 6, .vertical = 5 }, .{ .horizontal = 10, .vertical = 5 },
        .{ .horizontal = 2, .vertical = 9 }, .{ .horizontal = 6, .vertical = 9 }, .{ .horizontal = 10, .vertical = 9 },
    };
    points[4].horizontal = 7;
    try gridWarp(&canvas, .{ .columns = 2, .rows = 2, .points = &points, .filter = .nearest });
    var changed_inside: usize = 0;
    for (0..8) |row| for (0..8) |column| {
        const previous = before.activePixels().get(@intCast(column), @intCast(row));
        const current = canvas.activePixels().get(@intCast(column), @intCast(row));
        const global_x: i32 = @intCast(column + 2);
        const global_y: i32 = @intCast(row + 1);
        if (canvas.selection.?.coverage(global_x, global_y) == 0) {
            try std.testing.expect(current.eql(previous));
        } else if (!current.eql(previous)) {
            changed_inside += 1;
        }
    };
    try std.testing.expect(changed_inside > 0);
}

fn lattice(points: []Point, columns: usize, rows: usize, width: f64, height: f64) !void {
    if (points.len != (columns + 1) * (rows + 1)) return error.InvalidTransform;
    for (0..rows + 1) |row| for (0..columns + 1) |column| {
        points[row * (columns + 1) + column] = .{
            .horizontal = width * @as(f64, @floatFromInt(column)) / @as(f64, @floatFromInt(columns)),
            .vertical = height * @as(f64, @floatFromInt(row)) / @as(f64, @floatFromInt(rows)),
        };
    };
}

test "a dense mesh warp is identity when untouched" {
    var canvas = try Document.init(std.testing.allocator, 12, 9);
    defer canvas.deinit();
    for (0..9) |row| for (0..12) |column| try canvas.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@intCast(column * 20), @intCast(row * 25), 7, 255));
    var before = try canvas.clone();
    defer before.deinit();
    var points: [20]Point = undefined;
    try lattice(&points, 4, 3, 12, 9);
    try gridWarp(&canvas, .{ .columns = 4, .rows = 3, .points = &points, .filter = .nearest });
    for (0..9) |row| for (0..12) |column| try std.testing.expect(canvas.activePixels().get(@intCast(column), @intCast(row)).eql(before.activePixels().get(@intCast(column), @intCast(row))));
}

test "grid warp validates cell geometry before allocating its cache" {
    var canvas = try Document.init(std.testing.allocator, 12, 12);
    defer canvas.deinit();
    var failing = std.testing.FailingAllocator.init(std.testing.allocator, .{ .fail_index = 0 });
    canvas.allocator = failing.allocator();
    defer canvas.allocator = std.testing.allocator;
    var points: [4]Point = undefined;
    try lattice(&points, 1, 1, 12, 12);
    points[3] = points[2];
    try std.testing.expectError(error.InvalidTransform, gridWarp(&canvas, .{ .columns = 1, .rows = 1, .points = &points }));
    try lattice(&points, 1, 1, 12, 12);
    try std.testing.expectError(error.OutOfMemory, gridWarp(&canvas, .{ .columns = 1, .rows = 1, .points = &points }));
}

test "grid warp cell bounds preserve deformed mesh sampling" {
    var canvas = try Document.init(std.testing.allocator, 12, 12);
    defer canvas.deinit();
    for (0..12) |row| for (0..12) |column| try canvas.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@intCast(column * 17), @intCast(row * 19), @intCast((column + row) * 7), 255));
    var before = try canvas.clone();
    defer before.deinit();
    var points: [25]Point = undefined;
    try lattice(&points, 4, 4, 12, 12);
    points[2 * 5 + 2].horizontal = 7;
    points[2 * 5 + 2].vertical = 5;
    for ([_]Filter{ .nearest, .bilinear, .bicubic }) |filter| {
        var warped = try before.clone();
        defer warped.deinit();
        try gridWarp(&warped, .{ .columns = 4, .rows = 4, .points = &points, .filter = filter });
        for (0..12) |row| for (0..12) |column| {
            const target: Point = .{ .horizontal = @as(f64, @floatFromInt(column)) + 0.5, .vertical = @as(f64, @floatFromInt(row)) + 0.5 };
            var expected = before.activePixels().get(@intCast(column), @intCast(row));
            for (0..4) |grid_y| for (0..4) |grid_x| {
                const top_left = points[grid_y * 5 + grid_x];
                const top_right = points[grid_y * 5 + grid_x + 1];
                const bottom_right = points[(grid_y + 1) * 5 + grid_x + 1];
                const bottom_left = points[(grid_y + 1) * 5 + grid_x];
                const uv = inverseBilinear(top_left, top_right, bottom_right, bottom_left, target) orelse continue;
                if (uv.horizontal < 0 or uv.horizontal > 1 or uv.vertical < 0 or uv.vertical > 1) continue;
                const source_x = (@as(f64, @floatFromInt(grid_x)) + uv.horizontal) * 12 / 4 - 0.5;
                const source_y = (@as(f64, @floatFromInt(grid_y)) + uv.vertical) * 12 / 4 - 0.5;
                expected = sample(before.activePixels().*, source_x, source_y, filter, .transparent);
                break;
            };
            try std.testing.expect(warped.activePixels().get(@intCast(column), @intCast(row)).eql(expected));
        };
    }
}

test "a denser mesh confines an interior handle move to its own quad" {
    var coarse = try Document.init(std.testing.allocator, 16, 16);
    defer coarse.deinit();
    var dense = try Document.init(std.testing.allocator, 16, 16);
    defer dense.deinit();
    for (0..16) |row| for (0..16) |column| {
        const color = Color.rgba(@intCast(column * 16), @intCast(row * 16), 0, 255);
        try coarse.activePixels().set(@intCast(column), @intCast(row), color);
        try dense.activePixels().set(@intCast(column), @intCast(row), color);
    };
    var coarse_before = try coarse.clone();
    defer coarse_before.deinit();
    var dense_before = try dense.clone();
    defer dense_before.deinit();
    // Move the interior handle one pixel to the right in both meshes.
    var coarse_points: [9]Point = undefined;
    try lattice(&coarse_points, 2, 2, 16, 16);
    coarse_points[4].horizontal = 9;
    try gridWarp(&coarse, .{ .columns = 2, .rows = 2, .points = &coarse_points, .filter = .nearest });
    var dense_points: [81]Point = undefined;
    try lattice(&dense_points, 8, 8, 16, 16);
    dense_points[4 * 9 + 4].horizontal = 9;
    try gridWarp(&dense, .{ .columns = 8, .rows = 8, .points = &dense_points, .filter = .nearest });
    var coarse_changed: usize = 0;
    var dense_changed: usize = 0;
    var dense_far_changed: usize = 0;
    for (0..16) |row| for (0..16) |column| {
        const coarse_differs = !coarse.activePixels().get(@intCast(column), @intCast(row)).eql(coarse_before.activePixels().get(@intCast(column), @intCast(row)));
        if (coarse_differs) coarse_changed += 1;
        if (!dense.activePixels().get(@intCast(column), @intCast(row)).eql(dense_before.activePixels().get(@intCast(column), @intCast(row)))) {
            dense_changed += 1;
            if (column < 4 or column > 12 or row < 4 or row > 12) dense_far_changed += 1;
        }
    };
    try std.testing.expect(dense_changed > 0);
    try std.testing.expect(dense_changed < coarse_changed);
    try std.testing.expectEqual(0, dense_far_changed);
}

test "inverse bilinear round-trips twisted quads and rejects degenerate ones" {
    const top_left: Point = .{ .horizontal = 3, .vertical = 2 };
    const top_right: Point = .{ .horizontal = 14, .vertical = 1 };
    const bottom_right: Point = .{ .horizontal = 12, .vertical = 11 };
    const bottom_left: Point = .{ .horizontal = 1, .vertical = 12 };
    for (0..21) |index_u| for (0..21) |index_v| {
        const u = @as(f64, @floatFromInt(index_u)) / 20;
        const v = @as(f64, @floatFromInt(index_v)) / 20;
        const twist_horizontal = top_left.horizontal - top_right.horizontal + bottom_right.horizontal - bottom_left.horizontal;
        const twist_vertical = top_left.vertical - top_right.vertical + bottom_right.vertical - bottom_left.vertical;
        const target: Point = .{
            .horizontal = top_left.horizontal + (top_right.horizontal - top_left.horizontal) * u + (bottom_left.horizontal - top_left.horizontal) * v + twist_horizontal * u * v,
            .vertical = top_left.vertical + (top_right.vertical - top_left.vertical) * u + (bottom_left.vertical - top_left.vertical) * v + twist_vertical * u * v,
        };
        const inverse = inverseBilinear(top_left, top_right, bottom_right, bottom_left, target) orelse return error.TestUnexpectedResult;
        try std.testing.expect(@abs(inverse.horizontal - u) < 0.0001);
        try std.testing.expect(@abs(inverse.vertical - v) < 0.0001);
    };
    try std.testing.expect(inverseBilinear(.{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 1, .vertical = 1 }) == null);
}

test "a shared mesh edge maps identically from both adjacent cells" {
    var points: [9]Point = undefined;
    try lattice(&points, 2, 2, 10, 10);
    points[4].horizontal = 6;
    points[4].vertical = 6;
    for (0..11) |index| {
        const t = @as(f64, @floatFromInt(index)) / 10;
        const target: Point = .{ .horizontal = points[1].horizontal + (points[4].horizontal - points[1].horizontal) * t, .vertical = points[1].vertical + (points[4].vertical - points[1].vertical) * t };
        const left = inverseBilinear(points[1], points[2], points[5], points[4], target);
        const right = inverseBilinear(points[0], points[1], points[4], points[3], target);
        try std.testing.expect(left != null and right != null);
        try std.testing.expectApproxEqAbs(0, left.?.horizontal, 0.0001);
        try std.testing.expectApproxEqAbs(t, left.?.vertical, 0.0001);
        try std.testing.expectApproxEqAbs(1, right.?.horizontal, 0.0001);
        try std.testing.expectApproxEqAbs(t, right.?.vertical, 0.0001);
    }
}

test "bicubic stays in range and nearest preserves hard edges" {
    var source = try Surface.init(std.testing.allocator, 2, 2);
    defer source.deinit();
    try source.set(0, 0, Color.rgba(255, 0, 0, 255));
    var smooth = try surface(source, .{ .resize = .{ .width = 5, .height = 4, .filter = .bicubic } });
    defer smooth.deinit();
    for (0..smooth.height) |row| for (0..smooth.width) |column| {
        const value = smooth.get(@intCast(column), @intCast(row));
        try std.testing.expect(value.red <= 255 and value.alpha <= 255);
    };
    try std.testing.expect(smooth.get(0, 0).red > smooth.get(4, 3).red);
    var hard = try surface(source, .{ .resize = .{ .width = 5, .height = 4, .filter = .nearest } });
    defer hard.deinit();
    try std.testing.expect(hard.get(0, 0).eql(Color.rgba(255, 0, 0, 255)));
    try std.testing.expect(hard.get(4, 3).eql(.transparent));
}

test "selected affine moves, scales, rotates and keeps the mask aligned" {
    var canvas = try Document.init(std.testing.allocator, 16, 16);
    defer canvas.deinit();
    try canvas.activePixels().set(4, 4, .white);
    try canvas.activePixels().set(5, 4, .white);
    var selection = try @import("selection.zig").Selection.init(std.testing.allocator, 16, 16);
    defer selection.deinit();
    try selection.rectangle(.{ .left = 4, .top = 4, .right = 6, .bottom = 6 }, false);
    try canvas.setSelection(selection);
    try selected(&canvas, .{ .horizontal = 2, .vertical = 1 }, false);
    try std.testing.expectEqual(0, canvas.activePixels().get(4, 4).alpha);
    try std.testing.expectEqual(255, canvas.activePixels().get(6, 5).alpha);
    try std.testing.expectEqual(255, canvas.selection.?.coverage(6, 5));
    try selected(&canvas, .{ .scale_x = 2, .scale_y = 2, .filter = .nearest }, false);
    try std.testing.expectEqual(255, canvas.activePixels().get(6, 5).alpha);
    try selected(&canvas, .{ .angle = 90 }, true);
    try std.testing.expect(canvas.selection.?.bounds() != null);
    try std.testing.expectError(error.InvalidTransform, selected(&canvas, .{ .scale_x = 0 }, true));
}

test "affine rejects empty selections and leaves locked layers untouched" {
    var canvas = try Document.init(std.testing.allocator, 8, 8);
    defer canvas.deinit();
    try std.testing.expectError(error.NoSelection, selected(&canvas, .{ .horizontal = 1 }, true));
    canvas.layers.items[0].locked = true;
    try std.testing.expectError(error.LayerLocked, selected(&canvas, .{ .horizontal = 1 }, false));
    var selection = try @import("selection.zig").Selection.init(std.testing.allocator, 8, 8);
    defer selection.deinit();
    try canvas.setSelection(selection);
    try std.testing.expectError(error.EmptySelection, selected(&canvas, .{ .horizontal = 1 }, false));
}

test "corner edge and rotation grips share affine geometry" {
    const bounds: Rect = .{ .left = 2, .top = 2, .right = 6, .bottom = 6 };
    const corner = hitHandle(bounds, 6, 6, 0.5).?;
    const scaled = dragAffine(bounds, corner, 10, 10);
    try std.testing.expectEqual(2, scaled.scale_x);
    try std.testing.expectEqual(2, scaled.scale_y);
    try std.testing.expectEqual(2, scaled.horizontal);
    const edge = hitHandle(bounds, 4, 2, 0.5).?;
    const stretched = dragAffine(bounds, edge, 4, -2);
    try std.testing.expectEqual(1, stretched.scale_x);
    try std.testing.expectEqual(2, stretched.scale_y);
    const rotated = dragAffine(bounds, .{ .rotation = .{ .horizontal = 4, .vertical = 0 } }, 8, 4);
    try std.testing.expectApproxEqAbs(90, rotated.angle, 0.0001);
}

test "perspective maps a rectangle and rejects folded quads" {
    var canvas = try Document.init(std.testing.allocator, 8, 8);
    defer canvas.deinit();
    try canvas.activePixels().set(2, 2, .white);
    try perspective(&canvas, .{ .corners = .{
        .{ .horizontal = 1, .vertical = 0 }, .{ .horizontal = 9, .vertical = 0 },
        .{ .horizontal = 9, .vertical = 8 }, .{ .horizontal = 1, .vertical = 8 },
    }, .filter = .nearest }, false);
    try std.testing.expectEqual(@as(u8, 0), canvas.activePixels().get(2, 2).alpha);
    try std.testing.expectEqual(@as(u8, 255), canvas.activePixels().get(3, 2).alpha);
    try std.testing.expectError(error.InvalidTransform, perspective(&canvas, .{ .corners = .{
        .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 8, .vertical = 8 },
        .{ .horizontal = 8, .vertical = 0 }, .{ .horizontal = 0, .vertical = 8 },
    } }, false));
}

test "perspective can transform only a selected mask and validates selection" {
    var canvas = try Document.init(std.testing.allocator, 8, 8);
    defer canvas.deinit();
    var selection = try @import("selection.zig").Selection.init(std.testing.allocator, 8, 8);
    defer selection.deinit();
    try selection.rectangle(.{ .left = 2, .top = 2, .right = 6, .bottom = 6 }, false);
    try canvas.setSelection(selection);
    const corners = [4]Point{
        .{ .horizontal = 1, .vertical = 1 }, .{ .horizontal = 7, .vertical = 1 },
        .{ .horizontal = 7, .vertical = 7 }, .{ .horizontal = 1, .vertical = 7 },
    };
    try perspective(&canvas, .{ .corners = corners, .filter = .nearest }, true);
    try std.testing.expect(canvas.selection.?.bounds() != null);
    try std.testing.expectEqual(@as(u8, 0), canvas.activePixels().get(3, 3).alpha);
    try std.testing.expectError(error.NoSelection, blk: {
        canvas.clearSelection();
        break :blk perspective(&canvas, .{ .corners = corners }, true);
    });
}
