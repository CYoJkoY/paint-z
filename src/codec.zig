const std = @import("std");
const Surface = @import("surface.zig").Surface;
const Color = @import("color.zig").Color;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const signature = "\x89PNG\r\n\x1a\n";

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
    var raw: Writer.Allocating = .init(allocator);
    defer raw.deinit();
    for (0..source.height) |row| {
        try raw.writer.writeByte(0);
        for (0..source.width) |column| {
            const value = source.get(@intCast(column), @intCast(row));
            try raw.writer.writeAll(&.{ value.red, value.green, value.blue, value.alpha });
        }
    }
    var compressed: Writer.Allocating = .init(allocator);
    defer compressed.deinit();
    try compressed.writer.writeAll(&.{ 0x78, 0x01 });
    const bytes = raw.written();
    var offset: usize = 0;
    while (offset < bytes.len) {
        const length: u16 = @intCast(@min(65535, bytes.len - offset));
        try compressed.writer.writeByte(if (offset + length == bytes.len) 1 else 0);
        try compressed.writer.writeInt(u16, length, .little);
        try compressed.writer.writeInt(u16, ~length, .little);
        try compressed.writer.writeAll(bytes[offset..][0..length]);
        offset += length;
    }
    var adler: std.hash.Adler32 = .{};
    adler.update(bytes);
    try compressed.writer.writeInt(u32, adler.adler, .big);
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
            if (data[8] != 8 or (data[9] != 6 and data[9] != 2) or data[10] != 0 or data[11] != 0 or data[12] != 0) return error.UnsupportedPng;
            channels = if (data[9] == 6) 4 else 3;
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            if (ended_data) return error.InvalidPng;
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
    const stride = @as(usize, width) * channels;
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
            const left = if (index >= channels) scan[index - channels] else 0;
            const above = if (previous) |prior| prior[index] else 0;
            const corner = if (previous != null and index >= channels) previous.?[index - channels] else 0;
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
            const pixel = scan[column * channels ..][0..channels];
            try result.set(@intCast(column), @intCast(row), Color.rgba(pixel[0], pixel[1], pixel[2], if (channels == 4) pixel[3] else 255));
        }
    }
    return result;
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
