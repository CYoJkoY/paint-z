const std = @import("std");
const Allocator = std.mem.Allocator;
const Surface = @import("surface.zig").Surface;
const Color = @import("color.zig").Color;

pub const max_frames = 1024;
pub const max_file_size = 256 * 1024 * 1024;
const max_extension = 1024 * 1024;

pub const Frame = struct {
    pixels: Surface,
    delay: u16,

    pub fn deinit(self: *Frame, allocator: Allocator) void {
        self.pixels.deinit();
        _ = allocator;
    }
};

pub const Animation = struct {
    frames: std.ArrayList(Frame) = .empty,

    pub fn deinit(self: *Animation, allocator: Allocator) void {
        for (self.frames.items) |*frame| frame.deinit(allocator);
        self.frames.deinit(allocator);
    }
};

pub fn isGif(bytes: []const u8) bool {
    return bytes.len >= 6 and (std.mem.startsWith(u8, bytes, "GIF87a") or std.mem.startsWith(u8, bytes, "GIF89a"));
}

const Reader = struct {
    bytes: []const u8,
    offset: usize = 0,

    fn byte(self: *Reader) !u8 {
        if (self.offset >= self.bytes.len) return error.TruncatedGif;
        const value = self.bytes[self.offset];
        self.offset += 1;
        return value;
    }

    fn short(self: *Reader) !u16 {
        const low = try self.byte();
        return @as(u16, low) | (@as(u16, try self.byte()) << 8);
    }

    fn take(self: *Reader, count: usize) ![]const u8 {
        if (count > self.bytes.len - self.offset) return error.TruncatedGif;
        const value = self.bytes[self.offset..][0..count];
        self.offset += count;
        return value;
    }

    fn subBlocks(self: *Reader, allocator: Allocator) ![]u8 {
        var data: std.ArrayList(u8) = .empty;
        defer data.deinit(allocator);
        while (true) {
            const size = try self.byte();
            if (size == 0) break;
            try data.appendSlice(allocator, try self.take(size));
            if (data.items.len > max_file_size) return error.GifTooLarge;
        }
        return data.toOwnedSlice(allocator);
    }

    fn skipSubBlocks(self: *Reader) !void {
        while (true) {
            const size = try self.byte();
            if (size == 0) return;
            _ = try self.take(size);
        }
    }
};

pub const Lzw = struct {
    prefix: [4096]u16 = undefined,
    suffix: [4096]u8 = undefined,
    first: [4096]u8 = undefined,

    pub fn decode(self: *Lzw, compressed: []const u8, minimum: u8, output: []u8) !void {
        if (minimum < 2 or minimum > 8) return error.InvalidGifCodeSize;
        const clear: u16 = @as(u16, 1) << @intCast(minimum);
        const end = clear + 1;
        for (0..clear) |index| {
            self.prefix[index] = 0;
            self.suffix[index] = @intCast(index);
            self.first[index] = @intCast(index);
        }
        var next: u16 = end + 1;
        var code_size: u5 = @intCast(minimum + 1);
        var previous: ?u16 = null;
        var written: usize = 0;
        var bit: usize = 0;
        var stack: [4096]u8 = undefined;
        while (written < output.len) {
            if (bit + code_size > compressed.len * 8) return error.TruncatedGif;
            var code: u16 = 0;
            for (0..code_size) |index| {
                const position = bit + index;
                if (compressed[position / 8] & (@as(u8, 1) << @intCast(position % 8)) != 0) code |= @as(u16, 1) << @intCast(index);
            }
            bit += code_size;
            if (code == clear) {
                next = end + 1;
                code_size = @intCast(minimum + 1);
                previous = null;
                continue;
            }
            if (code == end) break;
            if (code < clear) {
                output[written] = @intCast(code);
                written += 1;
                if (previous) |old| {
                    if (next < 4096) {
                        self.prefix[next] = old;
                        self.suffix[next] = @intCast(code);
                        self.first[next] = self.first[old];
                        next += 1;
                        if (next == (@as(u16, 1) << @intCast(code_size)) and code_size < 12) code_size += 1;
                    }
                }
                previous = code;
                continue;
            }
            if (code > next or code >= 4096) return error.InvalidGifCode;
            const old = previous orelse return error.InvalidGifCode;
            var length: usize = 0;
            var current = if (code == next) old else code;
            const special_case = code == next;
            while (current >= clear) {
                stack[length] = self.suffix[current];
                length += 1;
                current = self.prefix[current];
            }
            stack[length] = @intCast(current);
            length += 1;
            if (special_case) {
                stack[length] = self.first[old];
                length += 1;
            }
            if (length > output.len - written) return error.InvalidGifData;
            for (0..length) |index| output[written + index] = stack[length - 1 - index];
            written += length;
            if (next < 4096) {
                self.prefix[next] = old;
                self.suffix[next] = output[written - length];
                self.first[next] = self.first[old];
                next += 1;
                if (next == (@as(u16, 1) << @intCast(code_size)) and code_size < 12) code_size += 1;
            }
            previous = code;
        }
        if (written != output.len) return error.InvalidGifData;
    }
};

const Disposal = enum { unspecified, keep, background, previous };

pub fn decodeAnimation(allocator: Allocator, bytes: []const u8) !Animation {
    if (bytes.len > max_file_size) return error.GifTooLarge;
    if (!isGif(bytes)) return error.InvalidGif;
    var reader = Reader{ .bytes = bytes, .offset = 6 };
    const width = try reader.short();
    const height = try reader.short();
    if (width == 0 or height == 0) return error.InvalidGif;
    try @import("surface.zig").validateDimensions(width, height);
    const screen_flags = try reader.byte();
    _ = try reader.byte();
    _ = try reader.byte();
    var global_palette: [256]Color = @splat(.transparent);
    var global_length: usize = 0;
    if (screen_flags & 0x80 != 0) {
        global_length = @as(usize, 2) << @intCast(screen_flags & 7);
        const table = try reader.take(global_length * 3);
        for (0..global_length) |index|
            global_palette[index] = .{ .red = table[index * 3], .green = table[index * 3 + 1], .blue = table[index * 3 + 2], .alpha = 255 };
    }
    var animation = Animation{};
    errdefer animation.deinit(allocator);
    var canvas = try Surface.init(allocator, width, height);
    defer canvas.deinit();
    var transparent: ?u8 = null;
    var disposal: Disposal = .unspecified;
    var delay: u16 = 0;
    while (reader.offset < bytes.len) {
        switch (try reader.byte()) {
            0x21 => {
                const label = try reader.byte();
                if (label == 0xf9) {
                    const size = try reader.byte();
                    if (size != 4) return error.InvalidGif;
                    const flags = try reader.byte();
                    delay = try reader.short();
                    const index = try reader.byte();
                    if (try reader.byte() != 0) return error.InvalidGif;
                    disposal = switch ((flags >> 2) & 3) {
                        1 => .keep,
                        2 => .background,
                        3 => .previous,
                        else => .unspecified,
                    };
                    transparent = if (flags & 1 != 0) index else null;
                } else if (label == 0xff) {
                    const size = try reader.byte();
                    _ = try reader.take(size);
                    try reader.skipSubBlocks();
                } else {
                    if (label == 0x01) {
                        const size = try reader.byte();
                        if (size > max_extension) return error.InvalidGif;
                        _ = try reader.take(size);
                    }
                    try reader.skipSubBlocks();
                }
            },
            0x2c => {
                const left = try reader.short();
                const top = try reader.short();
                const frame_width = try reader.short();
                const frame_height = try reader.short();
                if (frame_width == 0 or frame_height == 0 or left + frame_width > width or top + frame_height > height) return error.InvalidGif;
                const frame_flags = try reader.byte();
                var palette = global_palette;
                var palette_length = global_length;
                if (frame_flags & 0x80 != 0) {
                    palette_length = @as(usize, 2) << @intCast(frame_flags & 7);
                    const table = try reader.take(palette_length * 3);
                    for (0..palette_length) |index|
                        palette[index] = .{ .red = table[index * 3], .green = table[index * 3 + 1], .blue = table[index * 3 + 2], .alpha = 255 };
                }
                if (palette_length == 0) return error.InvalidGif;
                const interlaced = frame_flags & 0x40 != 0;
                const minimum = try reader.byte();
                const compressed = try reader.subBlocks(allocator);
                defer allocator.free(compressed);
                const indices = try allocator.alloc(u8, @as(usize, frame_width) * frame_height);
                defer allocator.free(indices);
                var lzw = Lzw{};
                try lzw.decode(compressed, minimum, indices);
                var previous: ?Surface = if (disposal == .previous) try canvas.clone() else null;
                defer if (previous) |*pixels| pixels.deinit();
                var row_order: usize = 0;
                while (row_order < frame_height) : (row_order += 1) {
                    const row = if (!interlaced) row_order else interlacedRow(row_order, frame_height);
                    for (0..frame_width) |column| {
                        const index = indices[row * frame_width + column];
                        if (transparent != null and index == transparent.?) continue;
                        var color = if (index < palette_length) palette[index] else Color.transparent;
                        color.alpha = 255;
                        try canvas.set(@intCast(left + column), @intCast(top + row), color);
                    }
                }
                if (animation.frames.items.len >= max_frames) return error.TooManyGifFrames;
                try animation.frames.ensureUnusedCapacity(allocator, 1);
                animation.frames.appendAssumeCapacity(.{ .pixels = try canvas.clone(), .delay = delay });
                if (previous) |*pixels| std.mem.swap(Surface, &canvas, pixels);
                if (disposal == .background) for (0..frame_height) |row| for (0..frame_width) |column| {
                    try canvas.set(@intCast(left + column), @intCast(top + row), .transparent);
                };
                transparent = null;
                disposal = .unspecified;
                delay = 0;
            },
            0x3b => break,
            else => return error.InvalidGif,
        }
    }
    if (animation.frames.items.len == 0) return error.InvalidGif;
    return animation;
}

fn interlacedRow(order: usize, height: usize) usize {
    const passes = [_][2]usize{ .{ 0, 8 }, .{ 4, 8 }, .{ 2, 4 }, .{ 1, 2 } };
    var remaining = order;
    for (passes) |pass| {
        const count = if (height > pass[0]) (height - pass[0] + pass[1] - 1) / pass[1] else 0;
        if (remaining < count) return pass[0] + remaining * pass[1];
        remaining -= count;
    }
    return height - 1;
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Surface {
    var animation = try decodeAnimation(allocator, bytes);
    defer animation.deinit(allocator);
    return animation.frames.items[0].pixels.clone();
}

const BitWriter = struct {
    bytes: std.ArrayList(u8) = .empty,
    accumulator: u32 = 0,
    bits: u5 = 0,

    fn write(self: *BitWriter, allocator: Allocator, code: u16, code_size: u5) !void {
        self.accumulator |= @as(u32, code) << self.bits;
        self.bits += code_size;
        while (self.bits >= 8) {
            try self.bytes.append(allocator, @truncate(self.accumulator));
            self.accumulator >>= 8;
            self.bits -= 8;
        }
    }

    fn finish(self: *BitWriter, allocator: Allocator) !void {
        if (self.bits > 0) try self.bytes.append(allocator, @truncate(self.accumulator));
        self.accumulator = 0;
        self.bits = 0;
    }
};

fn lzwEncode(allocator: Allocator, indices: []const u8, minimum: u8) ![]u8 {
    const clear: u16 = @as(u16, 1) << @intCast(minimum);
    const end = clear + 1;
    var table: std.AutoHashMap(u32, u16) = .init(allocator);
    defer table.deinit();
    var writer = BitWriter{};
    errdefer writer.bytes.deinit(allocator);
    var code_size: u5 = @intCast(minimum + 1);
    var next: u16 = end + 1;
    try writer.write(allocator, clear, code_size);
    if (indices.len == 0) {
        try writer.write(allocator, end, code_size);
        try writer.finish(allocator);
        return writer.bytes.toOwnedSlice(allocator);
    }
    var prefix: u16 = indices[0];
    for (indices[1..]) |value| {
        const key = (@as(u32, prefix) << 8) | value;
        if (table.get(key)) |code| {
            prefix = code;
            continue;
        }
        try writer.write(allocator, prefix, code_size);
        if (next < 4096) {
            try table.put(key, next);
            next += 1;
            if (next > (@as(u16, 1) << @intCast(code_size)) and code_size < 12) code_size += 1;
        } else {
            try writer.write(allocator, clear, code_size);
            table.clearRetainingCapacity();
            next = end + 1;
            code_size = @intCast(minimum + 1);
        }
        prefix = value;
    }
    try writer.write(allocator, prefix, code_size);
    try writer.write(allocator, end, code_size);
    try writer.finish(allocator);
    return writer.bytes.toOwnedSlice(allocator);
}

fn bitsFor(count: usize) u4 {
    var bits: u4 = 1;
    while ((@as(usize, 1) << bits) < count and bits < 8) bits += 1;
    return bits;
}

fn writeSubBlocks(writer: anytype, data: []const u8) !void {
    var offset: usize = 0;
    while (offset < data.len) {
        const count = @min(data.len - offset, 255);
        try writer.writeByte(@intCast(count));
        try writer.writeAll(data[offset..][0..count]);
        offset += count;
    }
    try writer.writeByte(0);
}

pub fn encode(allocator: Allocator, source: Surface) ![]u8 {
    if (source.width > 65535 or source.height > 65535) return error.ImageTooLarge;
    var palette: std.ArrayList(Color) = .empty;
    defer palette.deinit(allocator);
    var indices = try allocator.alloc(u8, @as(usize, source.width) * source.height);
    defer allocator.free(indices);
    var transparent_index: ?u8 = null;
    for (0..source.height) |row| for (0..source.width) |column| {
        const color = source.get(@intCast(column), @intCast(row));
        const index: u8 = if (color.alpha < 128) block: {
            if (transparent_index == null) {
                if (palette.items.len >= 256) return error.TooManyGifColors;
                transparent_index = @intCast(palette.items.len);
                try palette.append(allocator, .transparent);
            }
            break :block transparent_index.?;
        } else opq: {
            const opaque_color = Color{ .red = color.red, .green = color.green, .blue = color.blue, .alpha = 255 };
            for (palette.items, 0..) |entry, existing| if (entry.eql(opaque_color) and (transparent_index == null or existing != transparent_index.?)) {
                break :opq @intCast(existing);
            };
            if (palette.items.len >= 256) return error.TooManyGifColors;
            try palette.append(allocator, opaque_color);
            break :opq @intCast(palette.items.len - 1);
        };
        indices[row * source.width + column] = index;
    };
    if (palette.items.len == 0) try palette.append(allocator, .transparent);
    const table_bits = bitsFor(palette.items.len);
    const table_length: usize = @as(usize, 1) << table_bits;
    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();
    const writer = &output.writer;
    try writer.writeAll("GIF89a");
    try writer.writeInt(u16, @intCast(source.width), .little);
    try writer.writeInt(u16, @intCast(source.height), .little);
    try writer.writeByte(0x80 | ((@as(u8, table_bits) - 1) << 4) | (@as(u8, table_bits) - 1));
    try writer.writeByte(0);
    try writer.writeByte(0);
    for (0..table_length) |index| {
        const color = if (index < palette.items.len) palette.items[index] else Color.transparent;
        try writer.writeAll(&.{ color.red, color.green, color.blue });
    }
    if (transparent_index) |index| {
        try writer.writeAll(&.{ 0x21, 0xf9, 4, 1, 0, 0, index, 0 });
    }
    try writer.writeByte(0x2c);
    try writer.writeInt(u16, 0, .little);
    try writer.writeInt(u16, 0, .little);
    try writer.writeInt(u16, @intCast(source.width), .little);
    try writer.writeInt(u16, @intCast(source.height), .little);
    try writer.writeByte(0);
    const minimum: u8 = @max(2, table_bits);
    try writer.writeByte(minimum);
    const compressed = try lzwEncode(allocator, indices, minimum);
    defer allocator.free(compressed);
    try writeSubBlocks(writer, compressed);
    try writer.writeByte(0x3b);
    return output.toOwnedSlice();
}

pub fn encodeDocument(allocator: Allocator, document: @import("document.zig").Document) ![]u8 {
    if (document.width > 65535 or document.height > 65535) return error.ImageTooLarge;
    var output: std.Io.Writer.Allocating = .init(allocator);
    defer output.deinit();
    const writer = &output.writer;
    try writer.writeAll("GIF89a");
    try writer.writeInt(u16, @intCast(document.width), .little);
    try writer.writeInt(u16, @intCast(document.height), .little);
    try writer.writeAll(&.{ 0x80, 0, 0, 0, 0, 0, 0, 0, 0 });
    if (document.frame_count > 1) try writer.writeAll("\x21\xff\x0bNETSCAPE2.0\x03\x01\x00\x00\x00");
    const indices = try allocator.alloc(u8, @as(usize, document.width) * document.height);
    defer allocator.free(indices);
    for (0..document.frame_count) |frame| {
        var pixels = try document.compositeFrame(frame);
        defer pixels.deinit();
        var palette: [256]Color = @splat(.transparent);
        var exact: std.AutoHashMap(u32, u8) = .init(allocator);
        defer exact.deinit();
        var quantized = false;
        for (indices, 0..) |*index, position| {
            const value = pixels.get(@intCast(position % document.width), @intCast(position / document.width));
            if (value.alpha < 128) {
                index.* = 0;
                continue;
            }
            const key = @as(u32, value.red) << 16 | @as(u32, value.green) << 8 | value.blue;
            if (exact.get(key)) |existing| {
                index.* = existing;
            } else {
                if (exact.count() == 255) {
                    quantized = true;
                    break;
                }
                index.* = @intCast(exact.count() + 1);
                palette[index.*] = value;
                try exact.put(key, index.*);
            }
        }
        if (quantized) {
            for (0..6) |red| for (0..7) |green| for (0..6) |blue| {
                palette[1 + red * 42 + green * 6 + blue] = Color.rgba(@intCast(red * 51), @intCast((green * 255 + 3) / 6), @intCast(blue * 51), 255);
            };
            for (indices, 0..) |*index, position| {
                const value = pixels.get(@intCast(position % document.width), @intCast(position / document.width));
                const red = (@as(u16, value.red) * 5 + 127) / 255;
                const green = (@as(u16, value.green) * 6 + 127) / 255;
                const blue = (@as(u16, value.blue) * 5 + 127) / 255;
                index.* = if (value.alpha < 128) 0 else @intCast(1 + red * 42 + green * 6 + blue);
            }
        }
        const bits = bitsFor(if (quantized) 253 else exact.count() + 1);
        const table_size = @as(usize, 1) << bits;
        try writer.writeAll(&.{ 0x21, 0xf9, 4, 9 });
        try writer.writeInt(u16, document.frame_delays[frame], .little);
        try writer.writeAll(&.{ 0, 0, 0x2c, 0, 0, 0, 0 });
        try writer.writeInt(u16, @intCast(document.width), .little);
        try writer.writeInt(u16, @intCast(document.height), .little);
        try writer.writeByte(0x80 | (@as(u8, bits) - 1));
        for (palette[0..table_size]) |value| try writer.writeAll(&.{ value.red, value.green, value.blue });
        const minimum: u8 = @max(2, bits);
        try writer.writeByte(minimum);
        const compressed = try lzwEncode(allocator, indices, minimum);
        defer allocator.free(compressed);
        try writeSubBlocks(writer, compressed);
    }
    try writer.writeByte(0x3b);
    return output.toOwnedSlice();
}

test "GIF round trips a transparent palette and rejects truncated data" {
    var image = try Surface.init(std.testing.allocator, 5, 4);
    defer image.deinit();
    try image.fill(.{ .red = 20, .green = 40, .blue = 60, .alpha = 255 });
    try image.set(0, 0, .{ .red = 255, .alpha = 255 });
    try image.set(3, 2, .{ .red = 1, .green = 128, .blue = 255, .alpha = 255 });
    try image.set(4, 3, .transparent);
    const bytes = try encode(std.testing.allocator, image);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(isGif(bytes));
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(u32, 5), decoded.width);
    try std.testing.expect(decoded.get(0, 0).eql(.{ .red = 255, .alpha = 255 }));
    try std.testing.expect(decoded.get(3, 2).eql(.{ .red = 1, .green = 128, .blue = 255, .alpha = 255 }));
    try std.testing.expectEqual(@as(u8, 0), decoded.get(4, 3).alpha);
    try std.testing.expect(decoded.get(1, 1).eql(.{ .red = 20, .green = 40, .blue = 60, .alpha = 255 }));
    try std.testing.expectError(error.TruncatedGif, decode(std.testing.allocator, bytes[0 .. bytes.len - 3]));
}

test "GIF decodes an animated file with frame delays" {
    // Pillow-generated 4x4 animation: a red frame, then green pixels over a
    // background-disposed frame, with 10 and 20 centisecond delays.
    const bytes = "\x47\x49\x46\x38\x39\x61\x04\x00\x04\x00\x81\x00\x00\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x21\xff\x0b\x4e\x45\x54\x53\x43\x41\x50\x45\x32\x2e\x30\x03\x01\x00\x00\x00\x21\xf9\x04\x04\x0a\x00\x00\x00\x2c\x00\x00\x00\x00\x04\x00\x04\x00\x00\x08\x09\x00\x01\x08\x1c\x48\xb0\x20\x80\x80\x00\x21\xf9\x04\x09\x14\x00\x02\x00\x2c\x01\x00\x01\x00\x02\x00\x02\x00\x81\xff\x00\x00\x00\xff\x00\x00\x00\x00\x00\x00\x00\x08\x06\x00\x03\x08\x0c\x10\x10\x00\x3b";
    var animation = try decodeAnimation(std.testing.allocator, bytes);
    defer animation.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), animation.frames.items.len);
    try std.testing.expectEqual(@as(u16, 10), animation.frames.items[0].delay);
    try std.testing.expectEqual(@as(u16, 20), animation.frames.items[1].delay);
    try std.testing.expect(animation.frames.items[0].pixels.get(0, 0).eql(.{ .red = 255, .alpha = 255 }));
    try std.testing.expect(animation.frames.items[1].pixels.get(1, 1).eql(.{ .green = 255, .alpha = 255 }));
}
