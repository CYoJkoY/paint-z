const std = @import("std");
const Surface = @import("surface.zig").Surface;
const tile_side = @import("surface.zig").tile_side;
const Color = @import("color.zig").Color;
const jpeg = @import("jpeg.zig");
const gif = @import("gif.zig");
const webp = @import("webp.zig");
const dds = @import("dds.zig");
const tiff = @import("tiff.zig");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const signature = "\x89PNG\r\n\x1a\n";

const magnitude: [256]u8 = blk: {
    var table: [256]u8 = undefined;
    for (&table, 0..) |*value, residual| value.* = @intCast(if (residual > 127) 256 - residual else residual);
    break :blk table;
};

fn chunk(writer: *Writer, kind: *const [4]u8, bytes: []const u8) !void {
    try writer.writeInt(u32, @intCast(bytes.len), .big);
    try writer.writeAll(kind);
    try writer.writeAll(bytes);
    var checksum: std.hash.Crc32 = .init();
    checksum.update(kind);
    checksum.update(bytes);
    try writer.writeInt(u32, checksum.final(), .big);
}

pub fn encodePng(allocator: Allocator, source: Surface) ![]u8 {
    const row_bytes = @as(usize, source.width) * 4;
    const pixels = try allocator.alloc(u8, row_bytes * source.height);
    defer allocator.free(pixels);
    @memset(pixels, 0);
    for (source.tiles, 0..) |tile, index| {
        const present = tile orelse continue;
        const left = (index % source.columns) * tile_side;
        const top = (index / source.columns) * tile_side;
        const width = @min(tile_side, @as(usize, source.width) - left);
        const height = @min(tile_side, @as(usize, source.height) - top);
        for (0..height) |row| for (0..width) |column| {
            const value = present.pixels[row * tile_side + column];
            pixels[((top + row) * source.width + left + column) * 4 ..][0..4].* = .{ value.red, value.green, value.blue, value.alpha };
        };
    }
    const previous_row = try allocator.alloc(u8, row_bytes);
    defer allocator.free(previous_row);
    @memset(previous_row, 0);
    const current_row = try allocator.alloc(u8, row_bytes);
    defer allocator.free(current_row);
    const best_row = try allocator.alloc(u8, row_bytes);
    defer allocator.free(best_row);
    const stride = row_bytes + 1;
    const raw = try allocator.alloc(u8, stride * source.height);
    defer allocator.free(raw);
    for (0..source.height) |row| {
        @memcpy(current_row, pixels[row * row_bytes ..][0..row_bytes]);
        const best_filter = bestFilter(current_row, previous_row);
        raw[row * stride] = best_filter;
        filterRow(best_filter, current_row, previous_row, raw[row * stride + 1 ..][0..row_bytes]);
        @memcpy(previous_row, current_row);
    }
    var compressed: Writer.Allocating = try .initCapacity(allocator, 4096);
    defer compressed.deinit();
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var compressor = try std.compress.flate.Compress.init(&compressed.writer, &window, .zlib, .default);
    try compressor.writer.writeAll(raw);
    try compressor.finish();
    var output: Writer.Allocating = .init(allocator);
    defer output.deinit();
    try output.writer.writeAll(signature);
    var header: [13]u8 = @splat(0);
    std.mem.writeInt(u32, header[0..4], source.width, .big);
    std.mem.writeInt(u32, header[4..8], source.height, .big);
    header[8] = 8;
    header[9] = 6;
    try chunk(&output.writer, "IHDR", &header);
    try chunk(&output.writer, "IDAT", compressed.written());
    try chunk(&output.writer, "IEND", &.{});
    return output.toOwnedSlice();
}

fn filterRow(filter: u8, row: []const u8, previous: []const u8, out: []u8) void {
    out[0] = row[0] -% switch (filter) {
        2 => previous[0],
        3 => previous[0] / 2,
        4 => paeth(0, previous[0], 0),
        else => 0,
    };
    for (1..4) |index| out[index] = row[index] -% switch (filter) {
        0, 1 => 0,
        2 => previous[index],
        3 => previous[index] / 2,
        4 => paeth(0, previous[index], 0),
        else => unreachable,
    };
    switch (filter) {
        0 => @memcpy(out, row),
        1 => for (4..row.len) |index| {
            out[index] = row[index] -% row[index - 4];
        },
        2 => for (4..row.len) |index| {
            out[index] = row[index] -% previous[index];
        },
        3 => for (4..row.len) |index| {
            out[index] = row[index] -% @as(u8, @intCast((@as(u16, row[index - 4]) + previous[index]) / 2));
        },
        4 => for (4..row.len) |index| {
            out[index] = row[index] -% paeth(row[index - 4], previous[index], previous[index - 4]);
        },
        else => unreachable,
    }
}

fn bestFilter(row: []const u8, previous: []const u8) u8 {
    var best: u8 = 0;
    var best_score: u64 = 0;
    for (row) |current| best_score += magnitude[current];

    for (1..5) |filter| {
        var score: u64 = 0;
        for (row, 0..) |current, index| {
            const left: u8 = if (index >= 4) row[index - 4] else 0;
            const above: u8 = previous[index];
            const corner: u8 = if (index >= 4) previous[index - 4] else 0;
            const prediction: u8 = switch (filter) {
                1 => left,
                2 => above,
                3 => @intCast((@as(u16, left) + above) / 2),
                4 => paeth(left, above, corner),
                else => unreachable,
            };
            score += magnitude[current -% prediction];
            if (score >= best_score) break;
        }
        if (score < best_score) {
            best = @intCast(filter);
            best_score = score;
        }
    }
    return best;
}

fn paeth(left: u8, above: u8, upper_left: u8) u8 {
    const prediction = @as(i32, left) + above - upper_left;
    const distance_left = @abs(prediction - left);
    const distance_above = @abs(prediction - above);
    const distance_corner = @abs(prediction - upper_left);
    if (distance_left <= distance_above and distance_left <= distance_corner) return left;
    return if (distance_above <= distance_corner) above else upper_left;
}

pub fn decodePng(allocator: Allocator, bytes: []const u8) !Surface {
    if (bytes.len > 300 * 1024 * 1024) return error.ImageTooLarge;
    if (!std.mem.startsWith(u8, bytes, signature)) return error.InvalidPng;
    var offset: usize = signature.len;
    var width: u32 = 0;
    var height: u32 = 0;
    var channels: usize = 0;
    var depth: u8 = 8;
    var color_type: u8 = 6;
    var palette: [256]Color = @splat(.transparent);
    var palette_length: usize = 0;
    var transparent: ?[3]u16 = null;
    var saw_transparency = false;
    var saw_data = false;
    var ended_data = false;
    var saw_end = false;
    var compressed: std.ArrayList(u8) = .empty;
    defer compressed.deinit(allocator);
    while (offset < bytes.len) {
        if (bytes.len - offset < 12) return error.TruncatedPng;
        const length = std.mem.readInt(u32, bytes[offset..][0..4], .big);
        if (length > bytes.len - offset - 12) return error.TruncatedPng;
        const kind = bytes[offset + 4 ..][0..4];
        const data = bytes[offset + 8 ..][0..length];
        const expected = std.mem.readInt(u32, bytes[offset + 8 + length ..][0..4], .big);
        var checksum: std.hash.Crc32 = .init();
        checksum.update(kind);
        checksum.update(data);
        if (checksum.final() != expected) return error.PngChecksumMismatch;
        if (width == 0 and !std.mem.eql(u8, kind, "IHDR")) return error.InvalidPng;
        if (std.mem.eql(u8, kind, "IHDR")) {
            if (width != 0 or length != 13) return error.InvalidPng;
            width = std.mem.readInt(u32, data[0..4], .big);
            height = std.mem.readInt(u32, data[4..8], .big);
            try @import("surface.zig").validateDimensions(width, height);
            depth = data[8];
            color_type = data[9];
            if (data[10] != 0 or data[11] != 0 or data[12] != 0) return error.UnsupportedPng;
            channels = switch (color_type) {
                0, 3 => 1,
                2 => 3,
                4 => 2,
                6 => 4,
                else => return error.UnsupportedPng,
            };
            if (!(depth == 8 or (depth == 16 and color_type != 3) or ((depth == 1 or depth == 2 or depth == 4) and (color_type == 0 or color_type == 3)))) return error.UnsupportedPng;
        } else if (std.mem.eql(u8, kind, "PLTE")) {
            if (saw_data or palette_length != 0 or length == 0 or length % 3 != 0 or length > 768 or color_type == 0 or color_type == 4) return error.InvalidPng;
            palette_length = length / 3;
            if (color_type == 3 and palette_length > (@as(usize, 1) << @intCast(depth))) return error.InvalidPng;
            for (0..palette_length) |index| palette[index] = Color.rgba(data[index * 3], data[index * 3 + 1], data[index * 3 + 2], 255);
        } else if (std.mem.eql(u8, kind, "tRNS")) {
            if (saw_data or saw_transparency) return error.InvalidPng;
            saw_transparency = true;
            switch (color_type) {
                0 => {
                    if (length != 2) return error.InvalidPng;
                    transparent = .{ std.mem.readInt(u16, data[0..2], .big), 0, 0 };
                },
                2 => {
                    if (length != 6) return error.InvalidPng;
                    transparent = .{ std.mem.readInt(u16, data[0..2], .big), std.mem.readInt(u16, data[2..4], .big), std.mem.readInt(u16, data[4..6], .big) };
                },
                3 => {
                    if (palette_length == 0 or length == 0 or length > palette_length) return error.InvalidPng;
                    for (data, 0..) |alpha, index| palette[index].alpha = alpha;
                },
                else => return error.InvalidPng,
            }
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            if (ended_data or (color_type == 3 and palette_length == 0)) return error.InvalidPng;
            saw_data = true;
            try compressed.appendSlice(allocator, data);
        } else if (std.mem.eql(u8, kind, "IEND")) {
            if (!saw_data or length != 0) return error.InvalidPng;
            saw_end = true;
            offset += 12;
            break;
        } else {
            if (saw_data) ended_data = true;
            if (kind[0] & 0x20 == 0) return error.UnsupportedPng;
        }
        offset += 12 + @as(usize, length);
    }
    if (!saw_end or offset != bytes.len) return error.InvalidPng;
    const stride = (@as(usize, width) * channels * depth + 7) / 8;
    const filter_bytes = @max(1, (channels * depth + 7) / 8);
    const raw = try allocator.alloc(u8, (stride + 1) * height);
    defer allocator.free(raw);
    var input: std.Io.Reader = .fixed(compressed.items);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decompress: std.compress.flate.Decompress = .init(&input, .zlib, &window);
    decompress.reader.readSliceAll(raw) catch return error.InvalidPngData;
    var extra: [1]u8 = undefined;
    const extra_count = decompress.reader.readSliceShort(&extra) catch return error.InvalidPngData;
    if (extra_count != 0 or decompress.err != null or input.seek != compressed.items.len) return error.InvalidPngData;
    var result = try Surface.init(allocator, width, height);
    errdefer result.deinit();
    for (0..height) |row| {
        const filter = raw[row * (stride + 1)];
        if (filter > 4) return error.InvalidPngFilter;
        const scan = raw[row * (stride + 1) + 1 ..][0..stride];
        const previous = if (row > 0) raw[(row - 1) * (stride + 1) + 1 ..][0..stride] else null;
        for (scan, 0..) |*byte, index| {
            const left = if (index >= filter_bytes) scan[index - filter_bytes] else 0;
            const above = if (previous) |prior| prior[index] else 0;
            const corner = if (previous != null and index >= filter_bytes) previous.?[index - filter_bytes] else 0;
            byte.* +%= switch (filter) {
                0 => @as(u8, 0),
                1 => left,
                2 => above,
                3 => @as(u8, @intCast((@as(u16, left) + above) / 2)),
                4 => paeth(left, above, corner),
                else => unreachable,
            };
        }
        for (0..width) |column| {
            var sample: [4]u16 = @splat(0);
            for (0..channels) |channel_index| sample[channel_index] = pngSample(scan, column * channels + channel_index, depth);
            var pixel: Color = switch (color_type) {
                0, 4 => Color.rgba(pngByte(sample[0], depth), pngByte(sample[0], depth), pngByte(sample[0], depth), if (color_type == 4) pngByte(sample[1], depth) else 255),
                2, 6 => Color.rgba(pngByte(sample[0], depth), pngByte(sample[1], depth), pngByte(sample[2], depth), if (color_type == 6) pngByte(sample[3], depth) else 255),
                3 => if (sample[0] < palette_length) palette[sample[0]] else return error.InvalidPngData,
                else => unreachable,
            };
            if (transparent) |key| {
                if ((color_type == 0 and sample[0] == key[0]) or (color_type == 2 and sample[0] == key[0] and sample[1] == key[1] and sample[2] == key[2])) pixel.alpha = 0;
            }
            try result.set(@intCast(column), @intCast(row), pixel);
        }
    }
    return result;
}

fn pngSample(scan: []const u8, index: usize, depth: u8) u16 {
    if (depth == 16) return std.mem.readInt(u16, scan[index * 2 ..][0..2], .big);
    if (depth == 8) return scan[index];
    const bit_offset = index * depth;
    const shift: u3 = @intCast(8 - depth - bit_offset % 8);
    return (scan[bit_offset / 8] >> shift) & ((@as(u16, 1) << @intCast(depth)) - 1);
}

fn pngByte(sample: u16, depth: u8) u8 {
    if (depth == 16) return @intCast(sample >> 8);
    return @intCast(@as(u32, sample) * 255 / ((@as(u32, 1) << @intCast(depth)) - 1));
}

pub fn encodePpm(allocator: Allocator, source: Surface) ![]u8 {
    var output: Writer.Allocating = .init(allocator);
    defer output.deinit();
    try output.writer.print("P6\n{d} {d}\n255\n", .{ source.width, source.height });
    for (0..source.height) |row| for (0..source.width) |column| {
        const value = @import("blend.zig").composite(.white, source.get(@intCast(column), @intCast(row)), .normal, 255);
        try output.writer.writeAll(&.{ value.red, value.green, value.blue });
    };
    return output.toOwnedSlice();
}

pub fn decodePpm(allocator: Allocator, bytes: []const u8) !Surface {
    var cursor: usize = 0;
    const token = struct {
        fn next(data: []const u8, position: *usize) ?[]const u8 {
            while (position.* < data.len) {
                if (data[position.*] == '#') {
                    while (position.* < data.len and data[position.*] != '\n') position.* += 1;
                } else if (data[position.*] == ' ' or data[position.*] == '\t' or data[position.*] == '\r' or data[position.*] == '\n') {
                    position.* += 1;
                } else break;
            }
            const start = position.*;
            while (position.* < data.len and data[position.*] != ' ' and data[position.*] != '\t' and data[position.*] != '\r' and data[position.*] != '\n') position.* += 1;
            return if (start == position.*) null else data[start..position.*];
        }
    }.next;
    const magic = token(bytes, &cursor) orelse return error.InvalidPpm;
    const ascii = std.mem.eql(u8, magic, "P3");
    if (!ascii and !std.mem.eql(u8, magic, "P6")) return error.InvalidPpm;
    const width = std.fmt.parseInt(u32, token(bytes, &cursor) orelse return error.InvalidPpm, 10) catch return error.InvalidPpm;
    const height = std.fmt.parseInt(u32, token(bytes, &cursor) orelse return error.InvalidPpm, 10) catch return error.InvalidPpm;
    try @import("surface.zig").validateDimensions(width, height);
    if (!std.mem.eql(u8, token(bytes, &cursor) orelse return error.InvalidPpm, "255")) return error.UnsupportedPpm;
    if (!ascii) {
        if (cursor >= bytes.len or !std.ascii.isWhitespace(bytes[cursor])) return error.InvalidPpm;
        if (bytes[cursor] == '\r' and cursor + 1 < bytes.len and bytes[cursor + 1] == '\n') cursor += 1;
        cursor += 1;
        if (bytes.len - cursor != @as(usize, width) * height * 3) return error.InvalidPpm;
    }
    var result = try Surface.init(allocator, width, height);
    errdefer result.deinit();
    for (0..@as(usize, height)) |row| for (0..@as(usize, @intCast(width))) |column| {
        var channels: [3]u8 = undefined;
        for (&channels) |*channel| channel.* = if (ascii) std.fmt.parseInt(u8, token(bytes, &cursor) orelse return error.InvalidPpm, 10) catch return error.InvalidPpm else value: {
            if (cursor >= bytes.len) return error.InvalidPpm;
            defer cursor += 1;
            break :value bytes[cursor];
        };
        try result.set(@intCast(column), @intCast(row), Color.rgba(channels[0], channels[1], channels[2], 255));
    };
    return result;
}

pub fn encodeBmp(allocator: Allocator, source: Surface) ![]u8 {
    const stride = (@as(usize, source.width) * 4);
    const size = 122 + stride * source.height;
    const bytes = try allocator.alloc(u8, size);
    errdefer allocator.free(bytes);
    @memset(bytes, 0);
    bytes[0] = 'B';
    bytes[1] = 'M';
    std.mem.writeInt(u32, bytes[2..6], @intCast(size), .little);
    std.mem.writeInt(u32, bytes[10..14], 122, .little);
    std.mem.writeInt(u32, bytes[14..18], 108, .little);
    std.mem.writeInt(i32, bytes[18..22], @intCast(source.width), .little);
    std.mem.writeInt(i32, bytes[22..26], @intCast(source.height), .little);
    std.mem.writeInt(u16, bytes[26..28], 1, .little);
    std.mem.writeInt(u16, bytes[28..30], 32, .little);
    std.mem.writeInt(u32, bytes[30..34], 3, .little);
    std.mem.writeInt(u32, bytes[34..38], @intCast(stride * source.height), .little);
    std.mem.writeInt(u32, bytes[54..58], 0x00ff0000, .little);
    std.mem.writeInt(u32, bytes[58..62], 0x0000ff00, .little);
    std.mem.writeInt(u32, bytes[62..66], 0x000000ff, .little);
    std.mem.writeInt(u32, bytes[66..70], 0xff000000, .little);
    std.mem.writeInt(u32, bytes[70..74], 0x73524742, .little);
    for (0..source.height) |row| for (0..source.width) |column| {
        const value = source.get(@intCast(column), @intCast(row));
        bytes[122 + (source.height - 1 - row) * stride + column * 4 ..][0..4].* = .{ value.blue, value.green, value.red, value.alpha };
    };
    return bytes;
}

pub fn decodeBmp(allocator: Allocator, bytes: []const u8) !Surface {
    if (bytes.len < 54 or bytes[0] != 'B' or bytes[1] != 'M') return error.InvalidBmp;
    const offset = std.mem.readInt(u32, bytes[10..14], .little);
    const header = std.mem.readInt(u32, bytes[14..18], .little);
    if (header < 40 or header > bytes.len - 14 or offset < 14 + header or offset > bytes.len) return error.InvalidBmp;
    const width = std.mem.readInt(i32, bytes[18..22], .little);
    const signed_height = std.mem.readInt(i32, bytes[22..26], .little);
    const planes = std.mem.readInt(u16, bytes[26..28], .little);
    const bits = std.mem.readInt(u16, bytes[28..30], .little);
    const compression = std.mem.readInt(u32, bytes[30..34], .little);
    if (width <= 0 or signed_height == 0 or signed_height == std.math.minInt(i32) or planes != 1 or (bits != 24 and bits != 32) or (compression != 0 and compression != 3) or (compression == 3 and bits != 32)) return error.UnsupportedBmp;
    var has_alpha = false;
    if (compression == 3) {
        if (offset < 66 or bytes.len < 66) return error.InvalidBmp;
        if (std.mem.readInt(u32, bytes[54..58], .little) != 0x00ff0000 or std.mem.readInt(u32, bytes[58..62], .little) != 0x0000ff00 or std.mem.readInt(u32, bytes[62..66], .little) != 0x000000ff) return error.UnsupportedBmp;
        if (header >= 56 or (header == 40 and offset >= 70)) {
            const alpha_mask = std.mem.readInt(u32, bytes[66..70], .little);
            if (alpha_mask != 0 and alpha_mask != 0xff000000) return error.UnsupportedBmp;
            has_alpha = alpha_mask != 0;
        }
    }
    const height: u32 = @intCast(@abs(signed_height));
    try @import("surface.zig").validateDimensions(@intCast(width), height);
    const stride = (@as(usize, @intCast(width)) * bits + 31) / 32 * 4;
    if (offset + stride * height > bytes.len) return error.TruncatedBmp;
    var result = try Surface.init(allocator, @intCast(width), height);
    errdefer result.deinit();
    for (0..@as(usize, height)) |row| for (0..@as(usize, @intCast(width))) |column| {
        const source_row = if (signed_height > 0) height - 1 - row else row;
        const pixel = bytes[offset + source_row * stride + column * (bits / 8) ..];
        try result.set(@intCast(column), @intCast(row), Color.rgba(pixel[2], pixel[1], pixel[0], if (has_alpha) pixel[3] else 255));
    };
    return result;
}

pub fn encodeTga(allocator: Allocator, source: Surface) ![]u8 {
    const size = 18 + @as(usize, source.width) * source.height * 4;
    const bytes = try allocator.alloc(u8, size);
    errdefer allocator.free(bytes);
    @memset(bytes[0..18], 0);
    bytes[2] = 2;
    std.mem.writeInt(u16, bytes[12..14], @intCast(source.width), .little);
    std.mem.writeInt(u16, bytes[14..16], @intCast(source.height), .little);
    bytes[16] = 32;
    bytes[17] = 0x28;
    for (0..source.height) |row| for (0..source.width) |column| {
        const value = source.get(@intCast(column), @intCast(row));
        bytes[18 + row * source.width * 4 + column * 4 ..][0..4].* = .{ value.blue, value.green, value.red, value.alpha };
    };
    return bytes;
}

pub fn decodeTga(allocator: Allocator, bytes: []const u8) !Surface {
    if (bytes.len < 18) return error.InvalidTga;
    const kind = bytes[2];
    const width = std.mem.readInt(u16, bytes[12..14], .little);
    const height = std.mem.readInt(u16, bytes[14..16], .little);
    const bits = bytes[16];
    if (bytes[1] != 0 or (kind != 2 and kind != 10) or (bits != 24 and bits != 32) or bytes[17] & 0xc0 != 0) return error.UnsupportedTga;
    try @import("surface.zig").validateDimensions(width, height);
    var result = try Surface.init(allocator, width, height);
    errdefer result.deinit();
    var cursor: usize = 18 + bytes[0];
    const top_down = bytes[17] & 0x20 != 0;
    const stride = bits / 8;
    var row: usize = 0;
    var column: usize = 0;
    while (row < height) {
        var count: usize = 1;
        var run = false;
        if (kind == 10) {
            if (cursor >= bytes.len) return error.TruncatedTga;
            const header = bytes[cursor];
            cursor += 1;
            count = (header & 0x7f) + 1;
            run = header & 0x80 != 0;
        }
        if (count > (@as(usize, height) - row) * width - column) return error.InvalidTga;
        var pixel: [4]u8 = undefined;
        var has_pixel = false;
        while (count > 0) : (count -= 1) {
            if (!run or !has_pixel) {
                if (cursor + stride > bytes.len) return error.TruncatedTga;
                pixel = .{ bytes[cursor + 2], bytes[cursor + 1], bytes[cursor], if (stride == 4) bytes[cursor + 3] else 255 };
                cursor += stride;
                has_pixel = true;
            }
            try result.set(@intCast(if (bytes[17] & 0x10 != 0) width - 1 - column else column), @intCast(if (top_down) row else height - 1 - row), Color.rgba(pixel[0], pixel[1], pixel[2], pixel[3]));
            column += 1;
            if (column == width) {
                column = 0;
                row += 1;
                if (row == height) break;
            }
        }
    }
    return result;
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Surface {
    if (dds.isDds(bytes)) return dds.decode(allocator, bytes);
    if (webp.isWebp(bytes)) return webp.decode(allocator, bytes);
    if (tiff.isTiff(bytes)) return tiff.decode(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, signature)) return decodePng(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, "P6") or std.mem.startsWith(u8, bytes, "P3")) return decodePpm(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, "BM")) return decodeBmp(allocator, bytes);
    if (bytes.len >= 2 and bytes[0] == 0xff and bytes[1] == 0xd8) return jpeg.decode(allocator, bytes);
    if (gif.isGif(bytes)) return gif.decode(allocator, bytes);
    const text = if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) bytes[3..] else bytes;
    const trimmed = std.mem.trimStart(u8, text, " \t\r\n");
    if (trimmed.len >= 2 and trimmed[0] == '<' and (std.ascii.isAlphabetic(trimmed[1]) or trimmed[1] == '?' or trimmed[1] == '!')) {
        return error.UnsupportedXml;
    }
    return decodeTga(allocator, bytes);
}

pub fn encode(allocator: Allocator, source: Surface, format: Format) ![]u8 {
    return switch (format) {
        .png => encodePng(allocator, source),
        .ppm => encodePpm(allocator, source),
        .bmp => encodeBmp(allocator, source),
        .tga => encodeTga(allocator, source),
        .jpeg => jpeg.encode(allocator, source, 92),
        .gif => gif.encode(allocator, source),
        .webp => webp.encode(allocator, source),
        .dds => dds.encode(allocator, source),
        .tiff => tiff.encode(allocator, source),
    };
}

pub const Format = enum {
    png,
    ppm,
    bmp,
    tga,
    jpeg,
    gif,
    webp,
    dds,
    tiff,

    pub fn fromPath(path: []const u8) ?Format {
        const extension = std.fs.path.extension(path);
        if (std.ascii.eqlIgnoreCase(extension, ".png")) return .png;
        if (std.ascii.eqlIgnoreCase(extension, ".ppm")) return .ppm;
        if (std.ascii.eqlIgnoreCase(extension, ".bmp")) return .bmp;
        if (std.ascii.eqlIgnoreCase(extension, ".tga")) return .tga;
        if (std.ascii.eqlIgnoreCase(extension, ".jpg") or std.ascii.eqlIgnoreCase(extension, ".jpeg")) return .jpeg;
        if (std.ascii.eqlIgnoreCase(extension, ".gif")) return .gif;
        if (std.ascii.eqlIgnoreCase(extension, ".webp")) return .webp;
        if (std.ascii.eqlIgnoreCase(extension, ".dds")) return .dds;
        if (std.ascii.eqlIgnoreCase(extension, ".tiff") or std.ascii.eqlIgnoreCase(extension, ".tif")) return .tiff;
        return null;
    }
};

test "PNG round trip spans multiple deflate blocks, preserves straight alpha" {
    var image = try Surface.init(std.testing.allocator, 160, 110);
    defer image.deinit();
    try image.set(159, 109, Color.rgba(28, 91, 227, 0));
    try image.set(33, 32, Color.rgba(255, 128, 0, 91));
    const bytes = try encodePng(std.testing.allocator, image);
    defer std.testing.allocator.free(bytes);
    var decoded = try decodePng(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expect(decoded.get(159, 109).eql(image.get(159, 109)));
    try std.testing.expect(decoded.get(33, 32).eql(image.get(33, 32)));
    try std.testing.expectError(error.TruncatedPng, decodePng(std.testing.allocator, bytes[0 .. bytes.len - 2]));
    bytes[29] ^= 1;
    try std.testing.expectError(error.PngChecksumMismatch, decodePng(std.testing.allocator, bytes));
}

test "PNG round trip preserves sparse, partial-edge and full surfaces" {
    var sparse = try Surface.init(std.testing.allocator, 70, 40);
    defer sparse.deinit();
    try sparse.set(0, 0, Color.rgba(1, 2, 3, 255));
    try sparse.set(32, 32, Color.rgba(9, 8, 7, 64));
    try sparse.set(69, 39, Color.rgba(200, 150, 100, 128));
    const sparse_bytes = try encodePng(std.testing.allocator, sparse);
    defer std.testing.allocator.free(sparse_bytes);
    var sparse_decoded = try decodePng(std.testing.allocator, sparse_bytes);
    defer sparse_decoded.deinit();
    for (0..40) |row| for (0..70) |column| try std.testing.expect(sparse_decoded.get(@intCast(column), @intCast(row)).eql(sparse.get(@intCast(column), @intCast(row))));

    var full = try Surface.init(std.testing.allocator, 35, 34);
    defer full.deinit();
    try full.fill(Color.rgba(10, 20, 30, 40));
    try full.set(34, 33, .white);
    const full_bytes = try encodePng(std.testing.allocator, full);
    defer std.testing.allocator.free(full_bytes);
    var full_decoded = try decodePng(std.testing.allocator, full_bytes);
    defer full_decoded.deinit();
    for (0..34) |row| for (0..35) |column| try std.testing.expect(full_decoded.get(@intCast(column), @intCast(row)).eql(full.get(@intCast(column), @intCast(row))));
}

test "PNG row filter choice matches the per-filter reference scan" {
    var generator: std.Random.DefaultPrng = .init(7);
    var row: [97 * 4]u8 = undefined;
    var previous: [97 * 4]u8 = undefined;
    @memset(&row, 0);
    @memset(&previous, 0);
    try std.testing.expectEqual(@as(u8, 0), bestFilter(&row, &previous));
    for (0..20) |_| {
        generator.random().bytes(&row);
        generator.random().bytes(&previous);
        var reference: u8 = 0;
        var best: u64 = std.math.maxInt(u64);
        for ([_]u8{ 0, 1, 2, 3, 4 }) |filter| {
            var score: u64 = 0;
            for (row, 0..) |current, index| {
                const left: u8 = if (index >= 4) row[index - 4] else 0;
                const above: u8 = previous[index];
                const corner: u8 = if (index >= 4) previous[index - 4] else 0;
                const predicted: u8 = switch (filter) {
                    0 => 0,
                    1 => left,
                    2 => above,
                    3 => @intCast((@as(u16, left) + above) / 2),
                    else => paeth(left, above, corner),
                };
                const residual: u8 = current -% predicted;
                const signed: i16 = if (residual > 127) @as(i16, residual) - 256 else residual;
                score += @intCast(@abs(signed));
            }
            if (score < best) {
                reference = filter;
                best = score;
            }
        }
        try std.testing.expectEqual(reference, bestFilter(&row, &previous));
    }
}

test "PNG selected row filters match reference residuals" {
    var generator: std.Random.DefaultPrng = .init(17);
    var row: [97 * 4]u8 = undefined;
    var previous: [97 * 4]u8 = undefined;
    var actual: [97 * 4]u8 = undefined;
    var expected: [97 * 4]u8 = undefined;
    for (0..20) |_| {
        generator.random().bytes(&row);
        generator.random().bytes(&previous);
        for ([_]u8{ 0, 1, 2, 3, 4 }) |filter| {
            filterRow(filter, &row, &previous, &actual);
            for (row, 0..) |current, index| {
                const left: u8 = if (index >= 4) row[index - 4] else 0;
                const above: u8 = previous[index];
                const corner: u8 = if (index >= 4) previous[index - 4] else 0;
                const predicted: u8 = switch (filter) {
                    0 => 0,
                    1 => left,
                    2 => above,
                    3 => @intCast((@as(u16, left) + above) / 2),
                    else => paeth(left, above, corner),
                };
                expected[index] = current -% predicted;
            }
            try std.testing.expectEqualSlices(u8, &expected, &actual);
        }
    }
}

test "BMP, TGA and binary/ASCII PPM round trips" {
    var image = try Surface.init(std.testing.allocator, 7, 5);
    defer image.deinit();
    try image.set(0, 0, Color.rgba(255, 128, 3, 255));
    try image.set(6, 4, Color.rgba(1, 2, 3, 200));
    const bmp = try encodeBmp(std.testing.allocator, image);
    defer std.testing.allocator.free(bmp);
    var from_bmp = try decodeBmp(std.testing.allocator, bmp);
    defer from_bmp.deinit();
    try std.testing.expect(from_bmp.get(0, 0).eql(Color.rgba(255, 128, 3, 255)));
    const tga = try encodeTga(std.testing.allocator, image);
    defer std.testing.allocator.free(tga);
    var from_tga = try decode(std.testing.allocator, tga);
    defer from_tga.deinit();
    try std.testing.expect(from_tga.get(6, 4).eql(image.get(6, 4)));
    const ascii = "P3\n# a comment\n2 1\n255\n255 0 0 0 255 0\n";
    var from_ppm = try decodePpm(std.testing.allocator, ascii);
    defer from_ppm.deinit();
    try std.testing.expect(from_ppm.get(1, 0).eql(Color.rgba(0, 255, 0, 255)));
    const binary = try encodePpm(std.testing.allocator, image);
    defer std.testing.allocator.free(binary);
    var binary_back = try decodePpm(std.testing.allocator, binary);
    defer binary_back.deinit();
    try std.testing.expectEqual(7, binary_back.width);
}

test "JPEG round trips through the codec and reports unsupported variants" {
    var image = try Surface.init(std.testing.allocator, 9, 6);
    defer image.deinit();
    for (0..image.height) |row| for (0..image.width) |column| {
        try image.set(@intCast(column), @intCast(row), Color.rgba(@intCast(column * 28), @intCast(row * 42), @intCast(column * 4 + row * 6), 255));
    };
    const bytes = try encode(std.testing.allocator, image, .jpeg);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.startsWith(u8, bytes, &.{ 0xff, 0xd8 }));
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(9, decoded.width);
    try std.testing.expectEqual(6, decoded.height);
    const middle = decoded.get(4, 3);
    try std.testing.expectEqual(255, middle.alpha);
    try std.testing.expect(@abs(@as(i32, middle.red) - image.get(4, 3).red) <= 24);
    try std.testing.expectError(error.TruncatedJpeg, decode(std.testing.allocator, bytes[0 .. bytes.len - 40]));
    try std.testing.expectEqual(Format.jpeg, Format.fromPath("painting.JPG").?);
    try std.testing.expectEqual(Format.jpeg, Format.fromPath("painting.jpeg").?);
}

test "GIF round trips through the codec" {
    var image = try Surface.init(std.testing.allocator, 6, 3);
    defer image.deinit();
    try image.fill(Color.rgba(10, 20, 30, 255));
    try image.set(5, 2, Color.rgba(250, 120, 0, 255));
    const bytes = try encode(std.testing.allocator, image, .gif);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(gif.isGif(bytes));
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(6, decoded.width);
    try std.testing.expectEqual(3, decoded.height);
    try std.testing.expect(decoded.get(0, 0).eql(image.get(0, 0)));
    try std.testing.expect(decoded.get(5, 2).eql(image.get(5, 2)));
    try std.testing.expectEqual(Format.gif, Format.fromPath("painting.GIF").?);
}

test "codec signature dispatch decodes DDS textures" {
    var bytes: [132]u8 = @splat(0);
    @memcpy(bytes[0..4], "DDS ");
    std.mem.writeInt(u32, bytes[4..8], 124, .little);
    std.mem.writeInt(u32, bytes[8..12], 0x100f, .little);
    std.mem.writeInt(u32, bytes[12..16], 1, .little);
    std.mem.writeInt(u32, bytes[16..20], 1, .little);
    std.mem.writeInt(u32, bytes[20..24], 4, .little);
    std.mem.writeInt(u32, bytes[76..80], 32, .little);
    std.mem.writeInt(u32, bytes[80..84], 0x40, .little);
    std.mem.writeInt(u32, bytes[88..92], 32, .little);
    std.mem.writeInt(u32, bytes[92..96], 0x00ff0000, .little);
    std.mem.writeInt(u32, bytes[96..100], 0x0000ff00, .little);
    std.mem.writeInt(u32, bytes[100..104], 0x000000ff, .little);
    std.mem.writeInt(u32, bytes[104..108], 0xff000000, .little);
    bytes[128..132].* = .{ 30, 20, 10, 40 };
    var decoded = try decode(std.testing.allocator, &bytes);
    defer decoded.deinit();
    try std.testing.expect(decoded.get(0, 0).eql(Color.rgba(10, 20, 30, 40)));
}
