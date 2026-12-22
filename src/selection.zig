const std = @import("std");
const Surface = @import("surface.zig").Surface;
const Color = @import("color.zig").Color;
const tools = @import("tools.zig");
const tile_side = @import("surface.zig").tile_side;

pub const Combine = enum { replace, add, subtract, intersect, xor };
const max_quotient_table_area: usize = 1 << 12;

fn combineAlpha(mode: Combine, first: u8, second: u8) u8 {
    return switch (mode) {
        .replace => second,
        .add => @max(first, second),
        .subtract => @import("color.zig").scale(first, 255 - @as(u32, second)),
        .intersect => @min(first, second),
        .xor => @max(first, second) - @min(first, second),
    };
}

fn combineTile(destination: *Surface, source: Surface, index: usize, mode: Combine) !void {
    const columns = @min(tile_side, @as(usize, destination.width) - (index % destination.columns) * tile_side);
    const rows = @min(tile_side, @as(usize, destination.height) - (index / destination.columns) * tile_side);
    const first_tile = destination.tiles[index].?;
    const second_tile = source.tiles[index].?;
    for (0..rows) |row| {
        const start = row * tile_side;
        const first = first_tile.pixels[start..][0..columns];
        const second = second_tile.pixels[start..][0..columns];
        const output = try destination.rowSlice(index, row, 0, columns);
        for (output, first, second) |*pixel, left, right| {
            pixel.* = .{ .alpha = combineAlpha(mode, left.alpha, right.alpha) };
        }
    }
}

pub const Selection = struct {
    mask: Surface,

    const FillSpan = struct { row: usize, left: usize, right: usize };

    pub fn init(allocator: std.mem.Allocator, width: u32, height: u32) !Selection {
        return .{ .mask = try Surface.init(allocator, width, height) };
    }

    pub fn deinit(self: *Selection) void {
        self.mask.deinit();
    }

    pub fn clone(self: Selection) !Selection {
        return .{ .mask = try self.mask.clone() };
    }

    pub fn coverage(self: Selection, horizontal: i32, vertical: i32) u8 {
        return self.mask.get(horizontal, vertical).alpha;
    }

    pub fn inLayer(self: Selection, allocator: std.mem.Allocator, offset_x: i32, offset_y: i32) !Selection {
        var local = try Selection.init(allocator, self.mask.width, self.mask.height);
        errdefer local.deinit();
        for (0..self.mask.height) |row| for (0..self.mask.width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            const alpha = self.coverage(horizontal +| offset_x, vertical +| offset_y);
            if (alpha != 0) try local.mask.set(horizontal, vertical, .{ .alpha = alpha });
        };
        return local;
    }

    pub fn contains(self: Selection, horizontal: i32, vertical: i32) bool {
        return self.coverage(horizontal, vertical) != 0;
    }

    pub fn rectangle(self: *Selection, area: tools.Rect, ellipse: bool) !void {
        try tools.shape(&self.mask, area, if (ellipse) .ellipse else .rectangle, true, .{ .color = .white });
    }

    pub fn polygon(self: *Selection, points: []const tools.Point) !void {
        if (points.len < 3 or points.len > 100000) return error.InvalidPolygon;
        var top = points[0].vertical;
        var bottom = top;
        for (points) |point| {
            if (!std.math.isFinite(point.horizontal) or !std.math.isFinite(point.vertical) or @abs(point.horizontal) > 1000000 or @abs(point.vertical) > 1000000) return error.InvalidCoordinate;
            top = @min(top, point.vertical);
            bottom = @max(bottom, point.vertical);
        }
        const first_row = polygonPixelBoundary(top, self.mask.height);
        const end_row = polygonPixelBoundary(bottom, self.mask.height);
        if (first_row >= end_row) return;

        const crossings = try self.mask.allocator.alloc(f64, points.len);
        defer self.mask.allocator.free(crossings);
        for (first_row..end_row) |row| {
            const vertical = @as(f64, @floatFromInt(row)) + 0.5;
            var count: usize = 0;
            var previous = points[points.len - 1];
            for (points) |point| {
                if ((point.vertical > vertical) != (previous.vertical > vertical)) {
                    crossings[count] = (previous.horizontal - point.horizontal) * (vertical - point.vertical) / (previous.vertical - point.vertical) + point.horizontal;
                    count += 1;
                }
                previous = point;
            }
            std.mem.sortUnstable(f64, crossings[0..count], {}, std.sort.asc(f64));
            var index: usize = 0;
            while (index < count) : (index += 2) {
                var left = polygonPixelBoundary(crossings[index], self.mask.width);
                const right = polygonPixelBoundary(crossings[index + 1], self.mask.width);
                while (left < right) {
                    const tile_column = left / tile_side;
                    const local_column = left % tile_side;
                    const length = @min(right - left, tile_side - local_column);
                    const tile_index = row / tile_side * self.mask.columns + tile_column;
                    const destination = try self.mask.rowSlice(tile_index, row % tile_side, local_column, length);
                    @memset(destination, .white);
                    left += length;
                }
            }
        }
    }

    fn polygonPixelBoundary(coordinate: f64, limit: usize) usize {
        return @intFromFloat(std.math.clamp(@ceil(coordinate - 0.5), 0, @as(f64, @floatFromInt(limit))));
    }

    pub fn wand(self: *Selection, source: Surface, horizontal: i32, vertical: i32, tolerance: u8, contiguous: bool) !void {
        if (source.width != self.mask.width or source.height != self.mask.height) return error.DimensionMismatch;
        if (horizontal < 0 or vertical < 0 or horizontal >= source.width or vertical >= source.height) return error.InvalidCoordinate;
        const target = source.get(horizontal, vertical);
        if (tools.withinToleranceCorners(source, target, tolerance) and tools.withinTolerance(source, target, tolerance)) {
            try self.mask.fill(.white);
            return;
        }
        if (!contiguous) {
            for (0..source.height) |row| for (0..source.width) |column| {
                if (similar(source.get(@intCast(column), @intCast(row)), target, tolerance)) try self.mask.set(@intCast(column), @intCast(row), .white);
            };
            return;
        }
        const visited = try source.allocator.alloc(bool, @as(usize, source.width) * source.height);
        defer source.allocator.free(visited);
        @memset(visited, false);
        const height: usize = source.height;
        const visited_counts = try source.allocator.alloc(usize, height);
        defer source.allocator.free(visited_counts);
        @memset(visited_counts, 0);
        var spans: std.ArrayList(FillSpan) = .empty;
        defer spans.deinit(source.allocator);
        const first = findWandSpan(source, target, tolerance, visited, visited_counts, @intCast(vertical), @intCast(horizontal)).?;
        try spans.append(source.allocator, first);
        while (spans.pop()) |span| {
            try self.writeSpan(span);
            if (span.row > 0) try queueWandSpans(source, target, tolerance, visited, visited_counts, span.row - 1, span.left, span.right, &spans);
            if (span.row + 1 < height) try queueWandSpans(source, target, tolerance, visited, visited_counts, span.row + 1, span.left, span.right, &spans);
        }
    }

    fn findWandSpan(source: Surface, target: Color, tolerance: u8, visited: []bool, visited_counts: []usize, row: usize, column: usize) ?FillSpan {
        const width: usize = source.width;
        const index = row * width + column;
        if (visited[index]) return null;
        const initial_tile = (row / tile_side) * source.columns + column / tile_side;
        const initial_pixel = source.readRowSlice(initial_tile, row % tile_side, column % tile_side, 1)[0];
        if (!similar(initial_pixel, target, tolerance)) {
            visited[index] = true;
            visited_counts[row] += 1;
            return null;
        }
        var left = column;
        var right = column;
        left_scan: while (left > 0) {
            const tile_left = (left - 1) / tile_side * tile_side;
            const count = left - tile_left;
            const tile_index = (row / tile_side) * source.columns + tile_left / tile_side;
            const pixels = source.readRowSlice(tile_index, row % tile_side, left - count - tile_left, count);
            const scan_left = left;
            for (0..pixels.len) |offset| {
                const candidate = scan_left - offset - 1;
                const pixel = pixels[pixels.len - offset - 1];
                if (visited[row * width + candidate] or !similar(pixel, target, tolerance)) break :left_scan;
                left = candidate;
            }
        }
        right_scan: while (right + 1 < width) {
            const start = right + 1;
            const tile_end = @min(width, (start / tile_side + 1) * tile_side);
            const count = tile_end - start;
            const tile_index = (row / tile_side) * source.columns + start / tile_side;
            const pixels = source.readRowSlice(tile_index, row % tile_side, start % tile_side, count);
            for (pixels, 0..) |pixel, offset| {
                const candidate = start + offset;
                if (visited[row * width + candidate] or !similar(pixel, target, tolerance)) break :right_scan;
                right = candidate;
            }
        }
        @memset(visited[row * width + left ..][0 .. right - left + 1], true);
        visited_counts[row] += right - left + 1;
        return .{ .row = row, .left = left, .right = right };
    }

    fn queueWandSpans(source: Surface, target: Color, tolerance: u8, visited: []bool, visited_counts: []usize, row: usize, left: usize, right: usize, spans: *std.ArrayList(FillSpan)) !void {
        if (visited_counts[row] == source.width) return;
        var column = left;
        while (column <= right) {
            if (findWandSpan(source, target, tolerance, visited, visited_counts, row, column)) |span| {
                try spans.append(source.allocator, span);
                column = span.right + 1;
            } else column += 1;
        }
    }

    fn writeSpan(self: *Selection, span: FillSpan) !void {
        var column = span.left;
        while (column <= span.right) {
            const tile_column = column / tile_side;
            const end = @min(span.right + 1, (tile_column + 1) * tile_side);
            const pixels = try self.mask.writableTile((span.row / tile_side) * self.mask.columns + tile_column);
            const start = (span.row % tile_side) * tile_side + column % tile_side;
            @memset(pixels[start..][0 .. end - column], .white);
            column = end;
        }
    }

    pub fn invert(self: *Selection) !void {
        // A fully opaque selection inverts to "no selection", which is an
        // empty mask. Detecting that with reads alone avoids allocating and
        // writing every pixel of a full-canvas mask.
        if (self.mask.isUniform(.white)) {
            for (0..self.mask.tiles.len) |index| {
                const left = index % self.mask.columns * tile_side;
                const top = index / self.mask.columns * tile_side;
                const width = @min(tile_side, @as(usize, self.mask.width) - left);
                const height = @min(tile_side, @as(usize, self.mask.height) - top);
                if (width == tile_side and height == tile_side) {
                    self.mask.clearTile(index);
                    continue;
                }
                // Edge tiles keep their padding bytes, matching the general
                // path, so only the valid rows are cleared.
                const pixels = try self.mask.writableTile(index);
                for (0..height) |row| @memset(pixels[row * tile_side ..][0..width], .transparent);
            }
            return;
        }
        for (0..self.mask.tiles.len) |index| {
            const left = index % self.mask.columns * tile_side;
            const top = index / self.mask.columns * tile_side;
            const width = @min(tile_side, @as(usize, self.mask.width) - left);
            const height = @min(tile_side, @as(usize, self.mask.height) - top);
            const has_source = self.mask.tiles[index] != null;
            const pixels = try self.mask.writableTile(index);
            if (has_source) {
                for (0..height) |row| {
                    for (pixels[row * tile_side ..][0..width]) |*pixel| pixel.* = .{ .alpha = 255 - pixel.alpha };
                }
            } else if (width == tile_side and height == tile_side) {
                @memset(pixels, .{ .alpha = 255 });
            } else {
                for (0..height) |row| @memset(pixels[row * tile_side ..][0..width], .{ .alpha = 255 });
            }
        }
    }

    fn solidOpaqueRectangle(source: Surface) ?tools.Rect {
        var result: tools.Rect = .{ .left = @intCast(source.width), .top = @intCast(source.height), .right = 0, .bottom = 0 };
        var found = false;
        var opaque_pixels: usize = 0;
        for (source.tiles, 0..) |slot, index| {
            const tile = slot orelse continue;
            const tile_column = index % source.columns;
            const tile_row = index / source.columns;
            const left = tile_column * tile_side;
            const top = tile_row * tile_side;
            const tile_width = @min(tile_side, @as(usize, source.width) - left);
            const tile_height = @min(tile_side, @as(usize, source.height) - top);
            for (0..tile_height) |row| for (0..tile_width) |column| {
                const pixel = tile.pixels[row * tile_side + column];
                if (pixel.alpha == 0) continue;
                if (pixel.alpha != 255) return null;
                found = true;
                opaque_pixels += 1;
                result.left = @min(result.left, @as(i32, @intCast(left + column)));
                result.top = @min(result.top, @as(i32, @intCast(top + row)));
                result.right = @max(result.right, @as(i32, @intCast(left + column + 1)));
                result.bottom = @max(result.bottom, @as(i32, @intCast(top + row + 1)));
            };
        }
        if (!found) return null;
        const rectangle_width: usize = @intCast(result.right - result.left);
        const rectangle_height: usize = @intCast(result.bottom - result.top);
        if (opaque_pixels != rectangle_width * rectangle_height) return null;
        return result;
    }

    fn growSolidOpaqueRectangle(self: *Selection, area: tools.Rect, radius: usize) !void {
        self.mask.clearTiles();
        const width: usize = self.mask.width;
        const height: usize = self.mask.height;
        const limit_squared = radius * radius;
        for (0..height) |row| {
            const vertical = @as(i32, @intCast(row));
            const vertical_distance: usize = if (vertical < area.top)
                @intCast(area.top - vertical)
            else if (vertical >= area.bottom)
                @intCast(vertical - area.bottom + 1)
            else
                0;
            if (vertical_distance > radius) continue;
            const remaining = limit_squared - vertical_distance * vertical_distance;
            var horizontal_radius: usize = 0;
            while ((horizontal_radius + 1) * (horizontal_radius + 1) <= remaining) horizontal_radius += 1;
            const left = @max(0, area.left - @as(i32, @intCast(horizontal_radius)));
            const right = @min(@as(i32, @intCast(width)), area.right + @as(i32, @intCast(horizontal_radius)));
            const first_tile = @as(usize, @intCast(left)) / tile_side;
            const last_tile = (@as(usize, @intCast(right)) - 1) / tile_side;
            const local_row = row % tile_side;
            for (first_tile..last_tile + 1) |tile_column| {
                const tile_left = tile_column * tile_side;
                const segment_left = @max(@as(usize, @intCast(left)), tile_left);
                const segment_right = @min(@as(usize, @intCast(right)), tile_left + tile_side);
                const destination = try self.mask.rowSlice(row / tile_side * self.mask.columns + tile_column, local_row, segment_left - tile_left, segment_right - segment_left);
                @memset(destination, .{ .alpha = 255 });
            }
        }
    }

    pub fn grow(self: *Selection, radius: u8) !void {
        if (radius == 0) return;
        var source = try self.mask.clone();
        defer source.deinit();
        const allocator = self.mask.allocator;
        const width: usize = self.mask.width;
        const height: usize = self.mask.height;
        const limit: usize = radius;
        if (solidOpaqueRectangle(source)) |area| {
            try self.growSolidOpaqueRectangle(area, limit);
            return;
        }
        const source_row = try allocator.alloc(u8, width);
        defer allocator.free(source_row);
        const horizontal_max = try allocator.alloc(u8, width);
        defer allocator.free(horizontal_max);
        const output_row = try allocator.alloc(u8, width);
        defer allocator.free(output_row);
        const deque = try allocator.alloc(usize, width);
        defer allocator.free(deque);
        for (0..height) |row| {
            try alphaRow(source, row, output_row);
            var offset_vertical: i32 = -@as(i32, @intCast(limit));
            while (offset_vertical <= @as(i32, @intCast(limit))) : (offset_vertical += 1) {
                const source_row_index = @as(i32, @intCast(row)) + offset_vertical;
                if (source_row_index < 0 or source_row_index >= @as(i32, @intCast(height))) continue;
                const vertical_distance: usize = @intCast(@abs(offset_vertical));
                var horizontal_radius: usize = 0;
                const remaining = limit * limit - vertical_distance * vertical_distance;
                while ((horizontal_radius + 1) * (horizontal_radius + 1) <= remaining) horizontal_radius += 1;
                try alphaRow(source, @intCast(source_row_index), source_row);
                horizontalMax(source_row, horizontal_max, horizontal_radius, deque);
                for (output_row, horizontal_max) |*best, candidate| best.* = @max(best.*, candidate);
            }
            const tile_row = row / tile_side;
            const local_row = row % tile_side;
            for (0..self.mask.columns) |tile_column| {
                const left = tile_column * tile_side;
                const segment_width = @min(tile_side, width - left);
                const tile_index = tile_row * self.mask.columns + tile_column;
                const slice = output_row[left..][0..segment_width];
                var nonzero = false;
                for (slice) |alpha| if (alpha != 0) {
                    nonzero = true;
                    break;
                };
                if (!nonzero and !self.mask.hasAllocatedTile(tile_index)) continue;
                const destination = try self.mask.rowSlice(tile_index, local_row, 0, segment_width);
                for (destination, slice) |*pixel, alpha| pixel.* = .{ .alpha = alpha };
            }
        }
    }

    fn horizontalMax(source: []const u8, destination: []u8, radius: usize, deque: []usize) void {
        if (source.len == 0) return;
        var head: usize = 0;
        var tail: usize = 0;
        const first_right = @min(source.len - 1, radius);
        for (0..first_right + 1) |index| {
            while (tail > head and source[deque[tail - 1]] <= source[index]) tail -= 1;
            deque[tail] = index;
            tail += 1;
        }
        for (0..source.len) |column| {
            const left = if (column > radius) column - radius else 0;
            const right = @min(source.len - 1, column +| radius);
            if (column != 0) {
                const previous_right = @min(source.len - 1, (column - 1) +| radius);
                if (right > previous_right) {
                    while (tail > head and source[deque[tail - 1]] <= source[right]) tail -= 1;
                    deque[tail] = right;
                    tail += 1;
                }
            }
            while (head < tail and deque[head] < left) head += 1;
            destination[column] = source[deque[head]];
        }
    }

    pub fn feather(self: *Selection, radius: u8) !void {
        if (radius == 0) return;
        const width: usize = self.mask.width;
        var first_tile_column = self.mask.columns;
        var end_tile_column: usize = 0;
        var first_tile_row = self.mask.tiles.len / self.mask.columns;
        var end_tile_row: usize = 0;
        for (self.mask.tiles, 0..) |tile, index| {
            if (tile == null) continue;
            const tile_column = index % self.mask.columns;
            const tile_row = index / self.mask.columns;
            first_tile_column = @min(first_tile_column, tile_column);
            end_tile_column = @max(end_tile_column, tile_column + 1);
            first_tile_row = @min(first_tile_row, tile_row);
            end_tile_row = @max(end_tile_row, tile_row + 1);
        }
        if (end_tile_column == 0) return;
        const left = first_tile_column * tile_side -| @as(usize, radius);
        const right = @min(width, end_tile_column * tile_side + @as(usize, radius));
        if (right - left >= width - width / 4) return self.featherFull(radius);
        var source = try self.mask.clone();
        defer source.deinit();
        const allocator = self.mask.allocator;
        const height: usize = self.mask.height;
        const diameter: usize = @as(usize, radius) * 2 + 1;
        const area: u32 = @intCast(diameter * diameter);
        const first_row = first_tile_row * tile_side -| @as(usize, radius);
        const end_row = @min(height, end_tile_row * tile_side + @as(usize, radius));
        const active_width = right - left;
        const source_row = try allocator.alloc(u8, active_width);
        defer allocator.free(source_row);
        const output_row = try allocator.alloc(u8, active_width);
        defer allocator.free(output_row);
        const window_rows = try allocator.alloc(u8, active_width * diameter);
        defer allocator.free(window_rows);
        @memset(window_rows, 0);
        const verticals = try allocator.alloc(u32, active_width);
        defer allocator.free(verticals);
        @memset(verticals, 0);
        const first_source_row = first_row -| @as(usize, radius);
        const end_source_row = @min(height, first_row + @as(usize, radius));
        for (first_source_row..end_source_row) |row| {
            try alphaRange(source, row, left, source_row);
            const slot = window_rows[(row % diameter) * active_width ..][0..active_width];
            for (slot, source_row, verticals) |*previous, alpha, *vertical| {
                vertical.* = vertical.* - previous.* + alpha;
                previous.* = alpha;
            }
        }
        for (first_row..end_row) |row| {
            if (row >= @as(usize, radius) + 1) {
                const removed = row - @as(usize, radius) - 1;
                const slot = window_rows[(removed % diameter) * active_width ..][0..active_width];
                for (slot, verticals) |*previous, *vertical| {
                    vertical.* -= previous.*;
                    previous.* = 0;
                }
            }
            const added = row + @as(usize, radius);
            if (added < height) {
                try alphaRange(source, added, left, source_row);
                const slot = window_rows[(added % diameter) * active_width ..][0..active_width];
                for (slot, source_row, verticals) |*previous, alpha, *vertical| {
                    vertical.* = vertical.* - previous.* + alpha;
                    previous.* = alpha;
                }
            }
            var total: u32 = 0;
            const first_column = left -| @as(usize, radius);
            const last_column = @min(width, left + @as(usize, radius) + 1);
            for (first_column..last_column) |column| {
                if (column >= left and column < right) total += verticals[column - left];
            }
            for (0..active_width) |offset| {
                const column = left + offset;
                output_row[offset] = @intCast(total / area);
                if (offset + 1 == active_width) continue;
                const incoming = column + @as(usize, radius) + 1;
                if (incoming < width and incoming >= left and incoming < right) total += verticals[incoming - left];
                if (column >= @as(usize, radius) and column - @as(usize, radius) >= left) total -= verticals[column - @as(usize, radius) - left];
            }
            const tile_row = row / tile_side;
            const local_row = row % tile_side;
            const first_output_tile = left / tile_side;
            const end_output_tile = (right + tile_side - 1) / tile_side;
            for (first_output_tile..end_output_tile) |tile_column| {
                const tile_left = tile_column * tile_side;
                const segment_left = @max(left, tile_left);
                const segment_right = @min(right, @min(width, tile_left + tile_side));
                const tile_index = tile_row * self.mask.columns + tile_column;
                const slice = output_row[segment_left - left ..][0 .. segment_right - segment_left];
                var nonzero = false;
                for (slice) |alpha| if (alpha != 0) {
                    nonzero = true;
                    break;
                };
                if (!nonzero and !self.mask.hasAllocatedTile(tile_index)) continue;
                const destination = try self.mask.rowSlice(tile_index, local_row, segment_left - tile_left, segment_right - segment_left);
                for (destination, slice) |*pixel, alpha| pixel.* = .{ .alpha = alpha };
            }
        }
    }

    fn featherFull(self: *Selection, radius: u8) !void {
        var source = try self.mask.clone();
        defer source.deinit();
        const allocator = self.mask.allocator;
        const width: usize = self.mask.width;
        const height: usize = self.mask.height;
        const diameter: usize = @as(usize, radius) * 2 + 1;
        const area: u32 = @intCast(diameter * diameter);
        const quotients = if (@as(usize, area) <= max_quotient_table_area) allocator.alloc(u8, 256 * @as(usize, area)) catch null else null;
        defer if (quotients) |table| allocator.free(table);
        if (quotients) |table| for (0..256) |quotient| @memset(table[quotient * area ..][0..area], @intCast(quotient));
        const source_row = try allocator.alloc(u8, width);
        defer allocator.free(source_row);
        const output_row = try allocator.alloc(u8, width);
        defer allocator.free(output_row);
        const window_rows = try allocator.alloc(u32, width * diameter);
        defer allocator.free(window_rows);
        @memset(window_rows, 0);
        const verticals = try allocator.alloc(u32, width);
        defer allocator.free(verticals);
        @memset(verticals, 0);
        for (0..@min(height, @as(usize, radius))) |row| {
            try alphaRow(source, row, source_row);
            const slot = window_rows[(row % diameter) * width ..][0..width];
            for (slot, source_row, verticals) |*previous, alpha, *vertical| {
                vertical.* = vertical.* - previous.* + alpha;
                previous.* = alpha;
            }
        }
        for (0..height) |row| {
            if (row >= @as(usize, radius) + 1) {
                const removed = row - @as(usize, radius) - 1;
                const slot = window_rows[(removed % diameter) * width ..][0..width];
                for (slot, verticals) |*previous, *vertical| {
                    vertical.* -= previous.*;
                    previous.* = 0;
                }
            }
            const added = row + @as(usize, radius);
            if (added < height) {
                try alphaRow(source, added, source_row);
                const slot = window_rows[(added % diameter) * width ..][0..width];
                for (slot, source_row, verticals) |*previous, alpha, *vertical| {
                    vertical.* = vertical.* - previous.* + alpha;
                    previous.* = alpha;
                }
            }
            var total: u32 = 0;
            for (verticals[0..@min(width, @as(usize, radius) + 1)]) |value| total += value;
            for (0..width) |column| {
                if (column > 0) {
                    if (column +| @as(usize, radius) < width) total += verticals[column + radius];
                    if (column > radius) total -= verticals[column - radius - 1];
                }
                output_row[column] = if (quotients) |table| table[total] else @intCast(total / area);
            }
            const tile_row = row / tile_side;
            const local_row = row % tile_side;
            for (0..self.mask.columns) |tile_column| {
                const left = tile_column * tile_side;
                const segment_width = @min(tile_side, width - left);
                const tile_index = tile_row * self.mask.columns + tile_column;
                const slice = output_row[left..][0..segment_width];
                var nonzero = false;
                for (slice) |alpha| if (alpha != 0) {
                    nonzero = true;
                    break;
                };
                if (!nonzero and !self.mask.hasAllocatedTile(tile_index)) continue;
                const destination = try self.mask.rowSlice(tile_index, local_row, 0, segment_width);
                for (destination, slice) |*pixel, alpha| pixel.* = .{ .alpha = alpha };
            }
        }
    }

    fn alphaRow(source: Surface, row: usize, destination: []u8) !void {
        @memset(destination, 0);
        const tile_row = row / tile_side;
        const local_row = row % tile_side;
        for (0..source.columns) |tile_column| {
            const left = tile_column * tile_side;
            const width = @min(tile_side, @as(usize, source.width) - left);
            const tile = source.tiles[tile_row * source.columns + tile_column] orelse continue;
            for (tile.pixels[local_row * tile_side ..][0..width], destination[left..][0..width]) |pixel, *alpha| alpha.* = pixel.alpha;
        }
    }

    fn alphaRange(source: Surface, row: usize, left: usize, destination: []u8) !void {
        @memset(destination, 0);
        const right = left + destination.len;
        const tile_row = row / tile_side;
        const local_row = row % tile_side;
        const first_tile = left / tile_side;
        const end_tile = (right + tile_side - 1) / tile_side;
        for (first_tile..end_tile) |tile_column| {
            const tile_left = tile_column * tile_side;
            const segment_left = @max(left, tile_left);
            const segment_right = @min(right, @min(@as(usize, source.width), tile_left + tile_side));
            const tile = source.tiles[tile_row * source.columns + tile_column] orelse continue;
            const source_start = local_row * tile_side + segment_left - tile_left;
            for (tile.pixels[source_start..][0 .. segment_right - segment_left], destination[segment_left - left ..][0 .. segment_right - segment_left]) |pixel, *alpha| alpha.* = pixel.alpha;
        }
    }

    pub fn combine(self: *Selection, other: Selection, mode: Combine) !void {
        if (self.mask.width != other.mask.width or self.mask.height != other.mask.height) return error.DimensionMismatch;
        if (mode == .replace) {
            const replacement = try other.mask.clone();
            self.mask.deinit();
            self.mask = replacement;
            return;
        }
        switch (mode) {
            .add, .xor => {
                for (other.mask.tiles, 0..) |tile, index| {
                    if (tile == null) continue;
                    if (!self.mask.hasAllocatedTile(index)) {
                        self.mask.shareTile(other.mask, index);
                    } else {
                        try combineTile(&self.mask, other.mask, index, mode);
                    }
                }
            },
            .subtract => {
                for (other.mask.tiles, 0..) |tile, index| {
                    if (tile != null and self.mask.hasAllocatedTile(index)) try combineTile(&self.mask, other.mask, index, mode);
                }
            },
            .intersect => {
                for (self.mask.tiles, 0..) |tile, index| {
                    if (tile == null) continue;
                    if (other.mask.hasAllocatedTile(index)) {
                        try combineTile(&self.mask, other.mask, index, mode);
                    } else {
                        self.mask.clearTile(index);
                    }
                }
            },
            .replace => unreachable,
        }
    }

    pub fn bounds(self: Selection) ?tools.Rect {
        var result: tools.Rect = .{ .left = @intCast(self.mask.width), .top = @intCast(self.mask.height), .right = 0, .bottom = 0 };
        for (self.mask.tiles, 0..) |slot, index| {
            const tile = slot orelse continue;
            const left = (index % self.mask.columns) * tile_side;
            const top = (index / self.mask.columns) * tile_side;
            const width = @min(tile_side, @as(usize, self.mask.width) - left);
            const height = @min(tile_side, @as(usize, self.mask.height) - top);
            if (left >= result.left and top >= result.top and left + width <= result.right and top + height <= result.bottom) continue;
            for (0..height) |row| for (0..width) |column| {
                if (tile.pixels[row * tile_side + column].alpha == 0) continue;
                const horizontal: i32 = @intCast(left + column);
                const vertical: i32 = @intCast(top + row);
                result.left = @min(result.left, horizontal);
                result.top = @min(result.top, vertical);
                result.right = @max(result.right, horizontal + 1);
                result.bottom = @max(result.bottom, vertical + 1);
            };
        }
        return if (result.right > result.left and result.bottom > result.top) result else null;
    }
};

fn similar(first: Color, second: Color, tolerance: u8) bool {
    if (tolerance == 0) return first.eql(second);
    inline for (.{ "red", "green", "blue", "alpha" }) |field| {
        if (@abs(@as(i16, @field(first, field)) - @as(i16, @field(second, field))) > tolerance) return false;
    }
    return true;
}

test "wand color similarity keeps the inclusive per-channel tolerance boundary" {
    const colors = [_]Color{
        .transparent,
        .white,
        .{ .red = 1 },
        .{ .alpha = 1 },
        .{ .red = 128, .green = 64, .blue = 200, .alpha = 255 },
        .{ .red = 129, .green = 65, .blue = 199, .alpha = 254 },
    };
    for (colors) |first| for (colors) |second| {
        const difference = @max(
            @max(@abs(@as(i16, first.red) - second.red), @abs(@as(i16, first.green) - second.green)),
            @max(@abs(@as(i16, first.blue) - second.blue), @abs(@as(i16, first.alpha) - second.alpha)),
        );
        for (0..256) |tolerance| {
            try std.testing.expectEqual(@as(i16, @intCast(tolerance)) >= difference, similar(first, second, @intCast(tolerance)));
        }
    };
}

test "selection bounds ignore transparent tiles and clip partial-edge tiles" {
    var selection = try Selection.init(std.testing.allocator, 71, 67);
    defer selection.deinit();
    const corner_tile = try selection.mask.writableTile(selection.mask.tiles.len - 1);
    corner_tile[tile_side * tile_side - 1] = .white;
    try selection.mask.set(0, 0, .{ .red = 255, .alpha = 0 });
    try std.testing.expectEqual(null, selection.bounds());

    try selection.mask.set(32, 31, .{ .alpha = 1 });
    try std.testing.expectEqual(tools.Rect{ .left = 32, .top = 31, .right = 33, .bottom = 32 }, selection.bounds().?);
    try selection.mask.set(70, 66, .white);
    try selection.mask.set(21, 64, .{ .alpha = 128 });
    try std.testing.expectEqual(tools.Rect{ .left = 21, .top = 31, .right = 71, .bottom = 67 }, selection.bounds().?);

    try selection.mask.fill(.white);
    try std.testing.expectEqual(tools.Rect{ .left = 0, .top = 0, .right = 71, .bottom = 67 }, selection.bounds().?);
}

test "selection inversion matches per-pixel reference and preserves snapshots and padding" {
    for ([_][2]u32{ .{ 1, 1 }, .{ 64, 32 }, .{ 71, 39 } }) |dimensions| {
        for (0..3) |pattern| {
            var selection = try Selection.init(std.testing.allocator, dimensions[0], dimensions[1]);
            defer selection.deinit();
            if (pattern == 1) try selection.mask.fill(.white);
            if (pattern == 2) {
                for (0..dimensions[1]) |row| for (0..dimensions[0]) |column| {
                    if ((row + column) % 5 == 0) try selection.mask.set(@intCast(column), @intCast(row), .{ .red = 73, .alpha = @truncate(row * 17 + column * 31) });
                };
            }
            var snapshot = try selection.clone();
            defer snapshot.deinit();
            try selection.invert();
            for (selection.mask.tiles, 0..) |slot, index| {
                const original = snapshot.mask.tiles[index];
                // A released tile reads as transparent pixels.
                const tile = if (slot) |present| present.pixels else @as([tile_side * tile_side]Color, @splat(.transparent));
                for (0..tile_side) |row| for (0..tile_side) |column| {
                    const horizontal = index % selection.mask.columns * tile_side + column;
                    const vertical = index / selection.mask.columns * tile_side + row;
                    const before = if (original) |pixels| pixels.pixels[row * tile_side + column] else Color.transparent;
                    const expected: Color = if (horizontal < dimensions[0] and vertical < dimensions[1]) .{ .alpha = 255 - before.alpha } else before;
                    try std.testing.expectEqual(expected, tile[row * tile_side + column]);
                };
            }
            try selection.invert();
            for (0..dimensions[1]) |row| for (0..dimensions[0]) |column| {
                try std.testing.expectEqual(snapshot.coverage(@intCast(column), @intCast(row)), selection.coverage(@intCast(column), @intCast(row)));
            };
        }
    }
}

test "inverting a fully opaque selection clears whole tiles and keeps edge padding" {
    var selection = try Selection.init(std.testing.allocator, 71, 39);
    defer selection.deinit();
    try selection.mask.fill(.white);
    try std.testing.expectEqual(@as(usize, 6), selection.mask.allocatedTiles());
    // Padding outside the canvas keeps a sentinel so the test proves it survives.
    const corner_index = selection.mask.tiles.len - 1;
    const corner = selection.mask.tiles[corner_index].?;
    corner.pixels[tile_side * tile_side - 1] = .{ .red = 9, .alpha = 9 };
    try selection.invert();
    // Whole tiles are released; the partial edge tile stays allocated with
    // transparent valid pixels and untouched padding.
    try std.testing.expectEqual(@as(usize, 4), selection.mask.allocatedTiles());
    try std.testing.expectEqual(Color{ .red = 9, .alpha = 9 }, selection.mask.tiles[corner_index].?.pixels[tile_side * tile_side - 1]);
    try std.testing.expectEqual(@as(?tools.Rect, null), selection.bounds());
    try std.testing.expectEqual(@as(u8, 0), selection.coverage(0, 0));
    try std.testing.expectEqual(@as(u8, 0), selection.coverage(70, 38));
    try selection.invert();
    try std.testing.expectEqual(@as(u8, 255), selection.coverage(0, 0));
    try std.testing.expectEqual(@as(u8, 255), selection.coverage(70, 38));
    try std.testing.expectEqual(tools.Rect{ .left = 0, .top = 0, .right = 71, .bottom = 39 }, selection.bounds().?);
}

test "wand connectivity, polygon, combination and snapshot isolation" {
    var source = try Surface.init(std.testing.allocator, 5, 3);
    defer source.deinit();
    for (0..3) |row| try source.set(2, @intCast(row), .black);
    var selection = try Selection.init(std.testing.allocator, 5, 3);
    defer selection.deinit();
    try selection.wand(source, 0, 0, 0, true);
    try std.testing.expect(selection.contains(1, 2));
    try std.testing.expect(!selection.contains(4, 2));
    var snapshot = try selection.clone();
    defer snapshot.deinit();
    try selection.invert();
    try std.testing.expect(snapshot.contains(0, 0));
    try std.testing.expect(!selection.contains(0, 0));
    try selection.combine(snapshot, .add);
    try std.testing.expectEqual(@as(i32, 5), selection.bounds().?.right);
    var triangle = try Selection.init(std.testing.allocator, 5, 3);
    defer triangle.deinit();
    try triangle.polygon(&.{ .{ .horizontal = 0, .vertical = 0 }, .{ .horizontal = 4, .vertical = 0 }, .{ .horizontal = 0, .vertical = 3 } });
    try std.testing.expect(triangle.contains(0, 0));
    try std.testing.expect(!triangle.contains(4, 2));
}

test "span wand matches per-pixel reference across tiles and tolerance" {
    const width = 71;
    const height = 39;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    for (0..height) |row| for (0..width) |column| {
        const block = (column / 7 + row / 5) % 4;
        const base: u8 = @intCast(block * 40);
        try source.set(@intCast(column), @intCast(row), .{ .red = base + @as(u8, @intCast((column + row) % 5)), .green = base, .blue = base, .alpha = if ((column * 3 + row) % 13 == 0) 128 else 255 });
    };
    const seeds = [_][3]i32{ .{ 0, 0, 0 }, .{ 31, 18, 8 }, .{ 70, 38, 16 }, .{ 12, 20, 40 } };
    for (seeds) |seed| {
        var expected = try Selection.init(std.testing.allocator, width, height);
        defer expected.deinit();
        const target = source.get(seed[0], seed[1]);
        const count = @as(usize, width) * height;
        const visited = try std.testing.allocator.alloc(bool, count);
        defer std.testing.allocator.free(visited);
        @memset(visited, false);
        var queue: std.ArrayList(usize) = .empty;
        defer queue.deinit(std.testing.allocator);
        const start = @as(usize, @intCast(seed[1])) * width + @as(usize, @intCast(seed[0]));
        try queue.append(std.testing.allocator, start);
        visited[start] = true;
        var cursor: usize = 0;
        while (cursor < queue.items.len) : (cursor += 1) {
            const index = queue.items[cursor];
            const column: i32 = @intCast(index % width);
            const row: i32 = @intCast(index / width);
            if (!similar(source.get(column, row), target, @intCast(seed[2]))) continue;
            try expected.mask.set(column, row, .white);
            for ([_][2]i32{ .{ column - 1, row }, .{ column + 1, row }, .{ column, row - 1 }, .{ column, row + 1 } }) |neighbor| {
                if (neighbor[0] < 0 or neighbor[1] < 0 or neighbor[0] >= width or neighbor[1] >= height) continue;
                const next = @as(usize, @intCast(neighbor[1])) * width + @as(usize, @intCast(neighbor[0]));
                if (visited[next]) continue;
                try queue.append(std.testing.allocator, next);
                visited[next] = true;
            }
        }
        var actual = try Selection.init(std.testing.allocator, width, height);
        defer actual.deinit();
        try actual.wand(source, seed[0], seed[1], @intCast(seed[2]), true);
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.coverage(@intCast(column), @intCast(row)), actual.coverage(@intCast(column), @intCast(row)));
        };
    }
}

test "full-width wand spans preserve every row across tile boundaries" {
    const width = 71;
    const height = 39;
    var source = try Surface.init(std.testing.allocator, width, height);
    defer source.deinit();
    for (0..height) |row| for (0..width) |column| try source.set(@intCast(column), @intCast(row), .{ .red = 34, .green = 119, .blue = 200, .alpha = 255 });
    var selection = try Selection.init(std.testing.allocator, width, height);
    defer selection.deinit();
    try selection.wand(source, 0, 0, 1, true);
    for (0..height) |row| for (0..width) |column| try std.testing.expectEqual(@as(u8, 255), selection.coverage(@intCast(column), @intCast(row)));
}

test "uniform wand preserves sparse RGBA semantics and selection snapshots" {
    for ([_]Color{ .transparent, .{ .red = 34, .green = 119, .blue = 200, .alpha = 128 } }) |color| {
        var source = try Surface.init(std.testing.allocator, 71, 39);
        defer source.deinit();
        try source.fill(color);
        if (source.tiles[source.tiles.len - 1]) |tile| tile.pixels[tile_side * tile_side - 1] = .white;
        for ([_]bool{ true, false }) |contiguous| {
            var selection = try Selection.init(std.testing.allocator, 71, 39);
            defer selection.deinit();
            try selection.mask.set(32, 31, .{ .alpha = 128 });
            var snapshot = try selection.clone();
            defer snapshot.deinit();
            try selection.wand(source, 35, 20, 0, contiguous);
            for (0..39) |row| for (0..71) |column| {
                try std.testing.expectEqual(@as(u8, 255), selection.coverage(@intCast(column), @intCast(row)));
                try std.testing.expectEqual(@as(u8, if (column == 32 and row == 31) 128 else 0), snapshot.coverage(@intCast(column), @intCast(row)));
            };
            try std.testing.expectEqual(color, source.get(35, 20));
        }
    }
}

test "wand checks every valid source channel before uniform fallback" {
    for ([_]Color{
        .{ .red = 1 },
        .{ .green = 1 },
        .{ .blue = 1 },
        .{ .alpha = 1 },
    }) |different| {
        var source = try Surface.init(std.testing.allocator, 71, 39);
        defer source.deinit();
        try source.set(70, 38, different);
        for ([_]bool{ true, false }) |contiguous| {
            for ([_]u8{ 0, 1 }) |tolerance| {
                var selection = try Selection.init(std.testing.allocator, 71, 39);
                defer selection.deinit();
                try selection.wand(source, 0, 0, tolerance, contiguous);
                for (0..39) |row| for (0..71) |column| {
                    const expected: u8 = if (column == 70 and row == 38 and tolerance == 0) 0 else 255;
                    try std.testing.expectEqual(expected, selection.coverage(@intCast(column), @intCast(row)));
                };
            }
        }
    }
}

test "wand tolerance fast path matches per-pixel reference on varied surfaces" {
    const width = 71;
    const height = 39;
    const target = Color.rgba(120, 80, 200, 255);
    for ([_]struct { tolerance: u8, differing: ?Color, expected_full: bool }{
        .{ .tolerance = 1, .differing = .{ .red = 121, .green = 81, .blue = 199, .alpha = 255 }, .expected_full = true },
        .{ .tolerance = 1, .differing = .{ .red = 122, .green = 80, .blue = 200, .alpha = 255 }, .expected_full = false },
        .{ .tolerance = 4, .differing = .{ .red = 120, .green = 84, .blue = 200, .alpha = 255 }, .expected_full = true },
        .{ .tolerance = 4, .differing = .{ .red = 120, .green = 85, .blue = 200, .alpha = 255 }, .expected_full = false },
    }) |case| {
        for ([_]bool{ true, false }) |contiguous| {
            var source = try Surface.init(std.testing.allocator, width, height);
            defer source.deinit();
            try source.fill(target);
            if (case.differing) |differing| try source.set(70, 38, differing);
            var expected = try Selection.init(std.testing.allocator, width, height);
            defer expected.deinit();
            const count = @as(usize, width) * height;
            const visited = try std.testing.allocator.alloc(bool, count);
            defer std.testing.allocator.free(visited);
            @memset(visited, false);
            var queue: std.ArrayList(usize) = .empty;
            defer queue.deinit(std.testing.allocator);
            try queue.append(std.testing.allocator, 0);
            visited[0] = true;
            var cursor: usize = 0;
            while (cursor < queue.items.len) : (cursor += 1) {
                const index = queue.items[cursor];
                const column: i32 = @intCast(index % width);
                const row: i32 = @intCast(index / width);
                if (!similar(source.get(column, row), target, case.tolerance)) continue;
                try expected.mask.set(column, row, .white);
                if (!contiguous) continue;
                for ([_][2]i32{ .{ column - 1, row }, .{ column + 1, row }, .{ column, row - 1 }, .{ column, row + 1 } }) |neighbor| {
                    if (neighbor[0] < 0 or neighbor[1] < 0 or neighbor[0] >= width or neighbor[1] >= height) continue;
                    const next = @as(usize, @intCast(neighbor[1])) * width + @as(usize, @intCast(neighbor[0]));
                    if (visited[next]) continue;
                    try queue.append(std.testing.allocator, next);
                    visited[next] = true;
                }
            }
            if (!contiguous) {
                for (0..height) |row| for (0..width) |column| {
                    if (similar(source.get(@intCast(column), @intCast(row)), target, case.tolerance)) try expected.mask.set(@intCast(column), @intCast(row), .white);
                };
            }
            var actual = try Selection.init(std.testing.allocator, width, height);
            defer actual.deinit();
            try actual.wand(source, 0, 0, case.tolerance, contiguous);
            for (0..height) |row| for (0..width) |column| {
                try std.testing.expectEqual(expected.coverage(@intCast(column), @intCast(row)), actual.coverage(@intCast(column), @intCast(row)));
            };
            if (case.expected_full) try std.testing.expectEqual(tools.Rect{ .left = 0, .top = 0, .right = width, .bottom = height }, actual.bounds().?);
        }
    }
}

test "scanline polygons match the pixel-center rule across tiles and canvas edges" {
    const polygons = [_][]const tools.Point{
        &.{ .{ .horizontal = 2.5, .vertical = 1.5 }, .{ .horizontal = 64.5, .vertical = 1.5 }, .{ .horizontal = 31.5, .vertical = 17.5 }, .{ .horizontal = 64.5, .vertical = 33.5 }, .{ .horizontal = 2.5, .vertical = 33.5 } },
        &.{ .{ .horizontal = -10, .vertical = -3 }, .{ .horizontal = 70, .vertical = 40 }, .{ .horizontal = -10, .vertical = 40 }, .{ .horizontal = 70, .vertical = -3 }, .{ .horizontal = 70, .vertical = -3 } },
        &.{ .{ .horizontal = -20, .vertical = -20 }, .{ .horizontal = -10, .vertical = -10 }, .{ .horizontal = -20, .vertical = -10 } },
        &.{ .{ .horizontal = 1, .vertical = 10.5 }, .{ .horizontal = 30, .vertical = 10.5 }, .{ .horizontal = 50, .vertical = 10.5 } },
    };
    for (polygons) |points| {
        var selection = try Selection.init(std.testing.allocator, 65, 34);
        defer selection.deinit();
        try selection.mask.set(0, 0, .{ .alpha = 128 });
        try selection.polygon(points);
        for (0..selection.mask.height) |row| for (0..selection.mask.width) |column| {
            const horizontal = @as(f64, @floatFromInt(column)) + 0.5;
            const vertical = @as(f64, @floatFromInt(row)) + 0.5;
            var inside = false;
            var previous = points[points.len - 1];
            for (points) |point| {
                if ((point.vertical > vertical) != (previous.vertical > vertical) and horizontal < (previous.horizontal - point.horizontal) * (vertical - point.vertical) / (previous.vertical - point.vertical) + point.horizontal) inside = !inside;
                previous = point;
            }
            const expected: u8 = if (inside) 255 else if (column == 0 and row == 0) 128 else 0;
            try std.testing.expectEqual(expected, selection.coverage(@intCast(column), @intCast(row)));
        };
    }
}

test "grow expands and feather softens selection edges" {
    var selection = try Selection.init(std.testing.allocator, 9, 9);
    defer selection.deinit();
    try selection.mask.set(4, 4, .white);
    try selection.grow(2);
    try std.testing.expectEqual(255, selection.coverage(4, 6));
    try std.testing.expectEqual(255, selection.coverage(6, 4));
    try std.testing.expectEqual(0, selection.coverage(7, 7));
    try selection.feather(1);
    const edge = selection.coverage(4, 6);
    try std.testing.expect(edge > 0 and edge < 255);
}

test "combine matches the per-pixel reference across tile edges and modes" {
    const width = 67;
    const height = 35;
    for (std.enums.values(Combine)) |mode| {
        var first = try Selection.init(std.testing.allocator, width, height);
        defer first.deinit();
        var second = try Selection.init(std.testing.allocator, width, height);
        defer second.deinit();
        for (0..height) |row| for (0..width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            if ((column + row) % 3 != 0) try first.mask.set(horizontal, vertical, .{ .alpha = @truncate(column * 5 + row * 3) });
            if ((column * 2 + row) % 5 != 0) try second.mask.set(horizontal, vertical, .{ .alpha = @truncate(255 - (column * 7 + row * 11) % 256) });
        };
        var expected = try first.clone();
        defer expected.deinit();
        for (0..height) |row| for (0..width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            try expected.mask.set(horizontal, vertical, .{ .alpha = combineAlpha(mode, first.coverage(horizontal, vertical), second.coverage(horizontal, vertical)) });
        };
        try first.combine(second, mode);
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.coverage(@intCast(column), @intCast(row)), first.coverage(@intCast(column), @intCast(row)));
        };
    }
}

test "feather matches the quadratic neighborhood reference across tile edges" {
    const width = 35;
    const height = 34;
    for ([_]u8{ 1, 4, 16 }) |radius| {
        var source = try Surface.init(std.testing.allocator, width, height);
        defer source.deinit();
        for (0..height) |row| for (0..width) |column| {
            const alpha: u8 = if ((column * 13 + row * 7) % 11 == 0) @truncate(32 + (column * 17 + row * 19) % 224) else 0;
            if (alpha != 0) try source.set(@intCast(column), @intCast(row), .{ .alpha = alpha });
        };
        var expected = try source.clone();
        defer expected.deinit();
        const diameter: i32 = @as(i32, radius) * 2 + 1;
        const area: u32 = @intCast(diameter * diameter);
        for (0..height) |row| for (0..width) |column| {
            var total: u32 = 0;
            var offset_vertical: i32 = -@as(i32, radius);
            while (offset_vertical <= @as(i32, radius)) : (offset_vertical += 1) {
                var offset_horizontal: i32 = -@as(i32, radius);
                while (offset_horizontal <= @as(i32, radius)) : (offset_horizontal += 1) {
                    total += source.get(@as(i32, @intCast(column)) + offset_horizontal, @as(i32, @intCast(row)) + offset_vertical).alpha;
                }
            }
            try expected.set(@intCast(column), @intCast(row), .{ .alpha = @intCast(total / area) });
        };
        var selection = Selection{ .mask = try source.clone() };
        defer selection.deinit();
        try selection.feather(radius);
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.get(@intCast(column), @intCast(row)), selection.mask.get(@intCast(column), @intCast(row)));
        };
    }
}

test "feather limits work to sparse selection bounds without changing pixels" {
    const width = 384;
    const height = 256;
    for ([_]u8{ 4, 16 }) |radius| {
        var source = try Surface.init(std.testing.allocator, width, height);
        defer source.deinit();
        for (64..101) |row| for (96..133) |column| {
            if ((column * 13 + row * 7) % 5 != 0) continue;
            try source.set(@intCast(column), @intCast(row), .{ .alpha = @truncate(32 + (column * 17 + row * 19) % 224) });
        };
        var expected = try source.clone();
        defer expected.deinit();
        const diameter: i32 = @as(i32, radius) * 2 + 1;
        const area: u32 = @intCast(diameter * diameter);
        for (0..height) |row| for (0..width) |column| {
            var total: u32 = 0;
            var offset_vertical: i32 = -@as(i32, radius);
            while (offset_vertical <= @as(i32, radius)) : (offset_vertical += 1) {
                var offset_horizontal: i32 = -@as(i32, radius);
                while (offset_horizontal <= @as(i32, radius)) : (offset_horizontal += 1) {
                    total += source.get(@as(i32, @intCast(column)) + offset_horizontal, @as(i32, @intCast(row)) + offset_vertical).alpha;
                }
            }
            try expected.set(@intCast(column), @intCast(row), .{ .alpha = @intCast(total / area) });
        };
        var selection = Selection{ .mask = try source.clone() };
        defer selection.deinit();
        try selection.feather(radius);
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.get(@intCast(column), @intCast(row)), selection.mask.get(@intCast(column), @intCast(row)));
        };
    }
}

test "feather matches the reference with and without the quotient table" {
    const width = 9;
    const height = 8;
    for ([_]u8{ 31, 32 }) |radius| {
        var source = try Surface.init(std.testing.allocator, width, height);
        defer source.deinit();
        for (0..height) |row| for (0..width) |column| {
            const alpha: u8 = @truncate(17 + (column * 37 + row * 53) % 239);
            try source.set(@intCast(column), @intCast(row), .{ .alpha = alpha });
        };
        var expected = try source.clone();
        defer expected.deinit();
        const diameter: i32 = @as(i32, radius) * 2 + 1;
        const area: u32 = @intCast(diameter * diameter);
        for (0..height) |row| for (0..width) |column| {
            var total: u32 = 0;
            var offset_vertical: i32 = -@as(i32, radius);
            while (offset_vertical <= @as(i32, radius)) : (offset_vertical += 1) {
                var offset_horizontal: i32 = -@as(i32, radius);
                while (offset_horizontal <= @as(i32, radius)) : (offset_horizontal += 1) {
                    total += source.get(@as(i32, @intCast(column)) + offset_horizontal, @as(i32, @intCast(row)) + offset_vertical).alpha;
                }
            }
            try expected.set(@intCast(column), @intCast(row), .{ .alpha = @intCast(total / area) });
        };
        var selection = Selection{ .mask = try source.clone() };
        defer selection.deinit();
        try selection.feather(radius);
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.get(@intCast(column), @intCast(row)), selection.mask.get(@intCast(column), @intCast(row)));
        };
    }
}

test "feather bounds sparse rows at both canvas edges" {
    const width = 192;
    const height = 129;
    for ([_]usize{ 0, 124 }) |top| {
        var source = try Surface.init(std.testing.allocator, width, height);
        defer source.deinit();
        const bottom = @min(height, top + 5);
        for (top..bottom) |row| for (65..99) |column| {
            if ((column * 13 + row * 7) % 5 != 0) continue;
            try source.set(@intCast(column), @intCast(row), .{ .alpha = @truncate(32 + (column * 17 + row * 19) % 224) });
        };
        var expected = try source.clone();
        defer expected.deinit();
        const radius: i32 = 16;
        const diameter: u32 = @intCast(radius * 2 + 1);
        const area = diameter * diameter;
        for (0..height) |row| for (0..width) |column| {
            var total: u32 = 0;
            var offset_vertical: i32 = -radius;
            while (offset_vertical <= radius) : (offset_vertical += 1) {
                var offset_horizontal: i32 = -radius;
                while (offset_horizontal <= radius) : (offset_horizontal += 1) {
                    total += source.get(@as(i32, @intCast(column)) + offset_horizontal, @as(i32, @intCast(row)) + offset_vertical).alpha;
                }
            }
            try expected.set(@intCast(column), @intCast(row), .{ .alpha = @intCast(total / area) });
        };
        var selection = Selection{ .mask = try source.clone() };
        defer selection.deinit();
        try selection.feather(@intCast(radius));
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.get(@intCast(column), @intCast(row)), selection.mask.get(@intCast(column), @intCast(row)));
        };
    }
}

test "grow matches the circular neighborhood reference across tile edges" {
    const width = 35;
    const height = 34;
    for ([_]u8{ 1, 4, 8 }) |radius| {
        var source = try Surface.init(std.testing.allocator, width, height);
        defer source.deinit();
        for (0..height) |row| for (0..width) |column| {
            const alpha: u8 = if ((column * 13 + row * 7) % 11 == 0) @truncate(32 + (column * 17 + row * 19) % 224) else 0;
            if (alpha != 0) try source.set(@intCast(column), @intCast(row), .{ .alpha = alpha });
        };
        var expected = try source.clone();
        defer expected.deinit();
        const limit: i32 = radius;
        for (0..height) |row| for (0..width) |column| {
            var best: u8 = 0;
            var offset_vertical: i32 = -limit;
            while (offset_vertical <= limit) : (offset_vertical += 1) {
                var offset_horizontal: i32 = -limit;
                while (offset_horizontal <= limit) : (offset_horizontal += 1) {
                    if (offset_horizontal * offset_horizontal + offset_vertical * offset_vertical > limit * limit) continue;
                    best = @max(best, source.get(@as(i32, @intCast(column)) + offset_horizontal, @as(i32, @intCast(row)) + offset_vertical).alpha);
                }
            }
            try expected.set(@intCast(column), @intCast(row), .{ .alpha = best });
        };
        var selection = Selection{ .mask = try source.clone() };
        defer selection.deinit();
        try selection.grow(radius);
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.get(@intCast(column), @intCast(row)), selection.mask.get(@intCast(column), @intCast(row)));
        };
    }
}

test "solid rectangle growth matches the circular neighborhood reference" {
    const width = 67;
    const height = 65;
    const rectangle = tools.Rect{ .left = 1, .top = 2, .right = 64, .bottom = 62 };
    for ([_]u8{ 1, 4, 8 }) |radius| {
        var source = try Surface.init(std.testing.allocator, width, height);
        defer source.deinit();
        for (@as(usize, @intCast(rectangle.top))..@as(usize, @intCast(rectangle.bottom))) |row| for (@as(usize, @intCast(rectangle.left))..@as(usize, @intCast(rectangle.right))) |column| {
            try source.set(@intCast(column), @intCast(row), .white);
        };
        var expected = try source.clone();
        defer expected.deinit();
        const limit: i32 = radius;
        for (0..height) |row| for (0..width) |column| {
            var best: u8 = 0;
            var offset_vertical: i32 = -limit;
            while (offset_vertical <= limit) : (offset_vertical += 1) {
                var offset_horizontal: i32 = -limit;
                while (offset_horizontal <= limit) : (offset_horizontal += 1) {
                    if (offset_horizontal * offset_horizontal + offset_vertical * offset_vertical > limit * limit) continue;
                    best = @max(best, source.get(@as(i32, @intCast(column)) + offset_horizontal, @as(i32, @intCast(row)) + offset_vertical).alpha);
                }
            }
            try expected.set(@intCast(column), @intCast(row), .{ .alpha = best });
        };
        var selection = Selection{ .mask = try source.clone() };
        defer selection.deinit();
        try selection.grow(radius);
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.get(@intCast(column), @intCast(row)), selection.mask.get(@intCast(column), @intCast(row)));
        };
    }
}

test "solid rectangle detection rejects holes and partial alpha" {
    const width = 18;
    const height = 17;
    for ([_]u8{ 0, 128 }) |exceptional_alpha| {
        var source = try Surface.init(std.testing.allocator, width, height);
        defer source.deinit();
        for (5..13) |row| for (4..14) |column| try source.set(@intCast(column), @intCast(row), .white);
        try source.set(8, 9, .{ .alpha = exceptional_alpha });
        var expected = try source.clone();
        defer expected.deinit();
        const radius: i32 = 3;
        for (0..height) |row| for (0..width) |column| {
            var best: u8 = 0;
            var offset_vertical: i32 = -radius;
            while (offset_vertical <= radius) : (offset_vertical += 1) {
                var offset_horizontal: i32 = -radius;
                while (offset_horizontal <= radius) : (offset_horizontal += 1) {
                    if (offset_horizontal * offset_horizontal + offset_vertical * offset_vertical > radius * radius) continue;
                    best = @max(best, source.get(@as(i32, @intCast(column)) + offset_horizontal, @as(i32, @intCast(row)) + offset_vertical).alpha);
                }
            }
            try expected.set(@intCast(column), @intCast(row), .{ .alpha = best });
        };
        var selection = Selection{ .mask = try source.clone() };
        defer selection.deinit();
        try selection.grow(@intCast(radius));
        for (0..height) |row| for (0..width) |column| {
            try std.testing.expectEqual(expected.get(@intCast(column), @intCast(row)), selection.mask.get(@intCast(column), @intCast(row)));
        };
    }
}
