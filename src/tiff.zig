const std = @import("std");
const Allocator = std.mem.Allocator;
const Surface = @import("surface.zig").Surface;
const validateDimensions = @import("surface.zig").validateDimensions;
const Color = @import("color.zig").Color;

pub const max_file_size = 256 * 1024 * 1024;
const max_ifd_entries = 4096;
const max_value_bytes = 64 * 1024 * 1024;

const Tag = enum(u16) {
    image_width = 256,
    image_length = 257,
    bits_per_sample = 258,
    compression = 259,
    photometric = 262,
    strip_offsets = 273,
    samples_per_pixel = 277,
    rows_per_strip = 278,
    strip_byte_counts = 279,
    planar_configuration = 284,
    predictor = 317,
    tile_width = 322,
    tile_length = 323,
    tile_offsets = 324,
    tile_byte_counts = 325,
    extra_samples = 338,
    sample_format = 339,
    color_map = 320,
    orientation = 274,
};

const Compression = enum(u16) { none = 1, lzw = 5, pack_bits = 32773 };
const Photometric = enum(u16) { white_is_zero = 0, black_is_zero = 1, rgb = 2, palette = 3, transparency_mask = 4 };
const Type = enum(u16) {
    byte = 1,
    ascii = 2,
    short = 3,
    long = 4,
    rational = 5,
    sbyte = 6,
    undefined = 7,
    sshort = 8,
    slong = 9,
    srational = 10,
    float = 11,
    double = 12,

    fn size(self: Type) usize {
        return switch (self) {
            .byte, .ascii, .sbyte, .undefined => 1,
            .short, .sshort => 2,
            .long, .slong, .float => 4,
            .rational, .srational, .double => 8,
        };
    }

    fn integer(self: Type) bool {
        return switch (self) {
            .byte, .short, .long, .sbyte, .sshort, .slong => true,
            else => false,
        };
    }
};

const ByteOrder = enum { little, big };

fn endian(order: ByteOrder) std.builtin.Endian {
    return if (order == .little) .little else .big;
}

const Reader = struct {
    bytes: []const u8,
    order: ByteOrder,
    offset: usize = 0,

    fn remaining(self: Reader) usize {
        return self.bytes.len - self.offset;
    }

    fn take(self: *Reader, count: usize) ![]const u8 {
        if (count > self.remaining()) return error.TruncatedTiff;
        const slice = self.bytes[self.offset..][0..count];
        self.offset += count;
        return slice;
    }

    fn readU16(self: *Reader) !u16 {
        return std.mem.readInt(u16, (try self.take(2))[0..2], endian(self.order));
    }

    fn readU32(self: *Reader) !u32 {
        return std.mem.readInt(u32, (try self.take(4))[0..4], endian(self.order));
    }

    fn at(self: Reader, offset: usize) !Reader {
        if (offset > self.bytes.len) return error.TruncatedTiff;
        return .{ .bytes = self.bytes, .order = self.order, .offset = offset };
    }
};

const Entry = struct {
    tag: u16,
    kind: Type,
    count: usize,
    value_offset: usize,

    fn byteLength(self: Entry) !usize {
        return std.math.mul(usize, self.kind.size(), self.count) catch error.InvalidTiff;
    }

    fn data(self: Entry, base: Reader) ![]const u8 {
        const length = try self.byteLength();
        const start = if (length <= 4) self.value_offset else blk: {
            var pointer = try base.at(self.value_offset);
            break :blk try pointer.readU32();
        };
        var reader = try base.at(start);
        return reader.take(length);
    }

    fn firstInteger(self: Entry, base: Reader) !u32 {
        var buffer: [1]u32 = undefined;
        const values = try self.integersInto(base, &buffer);
        return values[0];
    }

    fn integersInto(self: Entry, base: Reader, output: []u32) ![]u32 {
        if (!self.kind.integer() or self.count == 0 or self.count > output.len) return error.InvalidTiff;
        const raw = try self.data(base);
        var reader = Reader{ .bytes = raw, .order = base.order };
        for (output[0..self.count]) |*value| value.* = switch (self.kind) {
            .byte => (try reader.take(1))[0],
            .short => try reader.readU16(),
            .long => try reader.readU32(),
            .sbyte => @as(u8, @bitCast(@as(i8, @bitCast((try reader.take(1))[0])))),
            .sshort => @as(u16, @bitCast(@as(i16, @bitCast(try reader.readU16())))),
            .slong => @bitCast(try reader.readU32()),
            else => unreachable,
        };
        return output[0..self.count];
    }

    fn integers(self: Entry, base: Reader, allocator: Allocator) ![]u32 {
        if (!self.kind.integer() or self.count == 0 or self.count > 4096) return error.InvalidTiff;
        const values = try allocator.alloc(u32, self.count);
        errdefer allocator.free(values);
        _ = try self.integersInto(base, values);
        return values;
    }
};

pub fn isTiff(bytes: []const u8) bool {
    if (bytes.len < 4) return false;
    if (bytes[0] == 'I' and bytes[1] == 'I' and bytes[2] == 42 and bytes[3] == 0) return true;
    return bytes[0] == 'M' and bytes[1] == 'M' and bytes[2] == 0 and bytes[3] == 42;
}

/// Writes a baseline little-endian TIFF: one IFD, 8-bit RGBA strips.
pub fn encode(allocator: Allocator, source: Surface) ![]u8 {
    try validateDimensions(source.width, source.height);
    const row_bytes = std.math.mul(usize, @as(usize, source.width), 4) catch return error.TiffTooLarge;
    const data_size = std.math.mul(usize, row_bytes, @as(usize, source.height)) catch return error.TiffTooLarge;
    if (data_size > max_value_bytes) return error.TiffTooLarge;
    const entry_count: u32 = 11;
    const ifd_size = 2 + entry_count * 12 + 4;
    const bits_offset: u32 = 8 + ifd_size;
    const pixel_offset: u32 = bits_offset + 8;
    const total = std.math.add(usize, @as(usize, pixel_offset), data_size) catch return error.TiffTooLarge;
    const bytes = try allocator.alloc(u8, total);
    errdefer allocator.free(bytes);
    @memset(bytes, 0);
    bytes[0] = 'I';
    bytes[1] = 'I';
    std.mem.writeInt(u16, bytes[2..4], 42, .little);
    std.mem.writeInt(u32, bytes[4..8], 8, .little);
    std.mem.writeInt(u16, bytes[8..10], @intCast(entry_count), .little);
    const IfdEntry = struct { tag: u16, kind: u16, count: u32, value: u32 };
    const entries = [_]IfdEntry{
        .{ .tag = 256, .kind = 3, .count = 1, .value = source.width },
        .{ .tag = 257, .kind = 3, .count = 1, .value = source.height },
        .{ .tag = 258, .kind = 3, .count = 4, .value = bits_offset },
        .{ .tag = 259, .kind = 3, .count = 1, .value = 1 },
        .{ .tag = 262, .kind = 3, .count = 1, .value = 2 },
        .{ .tag = 273, .kind = 4, .count = 1, .value = pixel_offset },
        .{ .tag = 277, .kind = 3, .count = 1, .value = 4 },
        .{ .tag = 278, .kind = 4, .count = 1, .value = source.height },
        .{ .tag = 279, .kind = 4, .count = 1, .value = @intCast(data_size) },
        .{ .tag = 284, .kind = 3, .count = 1, .value = 1 },
        .{ .tag = 338, .kind = 3, .count = 1, .value = 2 },
    };
    var offset: usize = 10;
    for (entries) |entry| {
        std.mem.writeInt(u16, bytes[offset..][0..2], entry.tag, .little);
        std.mem.writeInt(u16, bytes[offset + 2 ..][0..2], entry.kind, .little);
        std.mem.writeInt(u32, bytes[offset + 4 ..][0..4], entry.count, .little);
        if (entry.kind == 3 and entry.count == 1) {
            std.mem.writeInt(u16, bytes[offset + 8 ..][0..2], @truncate(entry.value), .little);
        } else {
            std.mem.writeInt(u32, bytes[offset + 8 ..][0..4], entry.value, .little);
        }
        offset += 12;
    }
    std.mem.writeInt(u32, bytes[offset..][0..4], 0, .little);
    for (0..4) |index| std.mem.writeInt(u16, bytes[bits_offset + index * 2 ..][0..2], 8, .little);
    for (0..@as(usize, source.height)) |y| for (0..@as(usize, source.width)) |x| {
        const pixel = source.get(@intCast(x), @intCast(y));
        const position = @as(usize, pixel_offset) + y * row_bytes + x * 4;
        bytes[position] = pixel.red;
        bytes[position + 1] = pixel.green;
        bytes[position + 2] = pixel.blue;
        bytes[position + 3] = pixel.alpha;
    };
    return bytes;
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Surface {
    if (bytes.len > max_file_size) return error.TiffTooLarge;
    if (!isTiff(bytes)) return error.InvalidTiffHeader;
    const order: ByteOrder = if (bytes[0] == 'I') .little else .big;
    var base = Reader{ .bytes = bytes, .order = order, .offset = 4 };
    const ifd_offset = try base.readU32();
    var ifd = try base.at(ifd_offset);
    const entry_count = try ifd.readU16();
    if (entry_count == 0 or entry_count > max_ifd_entries) return error.InvalidTiff;
    var entries: std.ArrayList(Entry) = .empty;
    defer entries.deinit(allocator);
    for (0..entry_count) |_| {
        const tag = try ifd.readU16();
        const kind_number = try ifd.readU16();
        const kind = std.enums.fromInt(Type, kind_number) orelse return error.InvalidTiff;
        const count = try ifd.readU32();
        const value_offset = ifd.offset;
        _ = try ifd.take(4);
        try entries.append(allocator, .{ .tag = tag, .kind = kind, .count = count, .value_offset = value_offset });
    }

    var width: u32 = 0;
    var height: u32 = 0;
    var bits: [8]u32 = @splat(1);
    var bits_count: usize = 0;
    var samples: u32 = 1;
    var compression: Compression = .none;
    var photometric: Photometric = .black_is_zero;
    var orientation: u32 = 1;
    var rows_per_strip: u32 = 0;
    var predictor: u32 = 1;
    var planar: u32 = 1;
    var extra_samples: [8]u32 = @splat(0);
    var extra_count: usize = 0;
    var palette: []u32 = &.{};
    var strip_offsets: []u32 = &.{};
    var strip_counts: []u32 = &.{};
    var tile_width: u32 = 0;
    var tile_length: u32 = 0;
    var tile_offsets: []u32 = &.{};
    var tile_counts: []u32 = &.{};
    defer if (palette.len != 0) allocator.free(palette);
    defer if (strip_offsets.len != 0) allocator.free(strip_offsets);
    defer if (strip_counts.len != 0) allocator.free(strip_counts);
    defer if (tile_offsets.len != 0) allocator.free(tile_offsets);
    defer if (tile_counts.len != 0) allocator.free(tile_counts);

    for (entries.items) |entry| {
        const tag: Tag = std.enums.fromInt(Tag, entry.tag) orelse continue;
        switch (tag) {
            .image_width => width = try entry.firstInteger(base),
            .image_length => height = try entry.firstInteger(base),
            .bits_per_sample => {
                const values = try entry.integersInto(base, &bits);
                bits_count = values.len;
            },
            .compression => compression = std.enums.fromInt(Compression, @as(u16, @truncate(try entry.firstInteger(base)))) orelse return error.UnsupportedTiffCompression,
            .photometric => photometric = std.enums.fromInt(Photometric, @as(u16, @truncate(try entry.firstInteger(base)))) orelse return error.UnsupportedTiff,
            .samples_per_pixel => samples = try entry.firstInteger(base),
            .rows_per_strip => rows_per_strip = try entry.firstInteger(base),
            .predictor => predictor = try entry.firstInteger(base),
            .planar_configuration => planar = try entry.firstInteger(base),
            .orientation => orientation = try entry.firstInteger(base),
            .extra_samples => {
                const values = try entry.integersInto(base, &extra_samples);
                extra_count = values.len;
            },
            .sample_format => {
                var formats: [8]u32 = @splat(1);
                const values = try entry.integersInto(base, &formats);
                for (values) |format| if (format != 1) return error.UnsupportedTiffSampleFormat;
            },
            .color_map => palette = try entry.integers(base, allocator),
            .strip_offsets => strip_offsets = try entry.integers(base, allocator),
            .strip_byte_counts => strip_counts = try entry.integers(base, allocator),
            .tile_width => tile_width = try entry.firstInteger(base),
            .tile_length => tile_length = try entry.firstInteger(base),
            .tile_offsets => tile_offsets = try entry.integers(base, allocator),
            .tile_byte_counts => tile_counts = try entry.integers(base, allocator),
        }
    }
    if (width == 0 or height == 0) return error.InvalidTiff;
    try validateDimensions(width, height);
    if (samples == 0 or samples > 8 or planar != 1) return error.UnsupportedTiff;
    if (tile_offsets.len != 0) return error.UnsupportedTiffTiles;
    if (strip_offsets.len == 0 or strip_offsets.len != strip_counts.len) return error.InvalidTiffStrips;
    if (photometric == .palette and palette.len == 0) return error.InvalidTiff;
    if (rows_per_strip == 0 or rows_per_strip > height) rows_per_strip = height;

    const bits_per_sample: u32 = bits[0];
    for (bits[0..@min(bits_count, samples)]) |value| {
        if (value != bits_per_sample) return error.UnsupportedTiff;
    }
    const wide = bits_per_sample == 8 or bits_per_sample == 16;
    if (!wide and (bits_per_sample != 1 and bits_per_sample != 2 and bits_per_sample != 4 or samples != 1)) return error.UnsupportedTiff;
    if (predictor == 2 and !wide) return error.UnsupportedTiff;
    const bytes_per_sample: usize = if (wide) bits_per_sample / 8 else 1;

    var has_alpha = false;
    for (extra_samples[0..extra_count]) |value| if (value == 1 or value == 2) {
        has_alpha = true;
    };
    const channels: usize = samples;
    const row_bits = std.math.mul(usize, width, channels * bits_per_sample) catch return error.TiffTooLarge;
    const row_bytes_final = (row_bits + 7) / 8;
    const strip_bytes = std.math.mul(usize, row_bytes_final, rows_per_strip) catch return error.TiffTooLarge;
    if (strip_bytes > max_value_bytes) return error.TiffTooLarge;

    const raw = try allocator.alloc(u8, strip_bytes);
    defer allocator.free(raw);
    var result = try Surface.init(allocator, width, height);
    errdefer result.deinit();

    const rows_per_strip_actual: u32 = rows_per_strip;
    const strips_per_plane: usize = std.math.divCeil(usize, height, rows_per_strip_actual) catch unreachable;
    if (strip_offsets.len < strips_per_plane) return error.InvalidTiffStrips;
    var row: u32 = 0;
    for (0..strips_per_plane) |strip_index| {
        const rows_in_strip: usize = @min(rows_per_strip_actual, height - row);
        const expected = rows_in_strip * row_bytes_final;
        const offset = strip_offsets[strip_index];
        const count = strip_counts[strip_index];
        if (offset > bytes.len or count > bytes.len - offset) return error.TruncatedTiff;
        const source = bytes[offset..][0..count];
        const target = raw[0..expected];
        switch (compression) {
            .none => {
                if (source.len != expected) return error.InvalidTiffStrips;
                @memcpy(target, source);
            },
            .lzw => try decodeLzw(source, target),
            .pack_bits => try unpackBits(source, target),
        }
        for (0..rows_in_strip) |strip_row| {
            const row_start = strip_row * row_bytes_final;
            const source_row = raw[row_start..][0..row_bytes_final];
            if (predictor == 2) horizontalPredictor(@constCast(source_row), bytes_per_sample, channels, base.order);
            for (0..width) |column| {
                var values: [8]u16 = @splat(0);
                for (0..channels) |channel| {
                    const index = column * channels + channel;
                    values[channel] = sampleAt(source_row, index, bits_per_sample, base.order);
                }
                const pixel = try colorAt(photometric, &values, channels, has_alpha, bits_per_sample, palette);
                const destination = try orient(orientation, column, row + @as(u32, @intCast(strip_row)), width, height);
                try result.set(@intCast(destination.horizontal), @intCast(destination.vertical), pixel);
            }
        }
        row += @intCast(rows_in_strip);
    }
    return result;
}

const Point = struct { horizontal: u32, vertical: u32 };

fn sampleAt(row: []const u8, index: usize, bits: u32, order: ByteOrder) u16 {
    return switch (bits) {
        16 => std.mem.readInt(u16, row[index * 2 ..][0..2], endian(order)),
        8 => row[index],
        else => blk: {
            const bit = index * bits;
            const shift: u3 = @intCast(8 - bits - bit % 8);
            break :blk (row[bit / 8] >> shift) & ((@as(u16, 1) << @intCast(bits)) - 1);
        },
    };
}

fn to8(value: u16, bits: u32) u8 {
    return switch (bits) {
        16 => @truncate(value >> 8),
        8 => @truncate(value),
        else => @intCast(@as(u32, value) * 255 / ((@as(u32, 1) << @intCast(bits)) - 1)),
    };
}

fn orient(mode: u32, column: usize, row: u32, width: u32, height: u32) !Point {
    const last_column: u32 = @intCast(width - 1);
    const last_row: u32 = height - 1;
    return switch (mode) {
        1 => .{ .horizontal = @intCast(column), .vertical = row },
        2 => .{ .horizontal = last_column - @as(u32, @intCast(column)), .vertical = row },
        3 => .{ .horizontal = last_column - @as(u32, @intCast(column)), .vertical = last_row - row },
        4 => .{ .horizontal = @intCast(column), .vertical = last_row - row },
        5 => .{ .horizontal = row, .vertical = @intCast(column) },
        6 => .{ .horizontal = last_row - row, .vertical = @intCast(column) },
        7 => .{ .horizontal = row, .vertical = last_column - @as(u32, @intCast(column)) },
        8 => .{ .horizontal = last_row - row, .vertical = last_column - @as(u32, @intCast(column)) },
        else => error.UnsupportedTiffOrientation,
    };
}

fn colorAt(photometric: Photometric, values: *const [8]u16, channels: usize, has_alpha: bool, bits: u32, palette: []const u32) !Color {
    const alpha: u8 = if (has_alpha and channels >= 2) to8(values[channels - 1], bits) else 255;
    return switch (photometric) {
        .black_is_zero => blk: {
            const value = to8(values[0], bits);
            break :blk Color.rgba(value, value, value, alpha);
        },
        .white_is_zero => blk: {
            const maximum: u16 = @intCast((@as(u32, 1) << @intCast(bits)) - 1);
            const value = to8(maximum - values[0], bits);
            break :blk Color.rgba(value, value, value, alpha);
        },
        .rgb => Color.rgba(to8(values[0], bits), to8(values[1], bits), to8(values[2], bits), alpha),
        .palette => blk: {
            const index = values[0];
            const entries = palette.len / 3;
            if (index >= entries) return error.InvalidTiff;
            break :blk Color.rgba(@truncate(palette[index] >> 8), @truncate(palette[entries + index] >> 8), @truncate(palette[entries * 2 + index] >> 8), 255);
        },
        .transparency_mask => Color.transparent,
    };
}

fn horizontalPredictor(target: []u8, bytes_per_sample: usize, channels: usize, order: ByteOrder) void {
    const stride = bytes_per_sample * channels;
    var offset: usize = 0;
    while (offset < target.len) : (offset += stride) {
        if (offset < stride) continue;
        var channel: usize = 0;
        while (channel < channels) : (channel += 1) {
            const index = offset + channel * bytes_per_sample;
            if (bytes_per_sample == 1) {
                target[index] +%= target[index -% stride];
            } else {
                const current = std.mem.readInt(u16, target[index..][0..2], endian(order));
                const left = std.mem.readInt(u16, target[index - stride ..][0..2], endian(order));
                std.mem.writeInt(u16, target[index..][0..2], current +% left, endian(order));
            }
        }
    }
}

fn unpackBits(source: []const u8, target: []u8) !void {
    var input: usize = 0;
    var output: usize = 0;
    while (input < source.len) {
        const control: i8 = @bitCast(source[input]);
        input += 1;
        if (control >= 0) {
            const count: usize = @as(usize, @intCast(control)) + 1;
            if (count > source.len - input or count > target.len - output) return error.InvalidTiffPackBits;
            @memcpy(target[output..][0..count], source[input..][0..count]);
            input += count;
            output += count;
        } else if (control != -128) {
            const count: usize = @as(usize, @intCast(-@as(i16, control))) + 1;
            if (input >= source.len or count > target.len - output) return error.InvalidTiffPackBits;
            @memset(target[output..][0..count], source[input]);
            input += 1;
            output += count;
        }
    }
    if (output != target.len) return error.InvalidTiffPackBits;
}

fn decodeLzw(source: []const u8, target: []u8) !void {
    var prefix: [4096]u16 = undefined;
    var suffix: [4096]u8 = undefined;
    var stack: [4096]u8 = undefined;
    var next_code: u16 = 258;
    var code_size: u5 = 9;
    var previous: ?u16 = null;
    var input_bit: usize = 0;
    var written: usize = 0;

    while (written < target.len) {
        if (input_bit + code_size > source.len * 8) return error.TruncatedTiffLzw;
        var code: u16 = 0;
        for (0..code_size) |_| {
            const byte = source[input_bit / 8];
            const bit = 7 - input_bit % 8;
            code = (code << 1) | @as(u16, (byte >> @intCast(bit)) & 1);
            input_bit += 1;
        }

        if (code == 256) {
            next_code = 258;
            code_size = 9;
            previous = null;
            continue;
        }
        if (code == 257) break;

        var stack_len: usize = 0;
        var first: u8 = undefined;
        if (code < next_code) {
            var current = code;
            while (current >= 258) {
                if (current >= next_code or stack_len >= stack.len) return error.InvalidTiffLzw;
                stack[stack_len] = suffix[current];
                stack_len += 1;
                current = prefix[current];
            }
            if (current >= 256) return error.InvalidTiffLzw;
            first = @intCast(current);
            stack[stack_len] = first;
            stack_len += 1;
        } else if (code == next_code and previous != null) {
            var current = previous.?;
            while (current >= 258) {
                if (current >= next_code or stack_len >= stack.len - 1) return error.InvalidTiffLzw;
                stack[stack_len] = suffix[current];
                stack_len += 1;
                current = prefix[current];
            }
            if (current >= 256) return error.InvalidTiffLzw;
            first = @intCast(current);
            stack[stack_len] = first;
            stack_len += 1;
            stack[stack_len] = first;
            stack_len += 1;
        } else return error.InvalidTiffLzw;

        while (stack_len != 0) {
            if (written == target.len) return error.InvalidTiffLzw;
            stack_len -= 1;
            target[written] = stack[stack_len];
            written += 1;
        }

        if (previous) |previous_code| {
            if (next_code < 4096) {
                prefix[next_code] = previous_code;
                suffix[next_code] = first;
                next_code += 1;
                if (code_size < 12 and next_code == (@as(u16, 1) << @as(u4, @intCast(code_size))) - 1) code_size += 1;
            }
        }
        previous = code;
    }
    if (written != target.len) return error.InvalidTiffLzw;
}

const TestWriter = struct {
    bytes: std.ArrayList(u8) = .empty,
    big_endian: bool = false,

    fn writeU16(self: *TestWriter, allocator: Allocator, value: u16) !void {
        var buffer: [2]u8 = undefined;
        std.mem.writeInt(u16, &buffer, value, if (self.big_endian) .big else .little);
        try self.bytes.appendSlice(allocator, &buffer);
    }

    fn writeU32(self: *TestWriter, allocator: Allocator, value: u32) !void {
        var buffer: [4]u8 = undefined;
        std.mem.writeInt(u32, &buffer, value, if (self.big_endian) .big else .little);
        try self.bytes.appendSlice(allocator, &buffer);
    }
};

const TestEntry = struct { tag: u16, kind: u16, count: u32, value: u32 };

/// Builds a single-strip, single-IFD TIFF with `pixels` as the strip data.
fn buildTiff(allocator: Allocator, width: u32, height: u32, entries: []const TestEntry, pixels: []const u8) ![]u8 {
    var writer = TestWriter{};
    defer writer.bytes.deinit(allocator);
    try writer.bytes.appendSlice(allocator, if (writer.big_endian) "MM" else "II");
    try writer.writeU16(allocator, 42);
    try writer.writeU32(allocator, 8);
    try writer.writeU16(allocator, @intCast(entries.len));
    const ifd_end = 8 + 2 + entries.len * 12 + 4;
    var extra_data_size: usize = 0;
    for (entries) |entry| if (entry.tag == 258 and entry.kind == 3 and entry.count > 2) {
        extra_data_size += @as(usize, entry.count) * 2;
    };
    const pixel_offset: u32 = @intCast(ifd_end + extra_data_size);
    for (entries) |entry| {
        try writer.writeU16(allocator, entry.tag);
        try writer.writeU16(allocator, entry.kind);
        try writer.writeU32(allocator, entry.count);
        const value: u32 = switch (entry.tag) {
            256 => width,
            257 => height,
            273 => pixel_offset,
            279 => @intCast(pixels.len),
            258 => if (entry.count > 2) @intCast(ifd_end) else entry.value,
            else => entry.value,
        };
        if (entry.kind == 3 and entry.count <= 2) {
            try writer.writeU16(allocator, @truncate(value));
            try writer.writeU16(allocator, if (entry.count == 2) @truncate(entry.value) else 0);
        } else {
            try writer.writeU32(allocator, value);
        }
    }
    try writer.writeU32(allocator, 0);
    for (entries) |entry| if (entry.tag == 258 and entry.kind == 3 and entry.count > 2) {
        for (0..entry.count) |_| try writer.writeU16(allocator, @truncate(entry.value));
    };
    try writer.bytes.appendSlice(allocator, pixels);
    return writer.bytes.toOwnedSlice(allocator);
}

test "TIFF imports 8-bit RGB strips with horizontal prediction" {
    const entries = [_]TestEntry{
        .{ .tag = 256, .kind = 3, .count = 1, .value = 0 },
        .{ .tag = 257, .kind = 3, .count = 1, .value = 0 },
        .{ .tag = 258, .kind = 3, .count = 3, .value = 8 },
        .{ .tag = 259, .kind = 3, .count = 1, .value = 1 },
        .{ .tag = 262, .kind = 3, .count = 1, .value = 2 },
        .{ .tag = 273, .kind = 4, .count = 1, .value = 0 },
        .{ .tag = 277, .kind = 3, .count = 1, .value = 3 },
        .{ .tag = 278, .kind = 3, .count = 1, .value = 2 },
        .{ .tag = 279, .kind = 4, .count = 1, .value = 0 },
        .{ .tag = 317, .kind = 3, .count = 1, .value = 2 },
    };
    // Two rows of two RGB pixels, horizontally differenced.
    const pixels = [_]u8{ 10, 20, 30, 5, 5, 5, 1, 2, 3, 4, 4, 4 };
    const bytes = try buildTiff(std.testing.allocator, 2, 2, &entries, &pixels);
    defer std.testing.allocator.free(bytes);
    var surface = try decode(std.testing.allocator, bytes);
    defer surface.deinit();
    try std.testing.expectEqual(@as(u32, 2), surface.width);
    try std.testing.expectEqual(@as(u32, 2), surface.height);
    try std.testing.expect(surface.get(0, 0).eql(.{ .red = 10, .green = 20, .blue = 30, .alpha = 255 }));
    try std.testing.expect(surface.get(1, 0).eql(.{ .red = 15, .green = 25, .blue = 35, .alpha = 255 }));
    try std.testing.expect(surface.get(0, 1).eql(.{ .red = 1, .green = 2, .blue = 3, .alpha = 255 }));
    try std.testing.expect(surface.get(1, 1).eql(.{ .red = 5, .green = 6, .blue = 7, .alpha = 255 }));
}

test "TIFF imports packbits RGBA and applies orientation" {
    const entries = [_]TestEntry{
        .{ .tag = 256, .kind = 3, .count = 1, .value = 0 },
        .{ .tag = 257, .kind = 3, .count = 1, .value = 0 },
        .{ .tag = 258, .kind = 3, .count = 4, .value = 8 },
        .{ .tag = 259, .kind = 3, .count = 1, .value = 32773 },
        .{ .tag = 262, .kind = 3, .count = 1, .value = 2 },
        .{ .tag = 273, .kind = 4, .count = 1, .value = 0 },
        .{ .tag = 274, .kind = 3, .count = 1, .value = 3 },
        .{ .tag = 277, .kind = 3, .count = 1, .value = 4 },
        .{ .tag = 278, .kind = 3, .count = 1, .value = 1 },
        .{ .tag = 279, .kind = 4, .count = 1, .value = 0 },
        .{ .tag = 338, .kind = 3, .count = 1, .value = 1 },
    };
    // One RGBA pixel, PackBits literal run of 4 bytes.
    const pixels = [_]u8{ 3, 100, 50, 25, 200 };
    const bytes = try buildTiff(std.testing.allocator, 1, 1, &entries, &pixels);
    defer std.testing.allocator.free(bytes);
    var surface = try decode(std.testing.allocator, bytes);
    defer surface.deinit();
    try std.testing.expect(surface.get(0, 0).eql(.{ .red = 100, .green = 50, .blue = 25, .alpha = 200 }));
}

test "TIFF decodes MSB-first LZW strips" {
    const entries = [_]TestEntry{
        .{ .tag = 256, .kind = 3, .count = 1, .value = 1 },
        .{ .tag = 257, .kind = 3, .count = 1, .value = 1 },
        .{ .tag = 258, .kind = 3, .count = 1, .value = 8 },
        .{ .tag = 259, .kind = 3, .count = 1, .value = 5 },
        .{ .tag = 262, .kind = 3, .count = 1, .value = 1 },
        .{ .tag = 273, .kind = 4, .count = 1, .value = 0 },
        .{ .tag = 278, .kind = 3, .count = 1, .value = 1 },
        .{ .tag = 279, .kind = 4, .count = 1, .value = 0 },
    };
    const pixels = [_]u8{ 0x80, 0x10, 0x60, 0x20 };
    const bytes = try buildTiff(std.testing.allocator, 1, 1, &entries, &pixels);
    defer std.testing.allocator.free(bytes);
    var surface = try decode(std.testing.allocator, bytes);
    defer surface.deinit();
    try std.testing.expect(surface.get(0, 0).eql(.{ .red = 65, .green = 65, .blue = 65, .alpha = 255 }));
}

test "TIFF rejects truncated and unsupported input" {
    try std.testing.expectError(error.TruncatedTiff, decode(std.testing.allocator, "II*\x00\x08\x00\x00\x00"));
    const entries = [_]TestEntry{
        .{ .tag = 256, .kind = 3, .count = 1, .value = 0 },
        .{ .tag = 257, .kind = 3, .count = 1, .value = 0 },
        .{ .tag = 259, .kind = 3, .count = 1, .value = 7 },
        .{ .tag = 273, .kind = 4, .count = 1, .value = 0 },
        .{ .tag = 279, .kind = 4, .count = 1, .value = 0 },
    };
    const bytes = try buildTiff(std.testing.allocator, 1, 1, &entries, &.{ 0, 0, 0 });
    defer std.testing.allocator.free(bytes);
    try std.testing.expectError(error.UnsupportedTiffCompression, decode(std.testing.allocator, bytes));
}

test "TIFF encodes 8-bit RGBA and round trips" {
    var image = try Surface.init(std.testing.allocator, 3, 2);
    defer image.deinit();
    try image.set(0, 0, Color.rgba(10, 20, 30, 40));
    try image.set(2, 1, Color.rgba(200, 150, 100, 255));
    const bytes = try encode(std.testing.allocator, image);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(isTiff(bytes));
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(image.width, decoded.width);
    try std.testing.expectEqual(image.height, decoded.height);
    try std.testing.expect(decoded.get(0, 0).eql(image.get(0, 0)));
    try std.testing.expect(decoded.get(2, 1).eql(image.get(2, 1)));
    try std.testing.expect(decoded.get(1, 0).eql(Color.transparent));
}
