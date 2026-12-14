const std = @import("std");
const surface = @import("surface.zig");
const Surface = surface.Surface;
const Color = @import("color.zig").Color;
const Allocator = std.mem.Allocator;
const Pixel = @Vector(4, u8);
const opaque_black: Pixel = .{ 0, 0, 0, 255 };
const literal_count = 256;
const distance_count = 40;
const cache_start = literal_count + 24;
const max_alphabet = cache_start + (1 << 11);
const length_order = [_]u8{ 17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 };

pub fn isWebp(bytes: []const u8) bool {
    return bytes.len >= 12 and std.mem.startsWith(u8, bytes, "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP");
}

const Reader = struct {
    bytes: []const u8,
    buffer: u32 = 0,
    available: u5 = 0,

    fn bits(self: *Reader, count: u5) !u32 {
        while (self.available < count) {
            if (self.bytes.len == 0) return error.TruncatedWebp;
            self.buffer |= @as(u32, self.bytes[0]) << self.available;
            self.bytes = self.bytes[1..];
            self.available += 8;
        }
        const value = self.buffer & ((@as(u32, 1) << count) - 1);
        self.buffer >>= count;
        self.available -= count;
        return value;
    }
};

const Huffman = struct {
    offset: usize,
    counts: [16]u16,
    single: ?u16 = null,

    fn init(allocator: Allocator, lengths: []const u8, symbols: *std.ArrayList(u16)) !Huffman {
        var tree: Huffman = .{ .offset = symbols.items.len, .counts = @splat(0) };
        for (lengths) |length| tree.counts[length] += 1;
        const count = lengths.len - tree.counts[0];
        tree.counts[0] = 0;
        if (count == 1) {
            tree.single = @intCast(std.mem.findNone(u8, lengths, &.{0}).?);
            return tree;
        }
        var remaining: i32 = 1;
        var offsets: [16]usize = @splat(tree.offset);
        for (1..16) |length| {
            remaining = 2 * remaining - tree.counts[length];
            if (remaining < 0) return error.InvalidWebpHuffman;
            offsets[length] = offsets[length - 1] + tree.counts[length - 1];
        }
        if (remaining != 0) return error.InvalidWebpHuffman;
        try symbols.resize(allocator, tree.offset + count);
        for (lengths, 0..) |length, symbol| {
            if (length == 0) continue;
            symbols.items[offsets[length]] = @intCast(symbol);
            offsets[length] += 1;
        }
        return tree;
    }

    fn read(self: Huffman, reader: *Reader, symbols: []const u16) !u16 {
        if (self.single) |symbol| return symbol;
        var first: u32 = 0;
        var index = self.offset;
        var code: u32 = 0;
        for (self.counts[1..]) |count| {
            code = (code << 1) | try reader.bits(1);
            if (code < first + count) return symbols[index + code - first];
            index += count;
            first = (first + count) << 1;
        }
        return error.InvalidWebpHuffman;
    }
};

fn readTree(allocator: Allocator, reader: *Reader, alphabet: usize, symbols: *std.ArrayList(u16)) !Huffman {
    var lengths: [max_alphabet]u8 = @splat(0);
    if (try reader.bits(1) != 0) {
        const two = try reader.bits(1) != 0;
        const wide = try reader.bits(1) != 0;
        const first = try reader.bits(if (wide) 8 else 1);
        if (first >= alphabet) return error.InvalidWebpHuffman;
        lengths[first] = 1;
        if (two) {
            const second = try reader.bits(8);
            if (second >= alphabet) return error.InvalidWebpHuffman;
            lengths[second] = 1;
        }
    } else {
        var code_lengths: [19]u8 = @splat(0);
        const count = 4 + try reader.bits(4);
        for (length_order[0..count]) |index| code_lengths[index] = @intCast(try reader.bits(3));
        var storage: [19]u16 = undefined;
        var length_symbols: std.ArrayList(u16) = .initBuffer(&storage);
        const code = try Huffman.init(Allocator.failing, &code_lengths, &length_symbols);
        var tokens = alphabet;
        if (try reader.bits(1) != 0) {
            const width: u5 = @intCast(2 + 2 * try reader.bits(3));
            tokens = 2 + try reader.bits(width);
            if (tokens > alphabet) return error.InvalidWebpHuffman;
        }
        var position: usize = 0;
        var previous: u8 = 8;
        while (position < alphabet and tokens > 0) : (tokens -= 1) {
            const length = try code.read(reader, length_symbols.items);
            if (length < 16) {
                lengths[position] = @intCast(length);
                if (length != 0) previous = @intCast(length);
                position += 1;
            } else {
                const repeat = switch (length) {
                    16 => 3 + try reader.bits(2),
                    17 => 3 + try reader.bits(3),
                    18 => 11 + try reader.bits(7),
                    else => unreachable,
                };
                if (repeat > alphabet - position) return error.InvalidWebpHuffman;
                if (length == 16) @memset(lengths[position..][0..repeat], previous);
                position += repeat;
            }
        }
    }
    return Huffman.init(allocator, lengths[0..alphabet], symbols);
}

const distance_plane = [_][2]i8{
    .{ 0, 1 },  .{ 1, 0 },  .{ 1, 1 },  .{ -1, 1 }, .{ 0, 2 },  .{ 2, 0 },  .{ 1, 2 },  .{ -1, 2 },
    .{ 2, 1 },  .{ -2, 1 }, .{ 2, 2 },  .{ -2, 2 }, .{ 0, 3 },  .{ 3, 0 },  .{ 1, 3 },  .{ -1, 3 },
    .{ 3, 1 },  .{ -3, 1 }, .{ 2, 3 },  .{ -2, 3 }, .{ 3, 2 },  .{ -3, 2 }, .{ 0, 4 },  .{ 4, 0 },
    .{ 1, 4 },  .{ -1, 4 }, .{ 4, 1 },  .{ -4, 1 }, .{ 3, 3 },  .{ -3, 3 }, .{ 2, 4 },  .{ -2, 4 },
    .{ 4, 2 },  .{ -4, 2 }, .{ 0, 5 },  .{ 3, 4 },  .{ -3, 4 }, .{ 4, 3 },  .{ -4, 3 }, .{ 5, 0 },
    .{ 1, 5 },  .{ -1, 5 }, .{ 5, 1 },  .{ -5, 1 }, .{ 2, 5 },  .{ -2, 5 }, .{ 5, 2 },  .{ -5, 2 },
    .{ 4, 4 },  .{ -4, 4 }, .{ 3, 5 },  .{ -3, 5 }, .{ 5, 3 },  .{ -5, 3 }, .{ 0, 6 },  .{ 6, 0 },
    .{ 1, 6 },  .{ -1, 6 }, .{ 6, 1 },  .{ -6, 1 }, .{ 2, 6 },  .{ -2, 6 }, .{ 6, 2 },  .{ -6, 2 },
    .{ 4, 5 },  .{ -4, 5 }, .{ 5, 4 },  .{ -5, 4 }, .{ 3, 6 },  .{ -3, 6 }, .{ 6, 3 },  .{ -6, 3 },
    .{ 0, 7 },  .{ 7, 0 },  .{ 1, 7 },  .{ -1, 7 }, .{ 5, 5 },  .{ -5, 5 }, .{ 7, 1 },  .{ -7, 1 },
    .{ 4, 6 },  .{ -4, 6 }, .{ 6, 4 },  .{ -6, 4 }, .{ 2, 7 },  .{ -2, 7 }, .{ 7, 2 },  .{ -7, 2 },
    .{ 3, 7 },  .{ -3, 7 }, .{ 7, 3 },  .{ -7, 3 }, .{ 5, 6 },  .{ -5, 6 }, .{ 6, 5 },  .{ -6, 5 },
    .{ 8, 0 },  .{ 4, 7 },  .{ -4, 7 }, .{ 7, 4 },  .{ -7, 4 }, .{ 8, 1 },  .{ 8, 2 },  .{ 6, 6 },
    .{ -6, 6 }, .{ 8, 3 },  .{ 5, 7 },  .{ -5, 7 }, .{ 7, 5 },  .{ -7, 5 }, .{ 8, 4 },  .{ 6, 7 },
    .{ -6, 7 }, .{ 7, 6 },  .{ -7, 6 }, .{ 8, 5 },  .{ 7, 7 },  .{ -7, 7 }, .{ 8, 6 },  .{ 8, 7 },
};

fn readPrefix(reader: *Reader, code: u16) !u32 {
    if (code < 4) return code + 1;
    const bits: u5 = @intCast((code - 2) / 2);
    return (@as(u32, 2 + (code & 1)) << bits) + 1 + try reader.bits(bits);
}

fn pixelDistance(code: u32, width: u32) usize {
    if (code > distance_plane.len) return code - distance_plane.len;
    const offset = distance_plane[code - 1];
    return @intCast(@max(1, @as(i32, @intCast(width)) * offset[1] + offset[0]));
}

fn subsample(size: u32, shift: u5) u32 {
    return ((size - 1) >> shift) + 1;
}

fn groupIndex(pixel: Pixel) u16 {
    return (@as(u16, pixel[0]) << 8) | pixel[1];
}

fn cacheInsert(cache: []Pixel, cache_bits: u5, pixel: Pixel) void {
    if (cache.len == 0) return;
    const argb = (@as(u32, pixel[3]) << 24) | (@as(u32, pixel[0]) << 16) | (@as(u32, pixel[1]) << 8) | pixel[2];
    cache[(argb *% 0x1e35a7bd) >> @as(u5, @intCast(32 - @as(u6, cache_bits)))] = pixel;
}

const DecodeError = Allocator.Error || error{ TruncatedWebp, InvalidWebpHuffman, InvalidWebp };

fn readImage(allocator: Allocator, reader: *Reader, width: u32, height: u32, main: bool) DecodeError![]Pixel {
    var cache_bits: u5 = 0;
    if (try reader.bits(1) != 0) {
        cache_bits = @intCast(try reader.bits(4));
        if (cache_bits == 0 or cache_bits > 11) return error.InvalidWebp;
    }
    var cache_storage: [1 << 11]Pixel = undefined;
    const cache = cache_storage[0..if (cache_bits == 0) 0 else @as(usize, 1) << cache_bits];
    @memset(cache, @splat(0));

    var group_bits: u5 = 0;
    var group_width: usize = 0;
    var group_count: usize = 1;
    const group_image = if (main and try reader.bits(1) != 0) image: {
        group_bits = @intCast(2 + try reader.bits(3));
        group_width = subsample(width, group_bits);
        const image = try readImage(allocator, reader, @intCast(group_width), subsample(height, group_bits), false);
        for (image) |pixel| group_count = @max(group_count, @as(usize, groupIndex(pixel)) + 1);
        break :image image;
    } else null;
    defer if (group_image) |image| allocator.free(image);

    var group_map: ?[]i32 = null;
    defer if (group_map) |mapping| allocator.free(mapping);
    var used_groups: usize = 1;
    if (group_image) |image| {
        const mapping = try allocator.alloc(i32, group_count);
        group_map = mapping;
        @memset(mapping, -1);
        used_groups = 0;
        for (image) |pixel| {
            const index = groupIndex(pixel);
            if (mapping[index] == -1) {
                mapping[index] = @intCast(used_groups);
                used_groups += 1;
            }
        }
    }

    const groups = try allocator.alloc([5]Huffman, used_groups);
    defer allocator.free(groups);
    var symbols: std.ArrayList(u16) = .empty;
    defer symbols.deinit(allocator);
    const alphabets = [_]usize{ cache_start + cache.len, literal_count, literal_count, literal_count, distance_count };
    for (0..group_count) |index| {
        const destination = if (group_map) |mapping| mapping[index] else 0;
        const previous_len = symbols.items.len;
        for (alphabets, 0..) |alphabet, channel| {
            const tree = try readTree(allocator, reader, alphabet, &symbols);
            if (destination >= 0) groups[@intCast(destination)][channel] = tree;
        }
        if (destination < 0) symbols.items.len = previous_len;
    }

    const pixels = try allocator.alloc(Pixel, @as(usize, width) * height);
    errdefer allocator.free(pixels);
    var position: usize = 0;
    while (position < pixels.len) {
        const trees = if (group_image) |image| trees: {
            const group_column = (position % width) >> group_bits;
            const group_row = (position / width) >> group_bits;
            const index = groupIndex(image[group_row * group_width + group_column]);
            break :trees &groups[@intCast(group_map.?[index])];
        } else &groups[0];
        const green = try trees[0].read(reader, symbols.items);
        if (green >= literal_count and green < cache_start) {
            const count = try readPrefix(reader, green - literal_count);
            const distance = pixelDistance(try readPrefix(reader, try trees[4].read(reader, symbols.items)), width);
            if (distance > position or count > pixels.len - position) return error.InvalidWebp;
            const end = position + count;
            while (position < end) : (position += 1) {
                const pixel = pixels[position - distance];
                pixels[position] = pixel;
                cacheInsert(cache, cache_bits, pixel);
            }
        } else {
            const pixel: Pixel = if (green < literal_count) .{
                @intCast(try trees[1].read(reader, symbols.items)),
                @intCast(green),
                @intCast(try trees[2].read(reader, symbols.items)),
                @intCast(try trees[3].read(reader, symbols.items)),
            } else cache[green - cache_start];
            pixels[position] = pixel;
            cacheInsert(cache, cache_bits, pixel);
            position += 1;
        }
    }
    return pixels;
}

const Transform = struct {
    kind: enum(u2) { predictor, color, subtract_green, palette },
    width: u32,
    shift: u5 = 0,
    data: []const Pixel = &.{},
};

fn average(first: Pixel, second: Pixel) Pixel {
    return @intCast((@as(@Vector(4, u16), first) + @as(@Vector(4, u16), second)) >> @splat(1));
}

fn predict(mode: u8, left: Pixel, top: Pixel, top_left: Pixel, top_right: Pixel) !Pixel {
    const Signed = @Vector(4, i16);
    return switch (mode) {
        0 => opaque_black,
        1 => left,
        2 => top,
        3 => top_right,
        4 => top_left,
        5 => average(average(left, top_right), top),
        6 => average(left, top_left),
        7 => average(left, top),
        8 => average(top_left, top),
        9 => average(top, top_right),
        10 => average(average(left, top_left), average(top, top_right)),
        11 => if (@reduce(.Add, @abs(@as(Signed, top) - @as(Signed, top_left))) <
            @reduce(.Add, @abs(@as(Signed, left) - @as(Signed, top_left)))) left else top,
        12 => @intCast(@min(@max(@as(Signed, left) + @as(Signed, top) - @as(Signed, top_left), @as(Signed, @splat(0))), @as(Signed, @splat(255)))),
        13 => half: {
            const middle: Signed = average(left, top);
            break :half @intCast(@min(@max(middle + @divTrunc(middle - @as(Signed, top_left), @as(Signed, @splat(2))), @as(Signed, @splat(0))), @as(Signed, @splat(255))));
        },
        else => error.InvalidWebp,
    };
}

fn colorDelta(factor: u8, channel: u8) u8 {
    const signed_factor: i8 = @bitCast(factor);
    const signed_channel: i8 = @bitCast(channel);
    return @bitCast(@as(i8, @truncate((@as(i16, signed_factor) * signed_channel) >> 5)));
}

fn inverse(transform: Transform, pixels: []Pixel) !void {
    const width = transform.width;
    const block_width = subsample(width, transform.shift);
    switch (transform.kind) {
        .subtract_green => for (pixels) |*pixel| {
            pixel[0] +%= pixel[1];
            pixel[2] +%= pixel[1];
        },
        .color => for (pixels, 0..) |*pixel, index| {
            const block = ((index / width) >> transform.shift) * block_width + ((index % width) >> transform.shift);
            const factor = transform.data[block];
            pixel[0] +%= colorDelta(factor[2], pixel[1]);
            pixel[2] +%= colorDelta(factor[1], pixel[1]) +% colorDelta(factor[0], pixel[0]);
        },
        .predictor => {
            pixels[0] +%= opaque_black;
            for (pixels[1..width], 1..) |*pixel, index| pixel.* +%= pixels[index - 1];
            for (pixels[width..], width..) |*pixel, index| {
                const column = index % width;
                if (column == 0) {
                    pixel.* +%= pixels[index - width];
                    continue;
                }
                const block = ((index / width) >> transform.shift) * block_width + (column >> transform.shift);
                pixel.* +%= try predict(transform.data[block][1] & 15, pixels[index - 1], pixels[index - width], pixels[index - width - 1], pixels[index - width + 1]);
            }
        },
        .palette => unreachable,
    }
}

fn decodeLossless(allocator: Allocator, data: []const u8, canvas: ?[2]u32) !Surface {
    var reader: Reader = .{ .bytes = data };
    if (try reader.bits(8) != 0x2f) return error.InvalidWebp;
    const width = 1 + try reader.bits(14);
    const height = 1 + try reader.bits(14);
    if (canvas) |dimensions| if (dimensions[0] != width or dimensions[1] != height) return error.InvalidWebp;
    try surface.validateDimensions(width, height);
    _ = try reader.bits(1);
    if (try reader.bits(3) != 0) return error.InvalidWebp;

    var transform_storage: [4]Transform = undefined;
    var transforms: std.ArrayList(Transform) = .initBuffer(&transform_storage);
    defer for (transforms.items) |transform| allocator.free(transform.data);
    var seen: u4 = 0;
    var coded_width = width;
    while (try reader.bits(1) != 0) {
        const kind: u2 = @intCast(try reader.bits(2));
        const flag = @as(u4, 1) << kind;
        if (seen & flag != 0) return error.InvalidWebp;
        seen |= flag;
        var transform: Transform = .{ .kind = @fromBackingInt(@intCast(kind)), .width = coded_width };
        switch (transform.kind) {
            .predictor, .color => {
                transform.shift = @intCast(2 + try reader.bits(3));
                transform.data = try readImage(allocator, &reader, subsample(coded_width, transform.shift), subsample(height, transform.shift), false);
            },
            .subtract_green => {},
            .palette => {
                const count = 1 + try reader.bits(8);
                const palette = try readImage(allocator, &reader, count, 1, false);
                for (palette[1..], 1..) |*entry, index| entry.* +%= palette[index - 1];
                transform.data = palette;
                transform.shift = if (count <= 2) 3 else if (count <= 4) 2 else if (count <= 16) 1 else 0;
                coded_width = subsample(coded_width, transform.shift);
            },
        }
        transforms.appendAssumeCapacity(transform);
    }

    var pixels = try readImage(allocator, &reader, coded_width, height, true);
    defer allocator.free(pixels);
    while (transforms.pop()) |transform| {
        defer allocator.free(transform.data);
        if (transform.kind != .palette) {
            try inverse(transform, pixels);
            continue;
        }
        const expanded = try allocator.alloc(Pixel, @as(usize, transform.width) * height);
        const bits_per_index = @as(u8, 8) >> @as(u3, @intCast(transform.shift));
        const mask = (@as(u16, 1) << @as(u4, @intCast(bits_per_index))) - 1;
        const pixels_per_index = @as(usize, 1) << transform.shift;
        for (expanded, 0..) |*pixel, index| {
            const column = index % transform.width;
            const row = index / transform.width;
            const packed_pixel = pixels[row * coded_width + column / pixels_per_index][1];
            const shift: u3 = @intCast((column % pixels_per_index) * bits_per_index);
            const entry = (packed_pixel >> shift) & mask;
            pixel.* = if (entry < transform.data.len) transform.data[entry] else @splat(0);
        }
        allocator.free(pixels);
        pixels = expanded;
        coded_width = transform.width;
    }

    var result = try Surface.init(allocator, width, height);
    errdefer result.deinit();
    for (pixels, 0..) |pixel, index| {
        try result.set(@intCast(index % width), @intCast(index / width), Color.rgba(pixel[0], pixel[1], pixel[2], pixel[3]));
    }
    return result;
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Surface {
    if (!isWebp(bytes)) return error.InvalidWebp;
    const size = std.mem.readInt(u32, bytes[4..8], .little);
    if (size > bytes.len - 8) return error.TruncatedWebp;
    if (size < 4 or size & 1 != 0) return error.InvalidWebp;
    var remaining = bytes[12..][0 .. size - 4];
    var canvas: ?[2]u32 = null;
    var lossless: ?[]const u8 = null;
    while (remaining.len > 0) {
        if (remaining.len < 8) return error.TruncatedWebp;
        const tag = remaining[0..4];
        const length = std.mem.readInt(u32, remaining[4..8], .little);
        remaining = remaining[8..];
        if (length > remaining.len or length & 1 > remaining.len - length) return error.TruncatedWebp;
        const chunk = remaining[0..length];
        remaining = remaining[length..][length & 1 ..];
        if (std.mem.eql(u8, tag, "VP8X")) {
            if (canvas != null or lossless != null or chunk.len != 10) return error.InvalidWebp;
            if (chunk[0] & 0x02 != 0) return error.UnsupportedWebpAnimation;
            canvas = .{ 1 + @as(u32, std.mem.readInt(u24, chunk[4..7], .little)), 1 + @as(u32, std.mem.readInt(u24, chunk[7..10], .little)) };
        } else if (std.mem.eql(u8, tag, "VP8L")) {
            if (lossless != null) return error.InvalidWebp;
            lossless = chunk;
        } else if (std.mem.eql(u8, tag, "VP8 ")) {
            return error.UnsupportedWebpLossy;
        } else if (std.mem.eql(u8, tag, "ANIM") or std.mem.eql(u8, tag, "ANMF")) {
            return error.UnsupportedWebpAnimation;
        }
    }
    return decodeLossless(allocator, lossless orelse return error.InvalidWebp, canvas);
}

const Writer = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    buffer: u32 = 0,
    pending: u5 = 0,

    fn bits(self: *Writer, value: u32, count: u5) !void {
        self.buffer |= value << self.pending;
        self.pending += count;
        while (self.pending >= 8) : (self.pending -= 8) {
            try self.bytes.append(self.allocator, @truncate(self.buffer));
            self.buffer >>= 8;
        }
    }
};

const EncodeTree = struct {
    lengths: [cache_start]u8 = @splat(0),
    codes: [cache_start]u16 = undefined,

    fn build(self: *EncodeTree, writer: *Writer, frequencies: []const u32) !void {
        var used: [cache_start]u16 = undefined;
        var count: usize = 0;
        for (frequencies, 0..) |frequency, symbol| {
            if (frequency == 0) continue;
            used[count] = @intCast(symbol);
            count += 1;
        }
        if (count == 1 and used[0] < literal_count) {
            try writeSingle(writer, @intCast(used[0]));
            return;
        }
        std.mem.sortUnstable(u16, used[0..count], frequencies, struct {
            fn before(weights: []const u32, first: u16, second: u16) bool {
                if (weights[first] == weights[second]) return first < second;
                return weights[first] > weights[second];
            }
        }.before);
        const short: u4 = @intCast(std.math.log2_int(usize, count));
        const short_count = (@as(usize, 2) << short) - count;
        for (used[0..count], 0..) |symbol, index| self.lengths[symbol] = @as(u8, short) + @intFromBool(index >= short_count);

        var codes: [16]u16 = @splat(0);
        var counts: [16]u16 = @splat(0);
        for (used[0..count]) |symbol| counts[self.lengths[symbol]] += 1;
        for (1..16) |length| codes[length] = (codes[length - 1] + counts[length - 1]) << 1;
        for (self.lengths[0..frequencies.len], 0..) |length, symbol| {
            if (length == 0) continue;
            self.codes[symbol] = @bitReverse(codes[length]) >> @as(u4, @intCast(16 - length));
            codes[length] += 1;
        }

        const long = @as(u8, short) + 1;
        const order_count = std.mem.findScalar(u8, &length_order, long).? + 1;
        try writer.bits(0, 1);
        try writer.bits(@intCast(order_count - 4), 4);
        for (length_order[0..order_count]) |length| {
            try writer.bits(if (length == 0 or length == 18 or length == short or length == long) 2 else 0, 3);
        }
        try writer.bits(0, 1);
        var symbol: usize = 0;
        while (symbol < frequencies.len) {
            const length = self.lengths[symbol];
            if (length == 0) {
                var zeros: u32 = 1;
                while (zeros < 138 and symbol + zeros < frequencies.len and self.lengths[symbol + zeros] == 0) zeros += 1;
                if (zeros >= 11) {
                    try writer.bits(3, 2);
                    try writer.bits(zeros - 11, 7);
                    symbol += zeros;
                    continue;
                }
            }
            try writer.bits(if (length == 0) 0 else if (length == short) 2 else 1, 2);
            symbol += 1;
        }
    }

    fn write(self: *const EncodeTree, writer: *Writer, symbol: u16) !void {
        const length = self.lengths[symbol];
        if (length != 0) try writer.bits(self.codes[symbol], @intCast(length));
    }
};

fn writeSingle(writer: *Writer, symbol: u8) !void {
    try writer.bits(1, 1);
    try writer.bits(0, 1);
    try writer.bits(@intFromBool(symbol > 1), 1);
    try writer.bits(symbol, if (symbol > 1) 8 else 1);
}

const Run = struct {
    value: Color,
    extra: u32,
};

const Runs = struct {
    source: Surface,
    index: usize = 0,

    fn next(self: *Runs) ?Run {
        const end = @as(usize, self.source.width) * self.source.height;
        if (self.index == end) return null;
        const start = self.index;
        const color = self.pixel(start);
        self.index += 1;
        const limit = @min(end, start + 4097);
        while (self.index < limit and self.pixel(self.index).eql(color)) self.index += 1;
        return .{ .value = color, .extra = @intCast(self.index - start - 1) };
    }

    fn pixel(self: Runs, position: usize) Color {
        return self.source.get(@intCast(position % self.source.width), @intCast(position / self.source.width));
    }
};

const Prefix = struct {
    code: u16,
    extra: u32 = 0,
    bits: u5 = 0,

    fn fromLength(length: u32) Prefix {
        if (length <= 4) return .{ .code = @intCast(length - 1) };
        const value = length - 1;
        const high = std.math.log2_int(u32, value);
        const bits = high - 1;
        return .{
            .code = @as(u16, high) * 2 + @as(u16, @intCast((value >> bits) & 1)),
            .extra = value & ((@as(u32, 1) << bits) - 1),
            .bits = bits,
        };
    }
};

pub fn encode(allocator: Allocator, source: Surface) ![]u8 {
    if (source.width > 16384 or source.height > 16384) return error.InvalidDimensions;
    var green: [cache_start]u32 = @splat(0);
    var red: [literal_count]u32 = @splat(0);
    var blue: [literal_count]u32 = @splat(0);
    var alpha: [literal_count]u32 = @splat(0);
    var has_alpha = false;
    var runs: Runs = .{ .source = source };
    while (runs.next()) |run| {
        green[run.value.green] += 1;
        red[run.value.red] += 1;
        blue[run.value.blue] += 1;
        alpha[run.value.alpha] += 1;
        has_alpha = has_alpha or run.value.alpha != 255;
        if (run.extra > 0) green[literal_count + Prefix.fromLength(run.extra).code] += 1;
    }

    var writer: Writer = .{ .allocator = allocator };
    defer writer.bytes.deinit(allocator);
    try writer.bytes.appendSlice(allocator, "RIFF\x00\x00\x00\x00WEBPVP8L\x00\x00\x00\x00");
    try writer.bits(0x2f, 8);
    try writer.bits(source.width - 1, 14);
    try writer.bits(source.height - 1, 14);
    try writer.bits(@intFromBool(has_alpha), 1);
    try writer.bits(0, 6);
    var trees: [4]EncodeTree = @splat(.{});
    for (&trees, [_][]const u32{ &green, &red, &blue, &alpha }) |*tree, frequencies| try tree.build(&writer, frequencies);
    try writeSingle(&writer, 1);
    runs.index = 0;
    while (runs.next()) |run| {
        try trees[0].write(&writer, run.value.green);
        try trees[1].write(&writer, run.value.red);
        try trees[2].write(&writer, run.value.blue);
        try trees[3].write(&writer, run.value.alpha);
        if (run.extra > 0) {
            const prefix = Prefix.fromLength(run.extra);
            try trees[0].write(&writer, literal_count + prefix.code);
            try writer.bits(prefix.extra, prefix.bits);
        }
    }
    if (writer.pending != 0) try writer.bits(0, 8 - writer.pending);
    const chunk_length = writer.bytes.items.len - 20;
    if (chunk_length & 1 != 0) try writer.bytes.append(allocator, 0);
    std.mem.writeInt(u32, writer.bytes.items[4..8], @intCast(writer.bytes.items.len - 8), .little);
    std.mem.writeInt(u32, writer.bytes.items[16..20], @intCast(chunk_length), .little);
    return writer.bytes.toOwnedSlice(allocator);
}

test "decodes lossless WebP palette and gradients from Pillow/libwebp" {
    const allocator = std.testing.allocator;
    const palette_hex = "5249464640000000574542505650384c340000002f048000101720164ceeb1e4af1787902049f8ffb162d2847df62f6435014982cf7b5eb88f1cc8042c739b14ea2923a2ffd18c0b";
    var palette_bytes: [palette_hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&palette_bytes, palette_hex);
    var palette = try decode(allocator, &palette_bytes);
    defer palette.deinit();
    try std.testing.expectEqual(@as(u32, 5), palette.width);
    try std.testing.expectEqual(@as(u32, 3), palette.height);
    const colors = [_]Color{ Color.rgba(255, 9, 8, 255), Color.rgba(10, 50, 200, 128), Color.rgba(5, 7, 9, 0) };
    for (0..15) |index| try std.testing.expectEqual(colors[index % 3], palette.get(@intCast(index % 5), @intCast(index / 5)));

    const gradient_hex = "524946463e000000574542505650384c320000002f1e800410b98ce87f0c14b28d001dc2f9f3fe0631f0fd9f0006fd83908070c0ffcdaa34077320264d43ec14270070b13f0b";
    var gradient_bytes: [gradient_hex.len / 2]u8 = undefined;
    _ = try std.fmt.hexToBytes(&gradient_bytes, gradient_hex);
    var gradient = try decode(allocator, &gradient_bytes);
    defer gradient.deinit();
    try std.testing.expectEqual(@as(u32, 31), gradient.width);
    try std.testing.expectEqual(@as(u32, 19), gradient.height);
    for (0..19) |row| for (0..31) |column| {
        const expected = Color.rgba(@intCast(column * 7), @intCast(row * 13), @truncate(column * 7 + row * 13), @truncate(column * 9 + row * 11));
        try std.testing.expectEqual(expected, gradient.get(@intCast(column), @intCast(row)));
    };
    try std.testing.expectError(error.TruncatedWebp, decode(allocator, gradient_bytes[0 .. gradient_bytes.len - 1]));
}

test "lossless WebP round trips long runs and all channel values" {
    const allocator = std.testing.allocator;
    var source = try Surface.init(allocator, 257, 20);
    defer source.deinit();
    for (0..256) |index| try source.set(@intCast(index), 0, Color.rgba(@intCast(index), @truncate(index * 37), @intCast(255 - index), @intCast(index)));
    const encoded = try encode(allocator, source);
    defer allocator.free(encoded);
    try std.testing.expect(encoded.len < 2048);
    var result = try decode(allocator, encoded);
    defer result.deinit();
    for (0..source.height) |row| for (0..source.width) |column| {
        const horizontal: i32 = @intCast(column);
        const vertical: i32 = @intCast(row);
        try std.testing.expectEqual(source.get(horizontal, vertical), result.get(horizontal, vertical));
    };
}
