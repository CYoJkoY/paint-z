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
