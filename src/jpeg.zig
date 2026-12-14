const std = @import("std");
const Surface = @import("surface.zig").Surface;
const Color = @import("color.zig").Color;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

const zigzag = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10,
    17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
};

const luminance_quantization = [64]u16{
    16, 11, 10, 16, 24,  40,  51,  61,
    12, 12, 14, 19, 26,  58,  60,  55,
    14, 13, 16, 24, 40,  57,  69,  56,
    14, 17, 22, 29, 51,  87,  80,  62,
    18, 22, 37, 56, 68,  109, 103, 77,
    24, 35, 55, 64, 81,  104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103, 99,
};

const chrominance_quantization = [64]u16{
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
};

const dc_luminance_bits = [16]u8{ 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0 };
const dc_luminance_values = [12]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };
const dc_chrominance_bits = [16]u8{ 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0 };
const dc_chrominance_values = [12]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 };
const ac_luminance_bits = [16]u8{ 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d };
const ac_luminance_values = [162]u8{
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2a, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7,
    0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3, 0xc4, 0xc5,
    0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
    0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
    0xf9, 0xfa,
};
const ac_chrominance_bits = [16]u8{ 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77 };
const ac_chrominance_values = [162]u8{
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0,
    0x15, 0x62, 0x72, 0xd1, 0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26,
    0x27, 0x28, 0x29, 0x2a, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
    0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
    0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
    0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3, 0xa4, 0xa5,
    0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
    0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
    0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8,
    0xf9, 0xfa,
};

const Huffman = struct {
    counts: [16]u8,
    symbols: []const u8,

    fn append(self: Huffman, writer: *Writer) !void {
        var total: usize = 0;
        for (self.counts) |count| total += count;
        if (total != self.symbols.len or total > 256) return error.InvalidJpeg;
        for (self.counts) |count| try writer.writeByte(count);
        try writer.writeAll(self.symbols);
    }
};

const BitWriter = struct {
    buffer: *std.ArrayList(u8),
    bits: u32 = 0,
    count: u5 = 0,

    fn write(self: *BitWriter, allocator: Allocator, code: u32, length: u5) !void {
        if (length == 0) return;
        self.bits = (self.bits << length) | (code & ((@as(u32, 1) << length) - 1));
        self.count += length;
        while (self.count >= 8) {
            self.count -= 8;
            const value: u8 = @truncate(self.bits >> self.count);
            try self.buffer.append(allocator, value);
            if (value == 0xff) try self.buffer.append(allocator, 0);
        }
        self.bits &= (@as(u32, 1) << self.count) - 1;
    }

    fn flush(self: *BitWriter, allocator: Allocator) !void {
        if (self.count != 0) try self.write(allocator, (@as(u32, 1) << (8 - @as(u5, @intCast(self.count)))) - 1, @intCast(8 - self.count));
        self.bits = 0;
        self.count = 0;
    }
};

const Code = struct { value: u16 = 0, length: u5 = 0 };

fn huffmanCodes(table: Huffman) ![256]Code {
    var codes: [256]Code = @splat(.{});
    var code: u32 = 0;
    var index: usize = 0;
    for (table.counts, 0..) |count, length| {
        for (0..count) |_| {
            if (index >= table.symbols.len) return error.InvalidJpeg;
            codes[table.symbols[index]] = .{ .value = @intCast(code), .length = @intCast(length + 1) };
            index += 1;
            code += 1;
        }
        code <<= 1;
    }
    if (index != table.symbols.len) return error.InvalidJpeg;
    return codes;
}

fn category(value: i32) u5 {
    const magnitude: u32 = @abs(value);
    return if (magnitude == 0) 0 else @intCast(32 - @clz(magnitude));
}

fn forwardDct(block: [64]f64) [64]f64 {
    var output: [64]f64 = @splat(0);
    for (0..8) |frequency_y| for (0..8) |frequency_x| {
        var sum: f64 = 0;
        for (0..8) |row| for (0..8) |column| {
            sum += block[row * 8 + column] * cosine[frequency_x][column] * cosine[frequency_y][row];
        };
        const scale_x: f64 = if (frequency_x == 0) @as(f64, 1.0) / @sqrt(2.0) else 1;
        const scale_y: f64 = if (frequency_y == 0) @as(f64, 1.0) / @sqrt(2.0) else 1;
        output[frequency_y * 8 + frequency_x] = 0.25 * scale_x * scale_y * sum;
    };
    return output;
}

fn scaledTable(base: [64]u16, quality: u8) [64]u16 {
    const clamped = std.math.clamp(quality, 1, 100);
    const scale: u32 = if (clamped < 50) @as(u32, 5000) / clamped else 200 - 2 * @as(u32, clamped);
    var result: [64]u16 = undefined;
    for (base, 0..) |value, index| result[index] = @intCast(std.math.clamp((@as(u32, value) * scale + 50) / 100, 1, 255));
    return result;
}

fn encodeBlock(bits: *BitWriter, allocator: Allocator, samples: [64]f64, quantization: [64]u16, previous: *i32, dc: [256]Code, ac: [256]Code) !void {
    const transformed = forwardDct(samples);
    var coefficients: [64]i32 = undefined;
    for (0..64) |index| {
        const natural = zigzag[index];
        const quantized = transformed[natural] / @as(f64, @floatFromInt(quantization[natural]));
        coefficients[index] = @intFromFloat(@round(quantized));
    }
    const difference = coefficients[0] - previous.*;
    previous.* = coefficients[0];
    const dc_size = category(difference);
    const dc_entry = dc[@as(usize, dc_size)];
    try bits.write(allocator, dc_entry.value, dc_entry.length);
    if (dc_size > 0) try bits.write(allocator, @bitCast(if (difference < 0) difference - 1 else difference), dc_size);
    var run: usize = 0;
    for (coefficients[1..]) |value| {
        if (value == 0) {
            run += 1;
            continue;
        }
        while (run > 15) {
            const entry = ac[0xf0];
            try bits.write(allocator, entry.value, entry.length);
            run -= 16;
        }
        const size = category(value);
        const symbol = (run << 4) | size;
        const entry = ac[symbol];
        try bits.write(allocator, entry.value, entry.length);
        try bits.write(allocator, @bitCast(if (value < 0) value - 1 else value), size);
        run = 0;
    }
    if (run > 0) {
        const entry = ac[0];
        try bits.write(allocator, entry.value, entry.length);
    }
}

fn marker(writer: *Writer, id: u8) !void {
    try writer.writeAll(&.{ 0xff, id });
}

fn segment(writer: *Writer, id: u8, payload: []const u8) !void {
    try marker(writer, id);
    try writer.writeInt(u16, @intCast(payload.len + 2), .big);
    try writer.writeAll(payload);
}

fn sampleBlock(source: Surface, plane: u8, origin_x: usize, origin_y: usize) [64]f64 {
    var block: [64]f64 = @splat(0);
    for (0..8) |row| for (0..8) |column| {
        const horizontal = @min(origin_x + column, @as(usize, source.width) - 1);
        const vertical = @min(origin_y + row, @as(usize, source.height) - 1);
        const value = source.get(@intCast(horizontal), @intCast(vertical));
        const red = whiteChannel(value.red, value.alpha);
        const green = whiteChannel(value.green, value.alpha);
        const blue = whiteChannel(value.blue, value.alpha);
        const offset: f64 = switch (plane) {
            0 => 0.299 * red + 0.587 * green + 0.114 * blue,
            1 => -0.168736 * red - 0.331264 * green + 0.5 * blue + 128,
            else => 0.5 * red - 0.418688 * green - 0.081312 * blue + 128,
        };
        block[row * 8 + column] = offset - 128;
    };
    return block;
}

fn whiteChannel(component: u8, alpha: u8) f64 {
    return @as(f64, @floatFromInt(@as(u32, component) * alpha + 255 * (255 - @as(u32, alpha)))) / 255;
}

const cosine = calculate: {
    @setEvalBranchQuota(10000);
    var result: [8][8]f64 = undefined;
    for (0..8) |frequency| for (0..8) |position| {
        result[frequency][position] = @cos((2 * @as(f64, @floatFromInt(position)) + 1) * @as(f64, @floatFromInt(frequency)) * std.math.pi / 16);
    };
    break :calculate result;
};

pub fn encode(allocator: Allocator, source: Surface, quality: u8) ![]u8 {
    try @import("surface.zig").validateDimensions(source.width, source.height);
    const luminance = scaledTable(luminance_quantization, quality);
    const chrominance = scaledTable(chrominance_quantization, quality);
    const dc_luminance = try huffmanCodes(.{ .counts = dc_luminance_bits, .symbols = &dc_luminance_values });
    const ac_luminance = try huffmanCodes(.{ .counts = ac_luminance_bits, .symbols = &ac_luminance_values });
    const dc_chrominance = try huffmanCodes(.{ .counts = dc_chrominance_bits, .symbols = &dc_chrominance_values });
    const ac_chrominance = try huffmanCodes(.{ .counts = ac_chrominance_bits, .symbols = &ac_chrominance_values });
    var output: Writer.Allocating = .init(allocator);
    defer output.deinit();
    const writer = &output.writer;
    try marker(writer, 0xd8);
    var app0: [14]u8 = .{ 'J', 'F', 'I', 'F', 0, 1, 1, 0, 0, 1, 0, 1, 0, 0 };
    try segment(writer, 0xe0, &app0);
    var dqt: [130]u8 = undefined;
    dqt[0] = 0;
    for (0..64) |index| dqt[1 + index] = @intCast(luminance[zigzag[index]]);
    dqt[65] = 1;
    for (0..64) |index| dqt[66 + index] = @intCast(chrominance[zigzag[index]]);
    try segment(writer, 0xdb, &dqt);
    var sof: [15]u8 = undefined;
    sof[0] = 8;
    std.mem.writeInt(u16, sof[1..3], @intCast(source.height), .big);
    std.mem.writeInt(u16, sof[3..5], @intCast(source.width), .big);
    sof[5] = 3;
    sof[6] = 1;
    sof[7] = 0x11;
    sof[8] = 0;
    sof[9] = 2;
    sof[10] = 0x11;
    sof[11] = 1;
    sof[12] = 3;
    sof[13] = 0x11;
    sof[14] = 1;
    try segment(writer, 0xc0, &sof);
    for ([_]struct { id: u8, table: Huffman, class: u8 }{ .{ .id = 0, .table = .{ .counts = dc_luminance_bits, .symbols = &dc_luminance_values }, .class = 0 }, .{ .id = 0, .table = .{ .counts = ac_luminance_bits, .symbols = &ac_luminance_values }, .class = 0x10 }, .{ .id = 1, .table = .{ .counts = dc_chrominance_bits, .symbols = &dc_chrominance_values }, .class = 1 }, .{ .id = 1, .table = .{ .counts = ac_chrominance_bits, .symbols = &ac_chrominance_values }, .class = 0x11 } }) |entry| {
        var dht: Writer.Allocating = .init(allocator);
        defer dht.deinit();
        try dht.writer.writeByte(entry.class | entry.id);
        try entry.table.append(&dht.writer);
        try segment(writer, 0xc4, dht.written());
    }
    try segment(writer, 0xda, &.{ 3, 1, 0x00, 2, 0x11, 3, 0x11, 0, 63, 0 });
    var scan: std.ArrayList(u8) = .empty;
    defer scan.deinit(allocator);
    var bits = BitWriter{ .buffer = &scan };
    var previous_dc: [3]i32 = @splat(0);
    const width_blocks = (@as(usize, source.width) + 7) / 8;
    const height_blocks = (@as(usize, source.height) + 7) / 8;
    for (0..height_blocks) |block_y| for (0..width_blocks) |block_x| {
        for (0..3) |plane| {
            const samples = sampleBlock(source, @intCast(plane), block_x * 8, block_y * 8);
            try encodeBlock(&bits, allocator, samples, if (plane == 0) luminance else chrominance, &previous_dc[plane], if (plane == 0) dc_luminance else dc_chrominance, if (plane == 0) ac_luminance else ac_chrominance);
        }
    };
    try bits.flush(allocator);
    try writer.writeAll(scan.items);
    try marker(writer, 0xd9);
    return output.toOwnedSlice();
}

test "baseline JPEG stream is framed and handles odd and multi-block sizes" {
    var image = try Surface.init(std.testing.allocator, 19, 13);
    defer image.deinit();
    for (0..image.height) |row| for (0..image.width) |column| {
        try image.set(@intCast(column), @intCast(row), Color.rgba(@intCast(column * 13), @intCast(row * 19), @intCast((column + row) * 7), 255));
    };
    for ([_]u8{ 1, 50, 92, 100 }) |quality| {
        const bytes = try encode(std.testing.allocator, image, quality);
        defer std.testing.allocator.free(bytes);
        try std.testing.expect(std.mem.startsWith(u8, bytes, &.{ 0xff, 0xd8 }));
        try std.testing.expect(std.mem.endsWith(u8, bytes, &.{ 0xff, 0xd9 }));
        try std.testing.expect(std.mem.indexOf(u8, bytes, &.{ 0xff, 0xc0 }) != null);
        try std.testing.expect(std.mem.indexOf(u8, bytes, &.{ 0xff, 0xda }) != null);
    }
}

test "JPEG samples composite transparency over white" {
    try std.testing.expectEqual(255, whiteChannel(12, 0));
    try std.testing.expectEqual(12, whiteChannel(12, 255));
    try std.testing.expectApproxEqAbs(@as(f64, 133.0235), whiteChannel(12, 128), 0.0001);
}

test "baseline JPEG decode matches an independent decoder" {
    const fixture = std.base64.standard.Decoder;
    const encoded =
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEYGh0dHx8fExciJCIeJBweHx7/2wBDAQUFBQcGBw4ICA4eFBEUHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh7/wAARCAAIABADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDhtA+Fn3f9G/8AHa9C0D4Wfd/0b/x2iirxObYr+Y8jgbibMfd98//Z";
    const expected = [_][]const u8{
        "000259 07045d 150661 240764 360368 47046b 57046e 660570 770574 850574 960678 a7067a ba037f c80482 d80586 e0078a",
        "091b67 111d69 201f6f 2e1f72 401c74 521d77 631e7b 711d7b 821e80 901e80 a11e84 b11e88 c41c8b d31c8e e31d94 eb2096",
        "0a386c 123a6e 213c73 303c76 433a79 533a7c 643b81 723a81 833b85 913b86 a23b8a b33c8c c5398f d43a92 e43b98 ec3d9c",
        "08566d 105871 1e5a76 2e5979 40587c 50587f 615982 715784 805986 8e5889 9f598b b1588e c35791 d25895 e1599b ea5b9d",
        "057871 0d7a74 1d7b7a 2c7c7d 3e7b80 4f7a83 607b86 6e7a88 7e7c8a 8d7a8d 9e7b8f af7b92 c07a94 d07a97 df7b9d e77da1",
        "049574 0c9778 1c987c 2b9980 3b9684 4e9786 5f978a 6d978b 7e988f 8c978f 9d9894 ad9895 c09698 cf969c de98a2 e69aa4",
        "08b07c 10b280 20b484 2fb487 40b38c 51b38d 63b292 71b292 82b396 90b297 a1b39b b2b49e c4b1a0 d3b2a3 e2b3a9 eab5ad",
        "14c889 1cca8d 2ccb91 3bcc95 4cca9a 5cca9b 6fca9f 7dcaa0 8ecaa4 9dcba6 adcba9 beccab d0c9af dfc9b2 eecbb7 f6cdbb",
    };
    var bytes: [encoded.len]u8 = undefined;
    const size = try fixture.calcSizeForSlice(encoded);
    try fixture.decode(bytes[0..size], encoded);
    var decoded = try decode(std.testing.allocator, bytes[0..size]);
    defer decoded.deinit();
    try std.testing.expectEqual(16, decoded.width);
    try std.testing.expectEqual(8, decoded.height);
    for (expected, 0..) |row, y| {
        var tokens = std.mem.tokenizeScalar(u8, row, ' ');
        var x: usize = 0;
        while (tokens.next()) |token| : (x += 1) {
            const reference: u32 = try std.fmt.parseInt(u32, token, 16);
            const pixel = decoded.get(@intCast(x), @intCast(y));
            try std.testing.expectEqual(255, pixel.alpha);
            try std.testing.expect(@abs(@as(i32, pixel.red) - @as(i32, @intCast((reference >> 16) & 0xff))) <= 20);
            try std.testing.expect(@abs(@as(i32, pixel.green) - @as(i32, @intCast((reference >> 8) & 0xff))) <= 20);
            try std.testing.expect(@abs(@as(i32, pixel.blue) - @as(i32, @intCast(reference & 0xff))) <= 20);
        }
        try std.testing.expectEqual(@as(usize, 16), x);
    }
}

test "JPEG decodes progressive scans and restart intervals" {
    const fixture = std.base64.standard.Decoder;
    const progressive =
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEYGh0dHx8fExciJCIeJBweHx7/2wBDAQUFBQcGBw4ICA4eFBEUHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh7/wgARCAAIABADASIAAhEBAxEB/8QAFgABAQEAAAAAAAAAAAAAAAAAAAUG/8QAFQEBAQAAAAAAAAAAAAAAAAAAAQT/2gAMAwEAAhADEAAAAYWhGP8A/8QAFhAAAwAAAAAAAAAAAAAAAAAAAAMF/9oACAEBAAEFAkSxEs//xAAXEQADAQAAAAAAAAAAAAAAAAAABSEE/9oACAEDAQE/AUbPRKf/xAAXEQEAAwAAAAAAAAAAAAAAAAADAARR/9oACAECAQE/AUtrs//EABUQAQEAAAAAAAAAAAAAAAAAAAAy/9oACAEBAAY/ApS//8QAFhAAAwAAAAAAAAAAAAAAAAAAADHB/9oACAEBAAE/IVwLg//aAAwDAQACAAMAAAAQ/wD/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oACAEDAQE/EFf/xAAUEQEAAAAAAAAAAAAAAAAAAAAA/9oACAECAQE/EEf/xAAUEAEAAAAAAAAAAAAAAAAAAAAQ/9oACAEBAAE/EDWv/9k=";
    const restart =
        "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAoHBwgHBgoICAgLCgoLDhgQDg0NDh0VFhEYIx8lJCIfIiEmKzcvJik0KSEiMEExNDk7Pj4+JS5ESUM8SDc9Pjv/wAALCAAIACABAREA/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/90ABAAB/9oACAEBAAA/APNdNt+nFf/QwdNt+nFf/9G/ptv04r//0u80236cV//Z";
    const progressive_size = try fixture.calcSizeForSlice(progressive);
    var progressive_bytes: [progressive.len]u8 = undefined;
    try fixture.decode(progressive_bytes[0..progressive_size], progressive);
    var progressive_decoded = try decode(std.testing.allocator, progressive_bytes[0..progressive_size]);
    defer progressive_decoded.deinit();
    try std.testing.expectEqual(16, progressive_decoded.width);
    try std.testing.expectEqual(8, progressive_decoded.height);
    const progressive_reference = [8][16]u32{
        .{ 0x000259, 0x07045d, 0x150661, 0x240764, 0x360368, 0x47046b, 0x57046e, 0x660570, 0x770574, 0x850574, 0x960678, 0xa7067a, 0xba037f, 0xc80482, 0xd80586, 0xe0078a },
        .{ 0x091b67, 0x111d69, 0x201f6f, 0x2e1f72, 0x401c74, 0x521d77, 0x631e7b, 0x711d7b, 0x821e80, 0x901e80, 0xa11e84, 0xb11e88, 0xc41c8b, 0xd31c8e, 0xe31d94, 0xeb2096 },
        .{ 0x0a386c, 0x123a6e, 0x213c73, 0x303c76, 0x433a79, 0x533a7c, 0x643b81, 0x723a81, 0x833b85, 0x913b86, 0xa23b8a, 0xb33c8c, 0xc5398f, 0xd43a92, 0xe43b98, 0xec3d9c },
        .{ 0x08566d, 0x105871, 0x1e5a76, 0x2e5979, 0x40587c, 0x50587f, 0x615982, 0x715784, 0x805986, 0x8e5889, 0x9f598b, 0xb1588e, 0xc35791, 0xd25895, 0xe1599b, 0xea5b9d },
        .{ 0x057871, 0x0d7a74, 0x1d7b7a, 0x2c7c7d, 0x3e7b80, 0x4f7a83, 0x607b86, 0x6e7a88, 0x7e7c8a, 0x8d7a8d, 0x9e7b8f, 0xaf7b92, 0xc07a94, 0xd07a97, 0xdf7b9d, 0xe77da1 },
        .{ 0x049574, 0x0c9778, 0x1c987c, 0x2b9980, 0x3b9684, 0x4e9786, 0x5f978a, 0x6d978b, 0x7e988f, 0x8c978f, 0x9d9894, 0xad9895, 0xc09698, 0xcf969c, 0xde98a2, 0xe69aa4 },
        .{ 0x08b07c, 0x10b280, 0x20b484, 0x2fb487, 0x40b38c, 0x51b38d, 0x63b292, 0x71b292, 0x82b396, 0x90b297, 0xa1b39b, 0xb2b49e, 0xc4b1a0, 0xd3b2a3, 0xe2b3a9, 0xeab5ad },
        .{ 0x14c889, 0x1cca8d, 0x2ccb91, 0x3bcc95, 0x4cca9a, 0x5cca9b, 0x6fca9f, 0x7dcaa0, 0x8ecaa4, 0x9dcba6, 0xadcba9, 0xbeccab, 0xd0c9af, 0xdfc9b2, 0xeecbb7, 0xf6cdbb },
    };
    for (progressive_reference, 0..) |row, y| for (row, 0..) |expected, x| {
        const pixel = progressive_decoded.get(@intCast(x), @intCast(y));
        try std.testing.expectEqual(255, pixel.alpha);
        try std.testing.expect(@abs(@as(i32, pixel.red) - @as(i32, @intCast((expected >> 16) & 0xff))) <= 20);
        try std.testing.expect(@abs(@as(i32, pixel.green) - @as(i32, @intCast((expected >> 8) & 0xff))) <= 20);
        try std.testing.expect(@abs(@as(i32, pixel.blue) - @as(i32, @intCast(expected & 0xff))) <= 20);
    };
    const restart_size = try fixture.calcSizeForSlice(restart);
    var restart_bytes: [restart.len]u8 = undefined;
    try fixture.decode(restart_bytes[0..restart_size], restart);
    var decoded = try decode(std.testing.allocator, restart_bytes[0..restart_size]);
    defer decoded.deinit();
    try std.testing.expectEqual(32, decoded.width);
    try std.testing.expectEqual(8, decoded.height);
    try std.testing.expect(std.mem.indexOf(u8, restart_bytes[0..restart_size], &.{ 0xff, 0xd0 }) != null);
    try std.testing.expect(std.mem.indexOf(u8, restart_bytes[0..restart_size], &.{ 0xff, 0xd1 }) != null);
    const reference = [8][32]u8{
        .{ 1, 6, 14, 21, 28, 35, 43, 48, 56, 61, 69, 76, 83, 90, 98, 103, 113, 118, 125, 133, 139, 147, 154, 159, 169, 174, 181, 189, 195, 203, 210, 215 },
        .{ 4, 9, 17, 24, 31, 38, 46, 51, 59, 64, 72, 79, 86, 93, 101, 106, 115, 121, 128, 135, 142, 149, 157, 162, 172, 177, 184, 192, 198, 206, 213, 218 },
        .{ 8, 13, 21, 28, 35, 42, 50, 55, 63, 68, 76, 83, 90, 97, 105, 110, 119, 124, 132, 139, 146, 153, 161, 166, 176, 181, 188, 196, 202, 210, 217, 222 },
        .{ 11, 16, 24, 31, 38, 45, 53, 58, 66, 71, 79, 86, 93, 100, 108, 113, 122, 127, 135, 142, 149, 156, 164, 169, 179, 184, 191, 198, 205, 212, 220, 225 },
        .{ 13, 18, 26, 33, 40, 47, 55, 60, 68, 73, 81, 88, 95, 102, 110, 115, 125, 130, 137, 145, 151, 159, 166, 171, 181, 186, 194, 201, 208, 215, 222, 227 },
        .{ 16, 21, 29, 36, 43, 50, 58, 63, 71, 76, 84, 91, 98, 105, 113, 118, 128, 133, 140, 148, 154, 162, 169, 174, 184, 189, 196, 204, 210, 218, 225, 230 },
        .{ 20, 25, 33, 40, 47, 54, 62, 67, 75, 80, 88, 95, 102, 109, 117, 122, 131, 137, 144, 151, 158, 165, 173, 178, 188, 193, 200, 208, 214, 222, 229, 234 },
        .{ 23, 28, 36, 43, 50, 57, 65, 70, 78, 83, 91, 98, 105, 112, 120, 125, 134, 139, 147, 154, 161, 168, 176, 181, 191, 196, 203, 211, 217, 225, 232, 237 },
    };
    for (reference, 0..) |row, y| for (row, 0..) |expected, x| {
        const pixel = decoded.get(@intCast(x), @intCast(y));
        try std.testing.expectEqual(255, pixel.alpha);
        try std.testing.expect(@abs(@as(i32, pixel.red) - expected) <= 6);
        try std.testing.expectEqual(pixel.red, pixel.green);
        try std.testing.expectEqual(pixel.red, pixel.blue);
    };
    const first_restart = std.mem.indexOf(u8, restart_bytes[0..restart_size], &.{ 0xff, 0xd0 }).?;
    restart_bytes[first_restart + 1] = 0xd1;
    try std.testing.expectError(error.InvalidJpegRestart, decode(std.testing.allocator, restart_bytes[0..restart_size]));
    var reader = BitReader{ .input = restart_bytes[0..restart_size] };
    try std.testing.expectError(error.InvalidJpegRestart, reader.restart(0xd1));
}

const DecodingTable = struct {
    minimum: [17]i32,
    maximum: [17]i32,
    offset: [17]u16,
    values: [256]u8,
    count: u16,

    fn init(counts: [16]u8, symbols: []const u8) !DecodingTable {
        var table: DecodingTable = .{ .minimum = @splat(0), .maximum = @splat(-1), .offset = @splat(0), .values = @splat(0), .count = @intCast(symbols.len) };
        if (symbols.len > table.values.len) return error.InvalidJpeg;
        @memcpy(table.values[0..symbols.len], symbols);
        var code: i32 = 0;
        var index: u16 = 0;
        for (counts, 0..) |count, position| {
            const length = position + 1;
            table.offset[length] = index;
            table.minimum[length] = code;
            index += count;
            code += count;
            table.maximum[length] = code - 1;
            code <<= 1;
        }
        return table;
    }
};

const BitReader = struct {
    input: []const u8,
    position: usize = 0,
    buffer: u32 = 0,
    count: u6 = 0,

    fn fill(self: *BitReader) void {
        while (self.count <= 24) {
            var byte: u8 = 0;
            if (self.position < self.input.len) {
                byte = self.input[self.position];
                self.position += 1;
                if (byte == 0xff and self.position < self.input.len) {
                    if (self.input[self.position] == 0) {
                        self.position += 1;
                    } else {
                        self.position -= 1;
                        byte = 0;
                    }
                }
            }
            self.buffer = (self.buffer << 8) | byte;
            self.count += 8;
        }
    }

    fn read(self: *BitReader, length: u5) u32 {
        if (length == 0) return 0;
        if (self.count < length) self.fill();
        self.count -= length;
        const value = self.buffer >> @intCast(self.count) & ((@as(u32, 1) << length) - 1);
        return value;
    }

    fn bit(self: *BitReader) u32 {
        if (self.count == 0) self.fill();
        self.count -= 1;
        return self.buffer >> @intCast(self.count) & 1;
    }

    fn symbol(self: *BitReader, table: DecodingTable) !u8 {
        var code: i32 = 0;
        for (1..17) |length| {
            code = (code << 1) | @as(i32, @intCast(self.bit()));
            if (code <= table.maximum[length]) {
                const index = @as(i32, table.offset[length]) + code - table.minimum[length];
                if (index < 0 or index >= table.count) return error.InvalidJpegData;
                return table.values[@intCast(index)];
            }
        }
        return error.InvalidJpegData;
    }

    fn receive(self: *BitReader, length: u5) i32 {
        if (length == 0) return 0;
        const value: i32 = @intCast(self.read(length));
        if (value < (@as(i32, 1) << (length - 1))) return value - (@as(i32, 1) << length) + 1;
        return value;
    }

    fn restart(self: *BitReader, expected: u8) !void {
        self.buffer = 0;
        self.count = 0;
        if (self.position + 1 >= self.input.len or self.input[self.position] != 0xff or self.input[self.position + 1] != expected) return error.InvalidJpegRestart;
        self.position += 2;
    }
};

const Component = struct {
    id: u8 = 0,
    horizontal: u8 = 0,
    vertical: u8 = 0,
    quantization: u8 = 0,
    dc_table: u8 = 0,
    ac_table: u8 = 0,
    predictor: i32 = 0,
    blocks_wide: usize = 0,
    blocks_high: usize = 0,
    plane: []u8 = &.{},
    coefficients: [][64]i32 = &.{},

    fn samples(self: Component) []u8 {
        return self.plane[0 .. self.blocks_wide * 8 * self.blocks_high * 8];
    }
};

const Allocation = struct { width: usize, height: usize, max_horizontal: u8, max_vertical: u8 };

const idct_basis = basis: {
    var table: [8][8]f32 = undefined;
    for (0..8) |frequency| for (0..8) |position| {
        const frequency_f: f32 = @floatFromInt(frequency);
        const position_f: f32 = @floatFromInt(position);
        table[frequency][position] = @cos((2 * position_f + 1) * frequency_f * std.math.pi / 16);
    };
    break :basis table;
};

fn inverseDct(coefficients: [64]i32) [64]f32 {
    var horizontal: [64]f32 = undefined;
    var result: [64]f32 = undefined;
    // The cosine sum is separable: applying it to rows and then columns
    // yields the same samples as the full 8x8 double sum, but needs 1024
    // products per block instead of 4096. The precomputed basis keeps the
    // exact normalization, so independent decoders still match.
    for (0..8) |frequency_y| for (0..8) |column| {
        var sum: f32 = 0;
        for (0..8) |frequency_x| {
            const scale: f32 = if (frequency_x == 0) 0.7071067811865475 else 1;
            sum += scale * @as(f32, @floatFromInt(coefficients[frequency_y * 8 + frequency_x])) * idct_basis[frequency_x][column];
        }
        horizontal[frequency_y * 8 + column] = sum;
    };
    for (0..8) |row| for (0..8) |column| {
        var sum: f32 = 0;
        for (0..8) |frequency_y| {
            const scale: f32 = if (frequency_y == 0) 0.7071067811865475 else 1;
            sum += scale * horizontal[frequency_y * 8 + column] * idct_basis[frequency_y][row];
        }
        result[row * 8 + column] = sum / 4 + 128;
    };
    return result;
}

fn decodeBlock(reader: *BitReader, quantization: [64]u16, previous: *i32, dc: DecodingTable, ac: DecodingTable) ![64]i32 {
    var coefficients: [64]i32 = @splat(0);
    const dc_size = try reader.symbol(dc);
    if (dc_size > 11) return error.InvalidJpegData;
    previous.* += reader.receive(@intCast(dc_size));
    coefficients[0] = previous.* * @as(i32, quantization[0]);
    var index: usize = 1;
    while (index < 64) {
        const entry = try reader.symbol(ac);
        const size: u5 = @intCast(entry & 0x0f);
        const run: usize = entry >> 4;
        if (size == 0) {
            if (run == 15) {
                index += 16;
                continue;
            }
            break;
        }
        index += run;
        if (index >= 64) return error.InvalidJpegData;
        coefficients[zigzag[index]] = reader.receive(size) * @as(i32, quantization[zigzag[index]]);
        index += 1;
    }
    return coefficients;
}

fn decodeProgressiveDc(reader: *BitReader, coefficients: *[64]i32, previous: *i32, table: DecodingTable, high: u8, low: u8) !void {
    if (high == 0) {
        const size = try reader.symbol(table);
        if (size > 11) return error.InvalidJpegData;
        previous.* += reader.receive(@intCast(size));
        coefficients[0] = previous.* * (@as(i32, 1) << @intCast(low));
    } else if (reader.bit() != 0) {
        const step = @as(i32, 1) << @intCast(low);
        if (coefficients[0] > 0) coefficients[0] += step else coefficients[0] -= step;
    }
}

fn decodeProgressiveAcFirst(reader: *BitReader, coefficients: *[64]i32, table: DecodingTable, start: u8, end: u8, low: u8, eob_run: *u32) !void {
    if (eob_run.* != 0) {
        eob_run.* -= 1;
        return;
    }
    var index: usize = start;
    while (index <= end) {
        const entry = try reader.symbol(table);
        const size = entry & 0x0f;
        var run: usize = entry >> 4;
        if (size == 0) {
            if (run == 15) {
                index += 16;
                if (index > @as(usize, end) + 1) return error.InvalidJpegData;
                continue;
            }
            eob_run.* = (@as(u32, 1) << @intCast(run)) + reader.read(@intCast(run));
            eob_run.* -= 1;
            return;
        }
        if (size > 10) return error.InvalidJpegData;
        while (index <= end and run != 0) : (index += 1) {
            if (coefficients[zigzag[index]] == 0) run -= 1;
        }
        if (index > end) return error.InvalidJpegData;
        const magnitude = reader.receive(@intCast(size));
        coefficients[zigzag[index]] = magnitude * (@as(i32, 1) << @intCast(low));
        index += 1;
    }
}

fn refineCoefficient(coefficients: *[64]i32, index: usize, reader: *BitReader, step: i32) void {
    if (reader.bit() == 0) return;
    const value = coefficients[zigzag[index]];
    if (@as(i32, @intCast(@abs(value))) & step == 0) {
        coefficients[zigzag[index]] += if (value < 0) -step else step;
    }
}

fn decodeProgressiveAcRefine(reader: *BitReader, coefficients: *[64]i32, table: DecodingTable, start: u8, end: u8, high: u8, low: u8, eob_run: *u32) !void {
    const step = @as(i32, 1) << @intCast(low);
    var index: usize = start;
    if (eob_run.* != 0) {
        while (index <= end) : (index += 1) {
            if (coefficients[zigzag[index]] != 0) refineCoefficient(coefficients, index, reader, step);
        }
        eob_run.* -= 1;
        return;
    }
    while (index <= end) {
        const entry = try reader.symbol(table);
        const size = entry & 0x0f;
        var zero_run: usize = entry >> 4;
        var new_value: i32 = 0;
        if (size != 0) {
            if (size != 1) return error.InvalidJpegData;
            new_value = if (reader.bit() != 0) step else -step;
        } else if (zero_run != 15) {
            eob_run.* = (@as(u32, 1) << @intCast(zero_run)) + reader.read(@intCast(zero_run));
            while (index <= end) : (index += 1) {
                if (coefficients[zigzag[index]] != 0) refineCoefficient(coefficients, index, reader, step);
            }
            eob_run.* -= 1;
            return;
        } else {
            zero_run = 16;
        }
        while (index <= end) {
            if (coefficients[zigzag[index]] != 0) {
                refineCoefficient(coefficients, index, reader, step);
                index += 1;
                continue;
            }
            if (zero_run == 0) break;
            zero_run -= 1;
            index += 1;
        }
        if (new_value != 0) {
            if (index > end) return error.InvalidJpegData;
            coefficients[zigzag[index]] = new_value;
            index += 1;
        } else if (zero_run != 0) return error.InvalidJpegData;
    }
    _ = high;
}

fn allocateProgressiveComponents(allocator: Allocator, components: []Component, width: usize, height: usize, max_horizontal: u8, max_vertical: u8) !void {
    const mcus_wide = (width + 8 * max_horizontal - 1) / (8 * max_horizontal);
    const mcus_high = (height + 8 * max_vertical - 1) / (8 * max_vertical);
    for (components) |*component| {
        component.blocks_wide = @max((width * component.horizontal + 8 * max_horizontal - 1) / (8 * max_horizontal), mcus_wide * component.horizontal);
        component.blocks_high = @max((height * component.vertical + 8 * max_vertical - 1) / (8 * max_vertical), mcus_high * component.vertical);
        const block_count = component.blocks_wide * component.blocks_high;
        component.coefficients = try allocator.alloc([64]i32, block_count);
        @memset(component.coefficients, @splat(0));
        component.plane = try allocator.alloc(u8, component.blocks_wide * 8 * component.blocks_high * 8);
    }
}

fn renderProgressiveComponents(components: []Component, quantization: [4][64]u16) void {
    for (components) |*component| {
        const stride = component.blocks_wide * 8;
        for (component.coefficients, 0..) |coefficients, block_index| {
            var dequantized: [64]i32 = undefined;
            for (coefficients, 0..) |coefficient, index| dequantized[index] = coefficient * @as(i32, quantization[component.quantization][index]);
            const samples = inverseDct(dequantized);
            const origin_x = (block_index % component.blocks_wide) * 8;
            const origin_y = (block_index / component.blocks_wide) * 8;
            for (0..8) |row| for (0..8) |column| {
                component.plane[(origin_y + row) * stride + origin_x + column] = @intFromFloat(@round(std.math.clamp(samples[row * 8 + column], 0, 255)));
            };
        }
    }
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Surface {
    if (bytes.len < 4 or bytes[0] != 0xff or bytes[1] != 0xd8) return error.InvalidJpeg;
    var quantization: [4][64]u16 = @splat(@splat(0));
    var quantization_set: [4]bool = @splat(false);
    var dc_tables: [4]?DecodingTable = @splat(null);
    var ac_tables: [4]?DecodingTable = @splat(null);
    var components: [4]Component = @splat(.{});
    var component_count: u8 = 0;
    var width: usize = 0;
    var height: usize = 0;
    var max_horizontal: u8 = 1;
    var max_vertical: u8 = 1;
    var restart_interval: u16 = 0;
    var progressive = false;
    var progressive_allocated = false;
    var adobe_transform: ?u8 = null;
    var saw_frame = false;
    var position: usize = 2;
    defer if (progressive_allocated) for (components[0..component_count]) |component| {
        if (component.coefficients.len != 0) allocator.free(component.coefficients);
        if (component.plane.len != 0) allocator.free(component.plane);
    };
    while (position + 1 < bytes.len) {
        if (bytes[position] != 0xff) return error.InvalidJpeg;
        var code = bytes[position + 1];
        position += 2;
        while (code == 0xff and position < bytes.len) {
            code = bytes[position];
            position += 1;
        }
        if (code == 0xd9) {
            if (progressive and progressive_allocated) {
                renderProgressiveComponents(components[0..component_count], quantization);
                var surface = try Surface.init(allocator, @intCast(width), @intCast(height));
                errdefer surface.deinit();
                const allocation: Allocation = .{ .width = width, .height = height, .max_horizontal = max_horizontal, .max_vertical = max_vertical };
                for (0..height) |row| for (0..width) |column| {
                    const color = componentColor(components[0..component_count], allocation, component_count, adobe_transform, column, row);
                    try surface.set(@intCast(column), @intCast(row), .{
                        .red = @intFromFloat(@round(std.math.clamp(color[0], 0, 255))),
                        .green = @intFromFloat(@round(std.math.clamp(color[1], 0, 255))),
                        .blue = @intFromFloat(@round(std.math.clamp(color[2], 0, 255))),
                        .alpha = 255,
                    });
                };
                return surface;
            }
            break;
        }
        if (code == 0x01 or (code >= 0xd0 and code <= 0xd7)) continue;
        if (position + 2 > bytes.len) return error.TruncatedJpeg;
        const length = std.mem.readInt(u16, bytes[position..][0..2], .big);
        if (length < 2 or position + length > bytes.len) return error.TruncatedJpeg;
        const payload = bytes[position + 2 .. position + length];
        position += length;
        switch (code) {
            0xee => {
                if (payload.len >= 12 and std.mem.eql(u8, payload[0..5], "Adobe")) adobe_transform = payload[11];
            },
            0xdb => {
                var cursor: usize = 0;
                while (cursor < payload.len) {
                    const descriptor = payload[cursor];
                    const id = descriptor & 0x0f;
                    const precision = descriptor >> 4;
                    cursor += 1;
                    if (id > 3 or precision > 1) return error.InvalidJpeg;
                    for (0..64) |index| {
                        if (precision == 0) {
                            if (cursor >= payload.len) return error.TruncatedJpeg;
                            quantization[id][zigzag[index]] = payload[cursor];
                            cursor += 1;
                        } else {
                            if (cursor + 2 > payload.len) return error.TruncatedJpeg;
                            quantization[id][zigzag[index]] = std.mem.readInt(u16, payload[cursor..][0..2], .big);
                            cursor += 2;
                        }
                    }
                    quantization_set[id] = true;
                }
            },
            0xc4 => {
                var cursor: usize = 0;
                while (cursor < payload.len) {
                    const class = payload[cursor] >> 4;
                    const id = payload[cursor] & 0x0f;
                    cursor += 1;
                    if (id > 3 or class > 1 or cursor + 16 > payload.len) return error.InvalidJpeg;
                    var counts: [16]u8 = undefined;
                    @memcpy(&counts, payload[cursor .. cursor + 16]);
                    cursor += 16;
                    var total: usize = 0;
                    for (counts) |count| total += count;
                    if (cursor + total > payload.len) return error.TruncatedJpeg;
                    const table = try DecodingTable.init(counts, payload[cursor .. cursor + total]);
                    if (class == 0) dc_tables[id] = table else ac_tables[id] = table;
                    cursor += total;
                }
            },
            0xc0, 0xc1, 0xc2 => {
                if (saw_frame) return error.InvalidJpeg;
                progressive = code == 0xc2;
                var cursor: usize = 0;
                if (payload.len < 6) return error.TruncatedJpeg;
                if (payload[cursor] != 8) return error.UnsupportedJpegPrecision;
                height = std.mem.readInt(u16, payload[cursor + 1 ..][0..2], .big);
                width = std.mem.readInt(u16, payload[cursor + 3 ..][0..2], .big);
                component_count = payload[cursor + 5];
                cursor += 6;
                if (component_count == 0 or component_count > 4 or width == 0 or height == 0) return error.InvalidJpeg;
                if (cursor + @as(usize, component_count) * 3 > payload.len) return error.TruncatedJpeg;
                for (0..component_count) |index| {
                    const id = payload[cursor];
                    const sampling = payload[cursor + 1];
                    const quantization_id = payload[cursor + 2];
                    cursor += 3;
                    const horizontal = sampling >> 4;
                    const vertical = sampling & 0x0f;
                    if (horizontal == 0 or vertical == 0 or horizontal > 4 or vertical > 4 or quantization_id > 3) return error.InvalidJpeg;
                    components[index] = .{ .id = id, .horizontal = horizontal, .vertical = vertical, .quantization = quantization_id };
                    max_horizontal = @max(max_horizontal, horizontal);
                    max_vertical = @max(max_vertical, vertical);
                }
                saw_frame = true;
            },
            0xdd => {
                if (payload.len != 2) return error.InvalidJpeg;
                restart_interval = std.mem.readInt(u16, payload[0..2], .big);
            },
            0xda => {
                if (!saw_frame) return error.InvalidJpeg;
                var cursor: usize = 0;
                if (payload.len < 1) return error.TruncatedJpeg;
                const count = payload[cursor];
                cursor += 1;
                if (count == 0 or count > component_count or cursor + @as(usize, count) * 2 + 3 > payload.len or (!progressive and count != component_count)) return error.InvalidJpeg;
                var scan_components: [4]usize = undefined;
                for (0..count) |scan_index| {
                    const id = payload[cursor];
                    const table_ids = payload[cursor + 1];
                    cursor += 2;
                    const component_index = for (components[0..component_count], 0..) |candidate, index| {
                        if (candidate.id == id) break index;
                    } else return error.InvalidJpeg;
                    if (std.mem.indexOfScalar(usize, scan_components[0..scan_index], component_index) != null) return error.InvalidJpeg;
                    scan_components[scan_index] = component_index;
                    const component = &components[component_index];
                    component.dc_table = table_ids >> 4;
                    component.ac_table = table_ids & 0x0f;
                    if (component.dc_table > 3 or component.ac_table > 3) return error.InvalidJpeg;
                }
                const spectral_start = payload[cursor];
                const spectral_end = payload[cursor + 1];
                const approximation_high = payload[cursor + 2] >> 4;
                const approximation_low = payload[cursor + 2] & 0x0f;
                if (!progressive and (spectral_start != 0 or spectral_end != 63 or payload[cursor + 2] != 0)) return error.UnsupportedJpegScan;
                if (progressive and (spectral_start > spectral_end or spectral_end > 63 or approximation_high > 13 or approximation_low > 13 or (approximation_high != 0 and approximation_high != approximation_low + 1) or ((spectral_start == 0) != (spectral_end == 0)) or (spectral_start != 0 and count != 1))) return error.UnsupportedJpegScan;
                if (progressive) {
                    if (!progressive_allocated) {
                        for (components[0..component_count]) |component| if (!quantization_set[component.quantization]) return error.InvalidJpeg;
                        progressive_allocated = true;
                        try allocateProgressiveComponents(allocator, components[0..component_count], width, height, max_horizontal, max_vertical);
                    }
                    for (scan_components[0..count]) |component_index| {
                        const component = components[component_index];
                        if (spectral_start == 0 and approximation_high == 0 and dc_tables[component.dc_table] == null) return error.InvalidJpeg;
                        if (spectral_start != 0 and ac_tables[component.ac_table] == null) return error.InvalidJpeg;
                    }
                    var reader = BitReader{ .input = bytes[position..] };
                    var predictors: [4]i32 = @splat(0);
                    var eob_run: u32 = 0;
                    var restart_marker: u8 = 0xd0;
                    const interleaved = count > 1;
                    const scan_component = components[scan_components[0]];
                    const mcus_wide = if (interleaved)
                        (width + 8 * max_horizontal - 1) / (8 * max_horizontal)
                    else
                        (width * scan_component.horizontal + 8 * max_horizontal - 1) / (8 * max_horizontal);
                    const mcus_high = if (interleaved)
                        (height + 8 * max_vertical - 1) / (8 * max_vertical)
                    else
                        (height * scan_component.vertical + 8 * max_vertical - 1) / (8 * max_vertical);
                    var mcu_index: usize = 0;
                    for (0..mcus_high) |mcu_y| for (0..mcus_wide) |mcu_x| {
                        for (scan_components[0..count], 0..) |component_index, scan_index| {
                            const component = &components[component_index];
                            const blocks_horizontal: usize = if (interleaved) component.horizontal else 1;
                            const blocks_vertical: usize = if (interleaved) component.vertical else 1;
                            for (0..blocks_vertical) |block_y| for (0..blocks_horizontal) |block_x| {
                                const block_column = if (interleaved) mcu_x * component.horizontal + block_x else mcu_x;
                                const block_row = if (interleaved) mcu_y * component.vertical + block_y else mcu_y;
                                const block_index = block_row * component.blocks_wide + block_column;
                                const coefficients = &component.coefficients[block_index];
                                if (spectral_start == 0) {
                                    try decodeProgressiveDc(&reader, coefficients, &predictors[scan_index], dc_tables[component.dc_table].?, approximation_high, approximation_low);
                                } else if (approximation_high == 0) {
                                    try decodeProgressiveAcFirst(&reader, coefficients, ac_tables[component.ac_table].?, spectral_start, spectral_end, approximation_low, &eob_run);
                                } else {
                                    try decodeProgressiveAcRefine(&reader, coefficients, ac_tables[component.ac_table].?, spectral_start, spectral_end, approximation_high, approximation_low, &eob_run);
                                }
                            };
                        }
                        mcu_index += 1;
                        if (restart_interval != 0 and mcu_index < mcus_wide * mcus_high and mcu_index % restart_interval == 0) {
                            try reader.restart(restart_marker);
                            restart_marker = if (restart_marker == 0xd7) 0xd0 else restart_marker + 1;
                            predictors = @splat(0);
                            eob_run = 0;
                        }
                    };
                    position += reader.position;
                    continue;
                }
                const allocation: Allocation = .{ .width = width, .height = height, .max_horizontal = max_horizontal, .max_vertical = max_vertical };
                const mcu_width: usize = max_horizontal;
                const mcu_height: usize = max_vertical;
                const mcus_wide = (width + 8 * mcu_width - 1) / (8 * mcu_width);
                const mcus_high = (height + 8 * mcu_height - 1) / (8 * mcu_height);
                for (components[0..component_count]) |*component| {
                    if (!quantization_set[component.quantization]) return error.InvalidJpeg;
                    if (dc_tables[component.dc_table] == null or ac_tables[component.ac_table] == null) return error.InvalidJpeg;
                    component.blocks_wide = (width * component.horizontal + 8 * max_horizontal - 1) / (8 * max_horizontal);
                    component.blocks_high = (height * component.vertical + 8 * max_vertical - 1) / (8 * max_vertical);
                    // MCUs cover a whole grid cell even past the image edge, so a
                    // component needs a full block for every MCU position it serves.
                    component.blocks_wide = @max(component.blocks_wide, mcus_wide * component.horizontal);
                    component.blocks_high = @max(component.blocks_high, mcus_high * component.vertical);
                    component.plane = try allocator.alloc(u8, component.blocks_wide * 8 * component.blocks_high * 8);
                    component.predictor = 0;
                }
                defer for (components[0..component_count]) |component| allocator.free(component.plane);
                var reader = BitReader{ .input = bytes[position..] };
                var mcu_index: usize = 0;
                var restart_marker: u8 = 0xd0;
                for (0..mcus_high) |mcu_y| for (0..mcus_wide) |mcu_x| {
                    for (components[0..component_count]) |*component| {
                        const dc = dc_tables[component.dc_table].?;
                        const ac = ac_tables[component.ac_table].?;
                        const stride = component.blocks_wide * 8;
                        for (0..component.vertical) |block_y| for (0..component.horizontal) |block_x| {
                            const coefficients = decodeBlock(&reader, quantization[component.quantization], &component.predictor, dc, ac) catch return error.InvalidJpegData;
                            const samples = inverseDct(coefficients);
                            const origin_x = (mcu_x * component.horizontal + block_x) * 8;
                            const origin_y = (mcu_y * component.vertical + block_y) * 8;
                            for (0..8) |row| for (0..8) |column| {
                                component.plane[(origin_y + row) * stride + origin_x + column] = @intFromFloat(@round(std.math.clamp(samples[row * 8 + column], 0, 255)));
                            };
                        };
                    }
                    mcu_index += 1;
                    if (restart_interval != 0 and mcu_index < mcus_wide * mcus_high and mcu_index % restart_interval == 0) {
                        try reader.restart(restart_marker);
                        restart_marker = if (restart_marker == 0xd7) 0xd0 else restart_marker + 1;
                        for (components[0..component_count]) |*component| component.predictor = 0;
                    }
                };
                if (reader.position + 1 >= reader.input.len or reader.input[reader.position] != 0xff or reader.input[reader.position + 1] != 0xd9) return error.TruncatedJpeg;
                var surface = try Surface.init(allocator, @intCast(width), @intCast(height));
                errdefer surface.deinit();
                for (0..height) |row| for (0..width) |column| {
                    const color = componentColor(components[0..component_count], allocation, component_count, adobe_transform, column, row);
                    try surface.set(@intCast(column), @intCast(row), .{
                        .red = @intFromFloat(@round(std.math.clamp(color[0], 0, 255))),
                        .green = @intFromFloat(@round(std.math.clamp(color[1], 0, 255))),
                        .blue = @intFromFloat(@round(std.math.clamp(color[2], 0, 255))),
                        .alpha = 255,
                    });
                };
                return surface;
            },
            else => {},
        }
    }
    return error.InvalidJpeg;
}

/// Nearest-neighbour sample from a component plane. Each plane holds its own
/// subsampled resolution, so a full-resolution position maps to the plane
/// coordinate that covers it; the decoder relies on the standard box
/// replication ChromaUpsampling uses rather than inventing interpolation.
fn sampleComponent(component: Component, allocation: Allocation, horizontal: usize, vertical: usize) f32 {
    const samples = component.samples();
    const stride = component.blocks_wide * 8;
    const rows = component.blocks_high * 8;
    const column = @min(horizontal * component.horizontal / allocation.max_horizontal, stride - 1);
    const row = @min(vertical * component.vertical / allocation.max_vertical, rows - 1);
    return @floatFromInt(samples[row * stride + column]);
}

test "CMYK JPEG with Adobe marker converts to RGB" {
    const encoded = "/9j/7gAOQWRvYmUAZAAAAAAA/9sAQwACAQEBAQECAQEBAgICAgIEAwICAgIFBAQDBAYFBgYGBQYGBgcJCAYHCQcGBggLCAkKCgoKCgYICwwLCgwJCgoK/8AAFAgACAAIBEMRAE0RAFkRAEsRAP/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dnd4eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+v/aAA4EQwBNAFkASwAAPwD9PK9orxOv0kr/2Q==";
    var bytes: [encoded.len]u8 = undefined;
    const decoder = std.base64.standard.Decoder;
    const size = try decoder.calcSizeForSlice(encoded);
    try decoder.decode(bytes[0..size], encoded);
    var image = try decode(std.testing.allocator, bytes[0..size]);
    defer image.deinit();
    const pixel = image.get(4, 4);
    try std.testing.expectEqual(@as(u8, 163), pixel.red);
    try std.testing.expectEqual(@as(u8, 121), pixel.green);
    try std.testing.expectEqual(@as(u8, 80), pixel.blue);
    bytes[17] = 2;
    // Transform 2 is YCCK, which now decodes instead of being rejected.
    var ycck = try decode(std.testing.allocator, bytes[0..size]);
    defer ycck.deinit();
}

test "YCCK JPEG with Adobe transform 2 converts to RGB" {
    const encoded = "/9j/7gAOQWRvYmUAZAAAAAAA/9sAQwADAgIDAgIDAwMDBAMDBAUIBQUEBAUKBwcGCAwKDAwLCgsLDQ4SEA0OEQ4LCxAWEBETFBUVFQwPFxgWFBgSFBUU/8AAFAgACAAIBEMRAE0RAFkRAEsRAP/EAB8AAAEFAQEBAQEBAAAAAAAAAAABAgMEBQYHCAkKC//EALUQAAIBAwMCBAMFBQQEAAABfQECAwAEEQUSITFBBhNRYQcicRQygZGhCCNCscEVUtHwJDNicoIJChYXGBkaJSYnKCkqNDU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6g4SFhoeIiYqSk5SVlpeYmZqio6Slpqeoqaqys7S1tre4ubrCw8TFxsfIycrS09TV1tfY2drh4uPk5ebn6Onq8fLz9PX29/j5+v/aAA4EQwBNAFkASwAAPwD9OK+PK/QOvuiv/9k=";
    var bytes: [encoded.len]u8 = undefined;
    const decoder = std.base64.standard.Decoder;
    const size = try decoder.calcSizeForSlice(encoded);
    try decoder.decode(bytes[0..size], encoded);
    var image = try decode(std.testing.allocator, bytes[0..size]);
    defer image.deinit();
    // Pillow converts the same 8x8 CMYK(10,200,30,40) sample to (207,46,190).
    const pixel = image.get(4, 4);
    try std.testing.expectApproxEqAbs(@as(f32, 207), @as(f32, @floatFromInt(pixel.red)), 3);
    try std.testing.expectApproxEqAbs(@as(f32, 46), @as(f32, @floatFromInt(pixel.green)), 3);
    try std.testing.expectApproxEqAbs(@as(f32, 190), @as(f32, @floatFromInt(pixel.blue)), 3);
}

/// Convert one decoded component sample set to RGB. Three-component files are
/// YCbCr, four-component Adobe transform 0 data is inverted CMYK, and
/// four-component Adobe transform 2 data is YCCK.
fn componentColor(components: []const Component, allocation: Allocation, component_count: u8, adobe_transform: ?u8, column: usize, row: usize) [3]f32 {
    const first = sampleComponent(components[0], allocation, column, row);
    if (component_count == 1) return .{ first, first, first };
    const second = sampleComponent(components[1], allocation, column, row);
    const third = sampleComponent(components[2], allocation, column, row);
    if (component_count == 3) {
        const blue_difference = second - 128;
        const red_difference = third - 128;
        return .{ first + 1.402 * red_difference, first - 0.344136 * blue_difference - 0.714136 * red_difference, first + 1.772 * blue_difference };
    }
    const fourth = sampleComponent(components[3], allocation, column, row);
    if (adobe_transform == 2) {
        // YCCK stores the CMY channels as YCbCr; converting to RGB gives the
        // inverted CMY channels, which combine with K like CMYK below.
        const blue_difference = second - 128;
        const red_difference = third - 128;
        const red = std.math.clamp(first + 1.402 * red_difference, 0, 255);
        const green = std.math.clamp(first - 0.344136 * blue_difference - 0.714136 * red_difference, 0, 255);
        const blue = std.math.clamp(first + 1.772 * blue_difference, 0, 255);
        return .{
            red * (255 - fourth) / 255,
            green * (255 - fourth) / 255,
            blue * (255 - fourth) / 255,
        };
    }
    const adobe_cmyk = adobe_transform == 0;
    const cyan = if (adobe_cmyk) 255 - first else first;
    const magenta = if (adobe_cmyk) 255 - second else second;
    const yellow = if (adobe_cmyk) 255 - third else third;
    const black = if (adobe_cmyk) 255 - fourth else fourth;
    return .{
        (255 - cyan) * (255 - black) / 255,
        (255 - magenta) * (255 - black) / 255,
        (255 - yellow) * (255 - black) / 255,
    };
}
