const std = @import("std");
const Surface = @import("surface.zig").Surface;
const validateDimensions = @import("surface.zig").validateDimensions;
const Color = @import("color.zig").Color;
const Allocator = std.mem.Allocator;

const magic = "DDS ";
const ddsd_depth = 0x00800000;
const ddsd_linear_size = 0x00080000;
const ddpf_four_cc = 0x4;
const ddpf_rgb = 0x40;
const dds_caps2_cube_map = 0x00000200;
const dds_caps2_volume = 0x00200000;

pub fn isDds(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, magic);
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Surface {
    if (!isDds(bytes) or bytes.len < 128) return error.InvalidDds;
    if (read32(bytes, 4) != 124 or read32(bytes, 76) != 32) return error.InvalidDds;
    const flags = read32(bytes, 8);
    const height = read32(bytes, 12);
    const width = read32(bytes, 16);
    const depth = read32(bytes, 24);
    const pixel_flags = read32(bytes, 80);
    const four_cc = bytes[84..88];
    const bits = read32(bytes, 88);
    const caps2 = read32(bytes, 112);
    if ((flags & ddsd_depth != 0 and depth > 1) or (caps2 & (dds_caps2_cube_map | dds_caps2_volume) != 0)) return error.UnsupportedDds;
    try validateDimensions(width, height);

    if (pixel_flags & ddpf_four_cc != 0) {
        if (depth > 1) return error.UnsupportedDds;
        const block_bytes: usize = if (std.mem.eql(u8, four_cc, "DXT1")) 8 else if (std.mem.eql(u8, four_cc, "DXT3") or std.mem.eql(u8, four_cc, "DXT5")) 16 else return error.UnsupportedDds;
        const block_columns = (@as(usize, width) + 3) / 4;
        const block_rows = (@as(usize, height) + 3) / 4;
        const data_size = std.math.mul(usize, block_columns * block_rows, block_bytes) catch return error.InvalidDds;
        if (bytes.len - 128 < data_size) return error.TruncatedDds;
        var result = try Surface.init(allocator, width, height);
        errdefer result.deinit();
        var offset: usize = 128;
        for (0..block_rows) |block_y| for (0..block_columns) |block_x| {
            const block = bytes[offset..][0..block_bytes];
            offset += block_bytes;
            try decodeBlock(&result, block, block_x * 4, block_y * 4, four_cc);
        };
        return result;
    }

    if (pixel_flags & ddpf_rgb == 0 or (bits != 24 and bits != 32)) return error.UnsupportedDds;
    const bytes_per_pixel: usize = @intCast(bits / 8);
    const row_bytes = std.math.mul(usize, @as(usize, width), bytes_per_pixel) catch return error.InvalidDds;
    const pitch = if (flags & 0x8 != 0) read32(bytes, 20) else @as(u32, @intCast(row_bytes));
    if (@as(usize, pitch) < row_bytes) return error.InvalidDds;
    const data_size = std.math.mul(usize, @as(usize, pitch), @as(usize, height)) catch return error.InvalidDds;
    if (bytes.len - 128 < data_size) return error.TruncatedDds;
    const red_mask = read32(bytes, 92);
    const green_mask = read32(bytes, 96);
    const blue_mask = read32(bytes, 100);
    const alpha_mask = read32(bytes, 104);
    if (red_mask == 0 or green_mask == 0 or blue_mask == 0) return error.UnsupportedDds;
    var result = try Surface.init(allocator, width, height);
    errdefer result.deinit();
    for (0..@as(usize, height)) |y| for (0..@as(usize, width)) |x| {
        const pixel_offset = 128 + y * @as(usize, pitch) + x * bytes_per_pixel;
        var packed_pixel: u32 = 0;
        for (0..bytes_per_pixel) |byte_index| packed_pixel |= @as(u32, bytes[pixel_offset + byte_index]) << @intCast(byte_index * 8);
        try result.set(@intCast(x), @intCast(y), Color.rgba(extract(packed_pixel, red_mask, 0), extract(packed_pixel, green_mask, 0), extract(packed_pixel, blue_mask, 0), extract(packed_pixel, alpha_mask, 255)));
    };
    return result;
}

fn read32(bytes: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, bytes[offset..][0..4], .little);
}

/// Writes an uncompressed 32-bit BGRA 2D DDS texture.
pub fn encode(allocator: Allocator, source: Surface) ![]u8 {
    try validateDimensions(source.width, source.height);
    const pitch = std.math.mul(usize, @as(usize, source.width), 4) catch return error.InvalidDds;
    const data_size = std.math.mul(usize, pitch, @as(usize, source.height)) catch return error.InvalidDds;
    const total = std.math.add(usize, 128, data_size) catch return error.InvalidDds;
    const bytes = try allocator.alloc(u8, total);
    errdefer allocator.free(bytes);
    @memset(bytes, 0);
    @memcpy(bytes[0..4], magic);
    std.mem.writeInt(u32, bytes[4..8], 124, .little);
    std.mem.writeInt(u32, bytes[8..12], 0x1 | 0x2 | 0x4 | ddsd_linear_size, .little);
    std.mem.writeInt(u32, bytes[12..16], source.height, .little);
    std.mem.writeInt(u32, bytes[16..20], source.width, .little);
    std.mem.writeInt(u32, bytes[20..24], @intCast(pitch), .little);
    std.mem.writeInt(u32, bytes[76..80], 32, .little);
    std.mem.writeInt(u32, bytes[80..84], ddpf_rgb | 0x1, .little);
    std.mem.writeInt(u32, bytes[88..92], 32, .little);
    std.mem.writeInt(u32, bytes[92..96], 0x00ff0000, .little);
    std.mem.writeInt(u32, bytes[96..100], 0x0000ff00, .little);
    std.mem.writeInt(u32, bytes[100..104], 0x000000ff, .little);
    std.mem.writeInt(u32, bytes[104..108], 0xff000000, .little);
    std.mem.writeInt(u32, bytes[108..112], 0x1000, .little);
    for (0..@as(usize, source.height)) |y| for (0..@as(usize, source.width)) |x| {
        const pixel = source.get(@intCast(x), @intCast(y));
        const offset = 128 + y * pitch + x * 4;
        bytes[offset] = pixel.blue;
        bytes[offset + 1] = pixel.green;
        bytes[offset + 2] = pixel.red;
        bytes[offset + 3] = pixel.alpha;
    };
    return bytes;
}

fn extract(pixel: u32, mask: u32, fallback: u8) u8 {
    if (mask == 0) return fallback;
    const shift: u5 = @intCast(@ctz(mask));
    const value = (pixel & mask) >> shift;
    const maximum = mask >> shift;
    const max_value: u64 = maximum;
    return @intCast((@as(u64, value) * 255 + max_value / 2) / max_value);
}

fn expand565(value: u16) Color {
    const red: u8 = @truncate((value >> 11) & 31);
    const green: u8 = @truncate((value >> 5) & 63);
    const blue: u8 = @truncate(value & 31);
    return Color.rgba((red << 3) | (red >> 2), (green << 2) | (green >> 4), (blue << 3) | (blue >> 2), 255);
}

fn decodeBlock(surface: *Surface, block: []const u8, origin_x: usize, origin_y: usize, format: []const u8) !void {
    var colors: [4]Color = undefined;
    const color_offset: usize = if (std.mem.eql(u8, format, "DXT1")) 0 else 8;
    const first = std.mem.readInt(u16, block[color_offset..][0..2], .little);
    const second = std.mem.readInt(u16, block[color_offset + 2 ..][0..2], .little);
    colors[0] = expand565(first);
    colors[1] = expand565(second);
    if (first > second or !std.mem.eql(u8, format, "DXT1")) {
        colors[2] = interpolate(colors[0], colors[1], 2, 1, 3);
        colors[3] = interpolate(colors[0], colors[1], 1, 2, 3);
    } else {
        colors[2] = interpolate(colors[0], colors[1], 1, 1, 2);
        colors[3] = .transparent;
    }
    const selectors = read32(block, color_offset + 4);
    var alpha_values: [16]u8 = @splat(255);
    if (std.mem.eql(u8, format, "DXT3")) {
        for (0..16) |index| {
            const packed_nibbles = block[index / 2];
            const nibble: u8 = if (index & 1 == 0) packed_nibbles & 0x0f else packed_nibbles >> 4;
            alpha_values[index] = nibble * 17;
        }
    } else if (std.mem.eql(u8, format, "DXT5")) {
        var alpha_palette: [8]u8 = undefined;
        alpha_palette[0] = block[0];
        alpha_palette[1] = block[1];
        if (alpha_palette[0] > alpha_palette[1]) {
            for (2..8) |index| alpha_palette[index] = @intCast(((@as(u16, 8 - @as(u16, @intCast(index))) * @as(u16, block[0])) + (@as(u16, @intCast(index)) - 1) * @as(u16, block[1])) / 7);
        } else {
            for (2..6) |index| alpha_palette[index] = @intCast(((@as(u16, 6 - @as(u16, @intCast(index))) * @as(u16, block[0])) + (@as(u16, @intCast(index)) - 1) * @as(u16, block[1])) / 5);
            alpha_palette[6] = 0;
            alpha_palette[7] = 255;
        }
        var alpha_selectors: u64 = 0;
        for (0..6) |index| alpha_selectors |= @as(u64, block[2 + index]) << @intCast(index * 8);
        for (0..16) |index| alpha_values[index] = alpha_palette[@intCast((alpha_selectors >> @intCast(index * 3)) & 7)];
    }
    for (0..16) |index| {
        const x = origin_x + index % 4;
        const y = origin_y + index / 4;
        if (x >= @as(usize, surface.width) or y >= @as(usize, surface.height)) continue;
        var color = colors[@intCast((selectors >> @intCast(index * 2)) & 3)];
        if (!std.mem.eql(u8, format, "DXT1") or color.alpha != 0) color.alpha = alpha_values[index];
        try surface.set(@intCast(x), @intCast(y), color);
    }
}

fn interpolate(a: Color, b: Color, a_weight: u16, b_weight: u16, divisor: u16) Color {
    return Color.rgba(@intCast((@as(u16, a.red) * a_weight + @as(u16, b.red) * b_weight) / divisor), @intCast((@as(u16, a.green) * a_weight + @as(u16, b.green) * b_weight) / divisor), @intCast((@as(u16, a.blue) * a_weight + @as(u16, b.blue) * b_weight) / divisor), 255);
}

test "DDS decodes masked BGRA and DXT1 edge blocks" {
    var bgra: [132]u8 = @splat(0);
    @memcpy(bgra[0..4], magic);
    std.mem.writeInt(u32, bgra[4..8], 124, .little);
    std.mem.writeInt(u32, bgra[8..12], 0x100f, .little);
    std.mem.writeInt(u32, bgra[12..16], 1, .little);
    std.mem.writeInt(u32, bgra[16..20], 1, .little);
    std.mem.writeInt(u32, bgra[20..24], 4, .little);
    std.mem.writeInt(u32, bgra[76..80], 32, .little);
    std.mem.writeInt(u32, bgra[80..84], ddpf_rgb, .little);
    std.mem.writeInt(u32, bgra[88..92], 32, .little);
    std.mem.writeInt(u32, bgra[92..96], 0x00ff0000, .little);
    std.mem.writeInt(u32, bgra[96..100], 0x0000ff00, .little);
    std.mem.writeInt(u32, bgra[100..104], 0x000000ff, .little);
    std.mem.writeInt(u32, bgra[104..108], 0xff000000, .little);
    try std.testing.expectError(error.TruncatedDds, decode(std.testing.allocator, bgra[0..128]));
    bgra[128..132].* = .{ 30, 20, 10, 40 };
    var decoded = try decode(std.testing.allocator, &bgra);
    defer decoded.deinit();
    try std.testing.expect(decoded.get(0, 0).eql(Color.rgba(10, 20, 30, 40)));

    var dxt1: [136]u8 = @splat(0);
    @memcpy(dxt1[0..4], magic);
    std.mem.writeInt(u32, dxt1[4..8], 124, .little);
    std.mem.writeInt(u32, dxt1[8..12], ddsd_linear_size, .little);
    std.mem.writeInt(u32, dxt1[12..16], 1, .little);
    std.mem.writeInt(u32, dxt1[16..20], 1, .little);
    std.mem.writeInt(u32, dxt1[24..28], 0, .little);
    std.mem.writeInt(u32, dxt1[76..80], 32, .little);
    std.mem.writeInt(u32, dxt1[80..84], ddpf_four_cc, .little);
    @memcpy(dxt1[84..88], "DXT1");
    std.mem.writeInt(u16, dxt1[128..130], 0xf800, .little);
    std.mem.writeInt(u16, dxt1[130..132], 0x07e0, .little);
    var compressed = try decode(std.testing.allocator, &dxt1);
    defer compressed.deinit();
    try std.testing.expect(compressed.get(0, 0).eql(Color.rgba(255, 0, 0, 255)));

    var dxt3: [144]u8 = @splat(0);
    @memcpy(dxt3[0..128], dxt1[0..128]);
    @memcpy(dxt3[84..88], "DXT3");
    @memset(dxt3[128..136], 0xff);
    std.mem.writeInt(u16, dxt3[136..138], 0xf800, .little);
    std.mem.writeInt(u16, dxt3[138..140], 0x07e0, .little);
    var explicit_alpha = try decode(std.testing.allocator, &dxt3);
    defer explicit_alpha.deinit();
    try std.testing.expect(explicit_alpha.get(0, 0).eql(Color.rgba(255, 0, 0, 255)));

    var dxt5: [144]u8 = @splat(0);
    @memcpy(dxt5[0..128], dxt1[0..128]);
    @memcpy(dxt5[84..88], "DXT5");
    dxt5[128] = 255;
    dxt5[129] = 0;
    std.mem.writeInt(u16, dxt5[136..138], 0xf800, .little);
    std.mem.writeInt(u16, dxt5[138..140], 0x07e0, .little);
    var interpolated_alpha = try decode(std.testing.allocator, &dxt5);
    defer interpolated_alpha.deinit();
    try std.testing.expect(interpolated_alpha.get(0, 0).eql(Color.rgba(255, 0, 0, 255)));
}

test "DDS rejects truncated and unsupported headers" {
    try std.testing.expectError(error.InvalidDds, decode(std.testing.allocator, "DDS "));
    var bytes: [128]u8 = @splat(0);
    @memcpy(bytes[0..4], magic);
    try std.testing.expectError(error.InvalidDds, decode(std.testing.allocator, &bytes));
}

test "DDS encodes 32-bit BGRA and round trips through the decoder" {
    var image = try Surface.init(std.testing.allocator, 3, 2);
    defer image.deinit();
    try image.set(0, 0, Color.rgba(10, 20, 30, 40));
    try image.set(2, 1, Color.rgba(200, 150, 100, 255));
    const bytes = try encode(std.testing.allocator, image);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(isDds(bytes));
    try std.testing.expectEqual(@as(usize, 128 + 3 * 2 * 4), bytes.len);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expect(decoded.get(0, 0).eql(image.get(0, 0)));
    try std.testing.expect(decoded.get(2, 1).eql(image.get(2, 1)));
    try std.testing.expect(decoded.get(1, 0).eql(Color.transparent));
}
