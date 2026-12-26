const std = @import("std");
const Color = @import("color.zig").Color;
const Allocator = std.mem.Allocator;

pub const tile_side = 32;
pub const max_pixels = 64 * 1024 * 1024;
var tile_serial: std.atomic.Value(u64) = .init(1);
const Tile = struct { references: usize = 1, serial: u64 = 0, generation: u64 = 0, pixels: [tile_side * tile_side]Color = @splat(.transparent) };
const transparent_row: [tile_side]Color = @splat(.transparent);

pub const Patch = struct {
    index: usize,
    tile: ?*Tile,

    pub fn deinit(self: Patch, allocator: Allocator) void {
        if (self.tile) |tile| {
            if (@atomicRmw(usize, &tile.references, .Sub, 1, .acq_rel) == 1) allocator.destroy(tile);
        }
    }
};

pub const Surface = struct {
    allocator: Allocator,
    width: u32,
    height: u32,
    columns: usize,
    tiles: []?*Tile,

    pub fn init(allocator: Allocator, width: u32, height: u32) !Surface {
        try validateDimensions(width, height);
        const columns = (@as(usize, width) + tile_side - 1) / tile_side;
        const rows = (@as(usize, height) + tile_side - 1) / tile_side;
        const tiles = try allocator.alloc(?*Tile, columns * rows);
        @memset(tiles, null);
        return .{ .allocator = allocator, .width = width, .height = height, .columns = columns, .tiles = tiles };
    }

    pub fn deinit(self: *Surface) void {
        for (self.tiles) |tile| if (tile) |present| self.release(present);
        self.allocator.free(self.tiles);
        self.* = undefined;
    }

    fn release(self: *Surface, tile: *Tile) void {
        if (@atomicRmw(usize, &tile.references, .Sub, 1, .acq_rel) == 1) self.allocator.destroy(tile);
    }

    pub fn clone(self: Surface) !Surface {
        const tiles = try self.allocator.dupe(?*Tile, self.tiles);
        for (tiles) |tile| if (tile) |present| {
            _ = @atomicRmw(usize, &present.references, .Add, 1, .monotonic);
        };
        var result = self;
        result.tiles = tiles;
        return result;
    }

    pub fn revision(self: Surface) u64 {
        var hash = std.hash.Wyhash.init(0);
        for (self.tiles, 0..) |slot, index| if (slot) |tile| {
            hash.update(std.mem.asBytes(&index));
            hash.update(std.mem.asBytes(&tile.serial));
            hash.update(std.mem.asBytes(&tile.generation));
        };
        return hash.final();
    }

    pub fn changes(self: Surface, previous: ?Surface) ![]Patch {
        var patches: std.ArrayList(Patch) = .empty;
        errdefer {
            for (patches.items) |patch| patch.deinit(self.allocator);
            patches.deinit(self.allocator);
        }
        for (self.tiles, 0..) |tile, index| {
            const before = if (previous) |old| if (old.width == self.width and old.height == self.height) old.tiles[index] else null else null;
            if (tile == before) continue;
            if (tile != null and before != null and std.mem.eql(u8, std.mem.asBytes(&tile.?.pixels), std.mem.asBytes(&before.?.pixels))) continue;
            try patches.append(self.allocator, .{ .index = index, .tile = tile });
            if (tile) |present| _ = @atomicRmw(usize, &present.references, .Add, 1, .monotonic);
        }
        return patches.toOwnedSlice(self.allocator);
    }

    pub fn applyPatches(self: *Surface, patches: []const Patch) void {
        for (patches) |patch| {
            if (self.tiles[patch.index]) |tile| self.release(tile);
            self.tiles[patch.index] = patch.tile;
            if (patch.tile) |tile| _ = @atomicRmw(usize, &tile.references, .Add, 1, .monotonic);
        }
    }

    pub fn clearTiles(self: *Surface) void {
        for (self.tiles) |tile| if (tile) |present| self.release(present);
        @memset(self.tiles, null);
    }

    pub fn clearTile(self: *Surface, index: usize) void {
        if (self.tiles[index]) |tile| {
            self.release(tile);
            self.tiles[index] = null;
        }
    }

    pub fn copyWindow(self: *Surface, source: Surface, left: usize, top: usize) !void {
        std.debug.assert(self.tiles.ptr != source.tiles.ptr);
        self.clearTiles();
        if (left >= source.width or top >= source.height) return;
        const right = @min(source.width, left + self.width);
        const bottom = @min(source.height, top + self.height);
        for (top / tile_side..(bottom - 1) / tile_side + 1) |tile_row| {
            for (left / tile_side..(right - 1) / tile_side + 1) |tile_column| {
                const tile = source.tiles[tile_row * source.columns + tile_column] orelse continue;
                const origin_x = tile_column * tile_side;
                const origin_y = tile_row * tile_side;
                for (@max(top, origin_y)..@min(bottom, origin_y + tile_side)) |row| {
                    for (@max(left, origin_x)..@min(right, origin_x + tile_side)) |column| {
                        const pixel = tile.pixels[(row - origin_y) * tile_side + column - origin_x];
                        try self.set(@intCast(column - left), @intCast(row - top), pixel);
                    }
                }
            }
        }
    }

    pub fn get(self: Surface, horizontal: i32, vertical: i32) Color {
        if (horizontal < 0 or vertical < 0 or horizontal >= self.width or vertical >= self.height) return .transparent;
        const column: usize = @intCast(horizontal);
        const row: usize = @intCast(vertical);
        const tile = self.tiles[(row / tile_side) * self.columns + column / tile_side] orelse return .transparent;
        return tile.pixels[(row % tile_side) * tile_side + column % tile_side];
    }

    pub fn alphaBytes(self: Surface, allocator: Allocator) ![]u8 {
        const bytes = try allocator.alloc(u8, @as(usize, self.width) * self.height);
        self.copyAlpha(bytes);
        return bytes;
    }

    pub fn copyAlpha(self: Surface, bytes: []u8) void {
        std.debug.assert(bytes.len == @as(usize, self.width) * self.height);
        @memset(bytes, 0);
        for (self.tiles, 0..) |tile, index| {
            const source = tile orelse continue;
            const tile_column = index % self.columns;
            const tile_row = index / self.columns;
            const left = tile_column * tile_side;
            const top = tile_row * tile_side;
            const width = @min(tile_side, @as(usize, self.width) - left);
            const height = @min(tile_side, @as(usize, self.height) - top);
            for (0..height) |row| for (0..width) |column| {
                bytes[(top + row) * self.width + left + column] = source.pixels[row * tile_side + column].alpha;
            };
        }
    }

    pub fn set(self: *Surface, horizontal: i32, vertical: i32, value: Color) !void {
        if (horizontal < 0 or vertical < 0 or horizontal >= self.width or vertical >= self.height) return;
        if (self.get(horizontal, vertical).eql(value)) return;
        try self.setChanged(horizontal, vertical, value);
    }

    pub fn setChanged(self: *Surface, horizontal: i32, vertical: i32, value: Color) !void {
        if (horizontal < 0 or vertical < 0 or horizontal >= self.width or vertical >= self.height) return;
        const column: usize = @intCast(horizontal);
        const row: usize = @intCast(vertical);
        const pixels = try self.writableTile((row / tile_side) * self.columns + column / tile_side);
        pixels[(row % tile_side) * tile_side + column % tile_side] = value;
    }

    /// Pixels of an allocated tile, made unique so they can be written in place.
    pub fn writableTile(self: *Surface, index: usize) ![]Color {
        const slot = &self.tiles[index];
        if (slot.*) |tile| {
            if (@atomicLoad(usize, &tile.references, .acquire) > 1) {
                const replacement = try self.allocator.create(Tile);
                replacement.* = .{ .pixels = tile.pixels, .generation = tile.generation, .serial = tile_serial.fetchAdd(1, .monotonic) };
                self.release(tile);
                slot.* = replacement;
            }
        } else {
            const replacement = try self.allocator.create(Tile);
            replacement.* = .{ .serial = tile_serial.fetchAdd(1, .monotonic) };
            slot.* = replacement;
        }
        slot.*.?.generation +%= 1;
        return &slot.*.?.pixels;
    }

    pub fn fill(self: *Surface, value: Color) !void {
        if (value.eql(.transparent)) {
            self.clearTiles();
            return;
        }
        const rows = (@as(usize, self.height) + tile_side - 1) / tile_side;
        for (0..rows) |tile_row| for (0..self.columns) |tile_column| {
            const index = tile_row * self.columns + tile_column;
            if (self.tiles[index]) |tile| {
                if (@atomicLoad(usize, &tile.references, .acquire) == 1 and for (tile.pixels) |pixel| {
                    if (!pixel.eql(value)) break false;
                } else true) continue;
            }
            const replacement = try self.allocator.create(Tile);
            replacement.* = .{ .pixels = @splat(value), .serial = tile_serial.fetchAdd(1, .monotonic) };
            if (self.tiles[index]) |tile| self.release(tile);
            self.tiles[index] = replacement;
        };
    }

    pub fn allocatedTiles(self: Surface) usize {
        var count: usize = 0;
        for (self.tiles) |tile| if (tile != null) {
            count += 1;
        };
        return count;
    }

    pub fn isUniform(self: Surface, value: Color) bool {
        const packed_value: u32 = @bitCast([_]u8{ value.red, value.green, value.blue, value.alpha });
        for (self.tiles, 0..) |tile, index| {
            const tile_row = index / self.columns;
            const tile_column = index % self.columns;
            const width = @min(tile_side, @as(usize, self.width) - tile_column * tile_side);
            const height = @min(tile_side, @as(usize, self.height) - tile_row * tile_side);
            const pixels = if (tile) |present| &present.pixels else null;
            if (pixels) |tile_pixels| {
                for (0..height) |row| for (tile_pixels[row * tile_side ..][0..width]) |pixel| {
                    if (@as(u32, @bitCast([_]u8{ pixel.red, pixel.green, pixel.blue, pixel.alpha })) != packed_value) return false;
                };
            } else if (!value.eql(.transparent)) return false;
        }
        return true;
    }

    pub fn hasAllocatedTile(self: Surface, index: usize) bool {
        return index < self.tiles.len and self.tiles[index] != null;
    }

    /// Shares one tile with another surface using copy-on-write ownership.
    pub fn shareTile(self: *Surface, source: Surface, index: usize) void {
        if (self.tiles[index]) |tile| self.release(tile);
        self.tiles[index] = source.tiles[index];
        if (self.tiles[index]) |tile| _ = @atomicRmw(usize, &tile.references, .Add, 1, .monotonic);
    }

    /// Writable pixels for the part of a row inside one tile.
    pub fn rowSlice(self: *Surface, index: usize, row: usize, left: usize, length: usize) ![]Color {
        std.debug.assert(index < self.tiles.len and row < tile_side and left + length <= tile_side);
        const pixels = try self.writableTile(index);
        return pixels[row * tile_side + left ..][0..length];
    }

    pub fn readRowSlice(self: Surface, index: usize, row: usize, left: usize, length: usize) []const Color {
        std.debug.assert(index < self.tiles.len and row < tile_side and left + length <= tile_side);
        const tile = self.tiles[index] orelse return transparent_row[left .. left + length];
        return tile.pixels[row * tile_side + left ..][0..length];
    }
};

pub fn validateDimensions(width: u32, height: u32) !void {
    if (width == 0 or height == 0 or width > 32768 or height > 32768 or @as(u64, width) * height > max_pixels) return error.InvalidDimensions;
}

test "sparse tiles copy only on mutation and clip outside canvas" {
    var original = try Surface.init(std.testing.allocator, 65, 40);
    defer original.deinit();
    try std.testing.expectEqual(0, original.allocatedTiles());
    try original.set(32, 31, .white);
    var snapshot = try original.clone();
    defer snapshot.deinit();
    try original.set(32, 31, .black);
    try std.testing.expect(snapshot.get(32, 31).eql(.white));
    try std.testing.expect(original.get(32, 31).eql(.black));
    try original.set(-1, 0, .white);
    try std.testing.expect(original.get(-1, 0).eql(.transparent));
    try std.testing.expectEqual(1, original.allocatedTiles());
    try std.testing.expectError(error.InvalidDimensions, Surface.init(std.testing.allocator, 0, 8));
}

test "uniform surface checks compare all color bytes across tile edges" {
    var surface = try Surface.init(std.testing.allocator, 35, 34);
    defer surface.deinit();
    try surface.fill(.{ .red = 17, .green = 31, .blue = 47, .alpha = 63 });
    try std.testing.expect(surface.isUniform(.{ .red = 17, .green = 31, .blue = 47, .alpha = 63 }));
    try std.testing.expect(!surface.isUniform(.{ .red = 16, .green = 31, .blue = 47, .alpha = 63 }));
    try std.testing.expect(!surface.isUniform(.{ .red = 17, .green = 30, .blue = 47, .alpha = 63 }));
    try std.testing.expect(!surface.isUniform(.{ .red = 17, .green = 31, .blue = 46, .alpha = 63 }));
    try std.testing.expect(!surface.isUniform(.{ .red = 17, .green = 31, .blue = 47, .alpha = 62 }));
    try surface.set(34, 33, .black);
    try std.testing.expect(!surface.isUniform(.{ .red = 17, .green = 31, .blue = 47, .alpha = 63 }));
}

test "read-only row slices preserve sparse transparent pixels" {
    var surface = try Surface.init(std.testing.allocator, 65, 2);
    defer surface.deinit();
    const tile = try surface.writableTile(1);
    tile[3] = .{ .red = 91, .alpha = 255 };
    const sparse = surface.readRowSlice(0, 1, 4, 3);
    try std.testing.expectEqual(Color.transparent, sparse[0]);
    const populated = surface.readRowSlice(1, 0, 2, 3);
    try std.testing.expectEqual(Color.transparent, populated[0]);
    try std.testing.expectEqual(Color{ .red = 91, .alpha = 255 }, populated[1]);
    try std.testing.expectEqual(Color.transparent, populated[2]);
}

test "known changed pixel writes preserve copy on write" {
    var original = try Surface.init(std.testing.allocator, 8, 8);
    defer original.deinit();
    try original.set(2, 3, .white);
    var snapshot = try original.clone();
    defer snapshot.deinit();
    try original.setChanged(2, 3, .black);
    try std.testing.expect(original.get(2, 3).eql(.black));
    try std.testing.expect(snapshot.get(2, 3).eql(.white));
    try original.setChanged(-1, 3, .white);
    try std.testing.expectEqual(1, original.allocatedTiles());
}

test "alpha bytes preserve sparse selection coverage and transparent tiles" {
    var surface = try Surface.init(std.testing.allocator, 35, 34);
    defer surface.deinit();
    try surface.set(0, 0, .{ .alpha = 17 });
    try surface.set(32, 33, .{ .alpha = 231 });
    const bytes = try surface.alphaBytes(std.testing.allocator);
    defer std.testing.allocator.free(bytes);
    try std.testing.expectEqual(@as(usize, 35 * 34), bytes.len);
    try std.testing.expectEqual(@as(u8, 17), bytes[0]);
    try std.testing.expectEqual(@as(u8, 0), bytes[34]);
    try std.testing.expectEqual(@as(u8, 231), bytes[33 * 35 + 32]);
}

test "sparse window crosses tile edges and clears uncovered pixels" {
    var source = try Surface.init(std.testing.allocator, 66, 34);
    defer source.deinit();
    try source.set(30, 30, .black);
    try source.set(31, 31, .white);
    try source.set(64, 33, .{ .red = 88, .alpha = 0 });
    var result = try Surface.init(std.testing.allocator, 36, 4);
    defer result.deinit();
    try result.set(35, 3, .white);
    try result.copyWindow(source, 31, 31);
    try std.testing.expect(result.get(0, 0).eql(.white));
    try std.testing.expectEqual(@as(u8, 88), result.get(33, 2).red);
    try std.testing.expect(result.get(35, 3).eql(.transparent));
    try result.copyWindow(source, 66, 0);
    try std.testing.expectEqual(0, result.allocatedTiles());
}
