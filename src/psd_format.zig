const std = @import("std");
const Document = @import("document.zig").Document;
const blend = @import("blend.zig");
const Color = @import("color.zig").Color;
const Allocator = std.mem.Allocator;

const Channel = struct { id: i16, length: u32 };
const SectionKind = enum { normal, group, divider };
const LayerMask = struct { left: i32, top: i32, right: i32, bottom: i32, default: u8, flags: u8 };
const LayerInfo = struct {
    left: i32,
    top: i32,
    right: i32,
    bottom: i32,
    name: []const u8,
    unicode_name: ?[]u8,
    opacity: u8,
    visible: bool,
    mode: blend.Mode,
    channels: []Channel,
    mask: ?LayerMask = null,
    section: SectionKind = .normal,
    clipping: bool = false,
};

const Reader = struct {
    bytes: []const u8,
    offset: usize = 0,

    fn take(self: *Reader, count: usize) ![]const u8 {
        if (self.offset > self.bytes.len or count > self.bytes.len - self.offset) return error.InvalidPsdData;
        const result = self.bytes[self.offset..][0..count];
        self.offset += count;
        return result;
    }

    fn integer(self: *Reader, comptime T: type) !T {
        const bytes = try self.take(@sizeOf(T));
        return std.mem.readInt(T, bytes[0..@sizeOf(T)], .big);
    }

    fn skip(self: *Reader, count: usize) !void {
        _ = try self.take(count);
    }
};

fn signature(reader: *Reader, expected: []const u8) !void {
    if (!std.mem.eql(u8, try reader.take(expected.len), expected)) return error.InvalidPsdData;
}

fn modeFromKey(key: []const u8) !blend.Mode {
    if (std.mem.eql(u8, key, "norm")) return .normal;
    if (std.mem.eql(u8, key, "mul ")) return .multiply;
    if (std.mem.eql(u8, key, "scrn")) return .screen;
    if (std.mem.eql(u8, key, "over")) return .overlay;
    if (std.mem.eql(u8, key, "diff")) return .difference;
    if (std.mem.eql(u8, key, "dark")) return .darken;
    if (std.mem.eql(u8, key, "lite")) return .lighten;
    if (std.mem.eql(u8, key, "hLit")) return .hard_light;
    if (std.mem.eql(u8, key, "sLit")) return .soft_light;
    if (std.mem.eql(u8, key, "idiv")) return .color_burn;
    if (std.mem.eql(u8, key, "div ")) return .color_dodge;
    if (std.mem.eql(u8, key, "pass")) return .normal;
    return error.UnsupportedPsdBlendMode;
}

fn readLayer(allocator: Allocator, reader: *Reader) !LayerInfo {
    const left = try reader.integer(i32);
    const top = try reader.integer(i32);
    const right = try reader.integer(i32);
    const bottom = try reader.integer(i32);
    if (right < left or bottom < top or @as(i64, right) - left > 1_000_000 or @as(i64, bottom) - top > 1_000_000) return error.InvalidPsdLayerBounds;
    const channel_count = try reader.integer(u16);
    if (channel_count > 56) return error.InvalidPsdLayer;
    const channels = try allocator.alloc(Channel, channel_count);
    errdefer allocator.free(channels);
    for (channels) |*channel| {
        channel.id = try reader.integer(i16);
        channel.length = try reader.integer(u32);
        if (channel.length < 2) return error.InvalidPsdChannel;
    }
    try signature(reader, "8BIM");
    const mode = try modeFromKey(try reader.take(4));
    const opacity = try reader.integer(u8);
    const clipping = try reader.integer(u8);
    const flags = try reader.integer(u8);
    try reader.skip(1);
    if (clipping > 1) return error.UnsupportedPsdClipping;
    const extra_length = try reader.integer(u32);
    if (extra_length > reader.bytes.len - reader.offset) return error.InvalidPsdLayer;
    const extra_end = reader.offset + extra_length;
    const mask_length = try reader.integer(u32);
    var mask: ?LayerMask = null;
    if (mask_length != 0) {
        if (mask_length != 20) return error.UnsupportedPsdLayerMask;
        const mask_top = try reader.integer(i32);
        const mask_left = try reader.integer(i32);
        const mask_bottom = try reader.integer(i32);
        const mask_right = try reader.integer(i32);
        const default = try reader.integer(u8);
        const mask_flags = try reader.integer(u8);
        try reader.skip(2);
        if (mask_right < mask_left or mask_bottom < mask_top or @as(i64, mask_right) - mask_left > 1_000_000 or @as(i64, mask_bottom) - mask_top > 1_000_000) return error.InvalidPsdLayerBounds;
        if (mask_flags & 0xf0 != 0) return error.UnsupportedPsdLayerMask;
        mask = .{ .left = mask_left, .top = mask_top, .right = mask_right, .bottom = mask_bottom, .default = default, .flags = mask_flags };
    }
    const ranges_length = try reader.integer(u32);
    if (ranges_length != 0) return error.UnsupportedPsdBlendingRanges;
    try reader.skip(ranges_length);
    const name_length = try reader.integer(u8);
    const name_bytes = try reader.take(name_length);
    if (!std.unicode.utf8ValidateSlice(name_bytes)) return error.InvalidPsdLayerName;
    const padded_name = (1 + @as(usize, name_length) + 3) & ~@as(usize, 3);
    const consumed_name = 1 + @as(usize, name_length);
    try reader.skip(padded_name - consumed_name);
    var unicode_name: ?[]u8 = null;
    var section: SectionKind = .normal;
    errdefer if (unicode_name) |name| allocator.free(name);
    while (reader.offset < extra_end) {
        try signature(reader, "8BIM");
        const key = try reader.take(4);
        const length = try reader.integer(u32);
        const block = try reader.take(length);
        if (length % 2 != 0) try reader.skip(1);
        if (reader.offset > extra_end) return error.InvalidPsdLayer;
        if (std.mem.eql(u8, key, "luni")) {
            var block_reader = Reader{ .bytes = block };
            const units_count = try block_reader.integer(u32);
            if (units_count > (block.len - block_reader.offset) / 2) return error.InvalidPsdLayerName;
            const units = try allocator.alloc(u16, units_count);
            defer allocator.free(units);
            for (units) |*unit| unit.* = try block_reader.integer(u16);
            const decoded = std.unicode.utf16LeToUtf8Alloc(allocator, units) catch return error.InvalidPsdLayerName;
            if (unicode_name) |old| allocator.free(old);
            unicode_name = decoded;
        } else if (std.mem.eql(u8, key, "lsct") or std.mem.eql(u8, key, "lsdk")) {
            var block_reader = Reader{ .bytes = block };
            const section_type = try block_reader.integer(u32);
            section = switch (section_type) {
                0 => .normal,
                1, 2 => .divider,
                3 => .group,
                else => return error.UnsupportedPsdSection,
            };
        }
    }
    if (reader.offset != extra_end) return error.InvalidPsdLayer;
    return .{
        .left = left,
        .top = top,
        .right = right,
        .bottom = bottom,
        .name = name_bytes,
        .unicode_name = unicode_name,
        .opacity = opacity,
        .visible = flags & 2 == 0,
        .mode = mode,
        .channels = channels,
        .mask = mask,
        .section = section,
        .clipping = clipping == 1,
    };
}

fn unpackPackBits(source: []const u8, destination: []u8) !void {
    var input: usize = 0;
    var output: usize = 0;
    while (input < source.len and output < destination.len) {
        const control: i8 = @bitCast(source[input]);
        input += 1;
        if (control >= 0) {
            const count: usize = @intCast(control + 1);
            if (count > source.len - input or count > destination.len - output) return error.InvalidPsdRle;
            @memcpy(destination[output..][0..count], source[input..][0..count]);
            input += count;
            output += count;
        } else if (control != -128) {
            const count: usize = @intCast(1 - @as(i16, control));
            if (input == source.len or count > destination.len - output) return error.InvalidPsdRle;
            @memset(destination[output..][0..count], source[input]);
            input += 1;
            output += count;
        }
    }
    if (output != destination.len or input != source.len) return error.InvalidPsdRle;
}

fn readChannel(reader: *Reader, surface: anytype, info: LayerInfo, channel: Channel, document_width: u32, document_height: u32, depth: u16) !void {
    const data = try reader.take(channel.length);
    var channel_reader = Reader{ .bytes = data };
    const compression = try channel_reader.integer(u16);
    const width: usize = @intCast(info.right - info.left);
    const height: usize = @intCast(info.bottom - info.top);
    if (width == 0 or height == 0) return;
    const pixels = try surface.allocator.alloc(u8, std.math.mul(usize, width, height) catch return error.PsdTooLarge);
    defer surface.allocator.free(pixels);
    const sample_bytes: usize = switch (depth) {
        8 => 1,
        16 => 2,
        else => return error.UnsupportedPsdDepth,
    };
    const row_bytes = std.math.mul(usize, width, sample_bytes) catch return error.PsdTooLarge;
    const row_buffer = try surface.allocator.alloc(u8, row_bytes);
    defer surface.allocator.free(row_buffer);
    if (compression == 0) {
        for (0..height) |row| {
            @memcpy(row_buffer, try channel_reader.take(row_bytes));
            try convertSamples(row_buffer, pixels[row * width ..][0..width], sample_bytes);
        }
    } else if (compression == 1) {
        const lengths = try channel_reader.take(height * 2);
        for (0..height) |row| {
            const length = std.mem.readInt(u16, lengths[row * 2 ..][0..2], .big);
            const compressed_row = try channel_reader.take(length);
            try unpackPackBits(compressed_row, row_buffer);
            try convertSamples(row_buffer, pixels[row * width ..][0..width], sample_bytes);
        }
    } else return error.UnsupportedPsdCompression;
    if (channel_reader.offset != data.len) return error.InvalidPsdChannel;
    if (channel.id != -1 and channel.id != -2 and (channel.id < 0 or channel.id > 2)) return error.UnsupportedPsdChannel;
    // Layer pixels are stored in the layer's own coordinates; the layer
    // rectangle (left/top) is the document-space offset applied at composite
    // time.  The channel data is already local to that rectangle, so only the
    // document-sized surface bounds matter here.
    for (0..height) |row| for (0..width) |column| {
        if (column >= document_width or row >= document_height) continue;
        const old = surface.get(@intCast(column), @intCast(row));
        const value = pixels[row * width + column];
        const color: Color = switch (channel.id) {
            -1 => .{ .red = old.red, .green = old.green, .blue = old.blue, .alpha = value },
            0 => .{ .red = value, .green = old.green, .blue = old.blue, .alpha = old.alpha },
            1 => .{ .red = old.red, .green = value, .blue = old.blue, .alpha = old.alpha },
            2 => .{ .red = old.red, .green = old.green, .blue = value, .alpha = old.alpha },
            else => unreachable,
        };
        try surface.set(@intCast(column), @intCast(row), color);
    };
}

fn convertSamples(source: []const u8, destination: []u8, sample_bytes: usize) !void {
    if (source.len != destination.len * sample_bytes) return error.InvalidPsdChannel;
    if (sample_bytes == 1) {
        @memcpy(destination, source);
        return;
    }
    for (destination, 0..) |*value, index| {
        const sample = std.mem.readInt(u16, source[index * 2 ..][0..2], .big);
        value.* = @intCast((@as(u32, sample) * 255 + 32767) / 65535);
    }
}

fn readMaskChannel(reader: *Reader, allocator: Allocator, info: LayerInfo, channel: Channel, layer: *@import("document.zig").Layer, document_width: u32, document_height: u32, depth: u16) !void {
    const mask = info.mask orelse return error.InvalidPsdLayerMask;
    const data = try reader.take(channel.length);
    var channel_reader = Reader{ .bytes = data };
    const compression = try channel_reader.integer(u16);
    const width: usize = @intCast(mask.right - mask.left);
    const height: usize = @intCast(mask.bottom - mask.top);
    const sample_bytes: usize = switch (depth) {
        8 => 1,
        16 => 2,
        else => return error.UnsupportedPsdDepth,
    };
    const length = std.math.mul(usize, width, height) catch return error.PsdTooLarge;
    if (length > @import("surface.zig").max_pixels) return error.PsdTooLarge;
    const pixels = try allocator.alloc(u8, length);
    defer allocator.free(pixels);
    const row_bytes = std.math.mul(usize, width, sample_bytes) catch return error.PsdTooLarge;
    const row_buffer = try allocator.alloc(u8, row_bytes);
    defer allocator.free(row_buffer);
    if (compression == 0) {
        for (0..height) |row| {
            @memcpy(row_buffer, try channel_reader.take(row_bytes));
            try convertSamples(row_buffer, pixels[row * width ..][0..width], sample_bytes);
        }
    } else if (compression == 1) {
        const row_table_size = std.math.mul(usize, height, 2) catch return error.PsdTooLarge;
        const lengths = try channel_reader.take(row_table_size);
        for (0..height) |row| {
            const row_length = std.mem.readInt(u16, lengths[row * 2 ..][0..2], .big);
            try unpackPackBits(try channel_reader.take(row_length), row_buffer);
            try convertSamples(row_buffer, pixels[row * width ..][0..width], sample_bytes);
        }
    } else return error.UnsupportedPsdCompression;
    if (channel_reader.offset != data.len) return error.InvalidPsdChannel;
    if (channel.id != -2) return error.InvalidPsdChannel;
    for (0..document_height) |row| for (0..document_width) |column| {
        const layer_x: i64 = if (mask.flags & 1 != 0) 0 else info.left;
        const layer_y: i64 = if (mask.flags & 1 != 0) 0 else info.top;
        const mask_x: i64 = @as(i64, @intCast(column)) + layer_x - mask.left;
        const mask_y: i64 = @as(i64, @intCast(row)) + layer_y - mask.top;
        var coverage = if (mask.flags & 2 != 0) 255 else if (mask_x >= 0 and mask_y >= 0 and mask_x < @as(i64, @intCast(width)) and mask_y < @as(i64, @intCast(height)))
            pixels[@as(usize, @intCast(mask_y)) * width + @as(usize, @intCast(mask_x))]
        else
            mask.default;
        if (mask.flags & 2 == 0 and mask.flags & 4 != 0) coverage = 255 - coverage;
        const pixel = layer.pixels.get(@intCast(column), @intCast(row));
        try layer.pixels.set(@intCast(column), @intCast(row), .{ .red = pixel.red, .green = pixel.green, .blue = pixel.blue, .alpha = @intCast((@as(u16, pixel.alpha) * coverage + 127) / 255) });
    };
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Document {
    if (bytes.len > 512 * 1024 * 1024) return error.PsdTooLarge;
    var reader = Reader{ .bytes = bytes };
    try signature(&reader, "8BPS");
    if (try reader.integer(u16) != 1) return error.UnsupportedPsdVersion;
    try reader.skip(6);
    const channels = try reader.integer(u16);
    const height = try reader.integer(u32);
    const width = try reader.integer(u32);
    const depth = try reader.integer(u16);
    const color_mode = try reader.integer(u16);
    if (width == 0 or height == 0 or channels < 3 or channels > 56) return error.InvalidPsdDimensions;
    try @import("surface.zig").validateDimensions(width, height);
    if (depth != 8 and depth != 16) return error.UnsupportedPsdDepth;
    if (color_mode != 3) return error.UnsupportedPsdColorMode;
    try reader.skip(try reader.integer(u32));
    try reader.skip(try reader.integer(u32));
    const layer_mask_length = try reader.integer(u32);
    if (layer_mask_length == 0) return error.UnsupportedPsdCompositeOnly;
    const layer_mask_end = std.math.add(usize, reader.offset, layer_mask_length) catch return error.InvalidPsdData;
    if (layer_mask_end > bytes.len) return error.InvalidPsdData;
    const layer_info_length = try reader.integer(u32);
    const layer_info_end = std.math.add(usize, reader.offset, layer_info_length) catch return error.InvalidPsdData;
    if (layer_info_end > layer_mask_end) return error.InvalidPsdData;
    const layer_count = try reader.integer(i16);
    if (layer_count == std.math.minInt(i16)) return error.InvalidPsdLayers;
    const count: usize = @intCast(@abs(layer_count));
    if (count == 0 or count > 256) return error.InvalidPsdLayers;
    if (@as(u64, width) * height * count > @import("surface.zig").max_pixels) return error.PsdTooLarge;
    const layer_infos = try allocator.alloc(LayerInfo, count);
    var initialized_infos: usize = 0;
    errdefer {
        for (layer_infos[0..initialized_infos]) |info| {
            allocator.free(info.channels);
            if (info.unicode_name) |name| allocator.free(name);
        }
        allocator.free(layer_infos);
    }
    for (layer_infos) |*info| {
        info.* = try readLayer(allocator, &reader);
        initialized_infos += 1;
    }
    defer {
        for (layer_infos) |info| {
            allocator.free(info.channels);
            if (info.unicode_name) |name| allocator.free(name);
        }
        allocator.free(layer_infos);
    }
    const channel_data_offset = reader.offset;
    for (layer_infos) |info| for (info.channels) |channel| {
        if (reader.offset > layer_info_end or channel.length > layer_info_end - reader.offset) return error.InvalidPsdChannel;
        reader.offset += channel.length;
    };
    if (reader.offset != layer_info_end) return error.InvalidPsdData;
    reader.offset = channel_data_offset;

    var document = Document{ .allocator = allocator, .width = width, .height = height };
    errdefer document.deinit();
    const document_indices = try allocator.alloc(?usize, count);
    defer allocator.free(document_indices);
    @memset(document_indices, null);
    for (0..count) |layer_order| {
        const file_index = count - 1 - layer_order;
        const info = layer_infos[file_index];
        if (info.section == .divider) continue;
        const layer_name = info.unicode_name orelse info.name;
        const safe_name = if (layer_name.len == 0) "Layer" else layer_name;
        try document.addLayer(safe_name);
        document_indices[file_index] = document.active;
        const layer = &document.layers.items[document.active];
        layer.group = info.section == .group;
        layer.clipping = info.clipping;
        layer.offset_x = info.left;
        layer.offset_y = info.top;
        layer.opacity = info.opacity;
        layer.visible = info.visible;
        layer.mode = info.mode;
        if (!layer.group) for (0..height) |row| for (0..width) |column| try layer.pixels.set(@intCast(column), @intCast(row), .{ .alpha = 255 });
    }
    var group_stack: [32]u32 = undefined;
    var group_depth: usize = 0;
    for (layer_infos, 0..) |info, file_index| {
        switch (info.section) {
            .divider => {
                if (group_depth == 0) return error.InvalidPsdSections;
                group_depth -= 1;
            },
            .group => {
                if (group_depth >= group_stack.len) return error.InvalidPsdSections;
                const index = document_indices[file_index] orelse return error.InvalidPsdSections;
                const group_id = document.layers.items[index].id;
                if (group_depth > 0) try document.setParent(index, group_stack[group_depth - 1]);
                group_stack[group_depth] = group_id;
                group_depth += 1;
            },
            .normal => {
                const index = document_indices[file_index] orelse return error.InvalidPsdSections;
                if (group_depth > 0) try document.setParent(index, group_stack[group_depth - 1]);
            },
        }
    }
    if (group_depth != 0) return error.InvalidPsdSections;
    // Channel data follows the file's layer records (topmost first), while the
    // document stores layers bottom-up, so map each record back to its layer.
    for (layer_infos, 0..) |info, file_index| {
        if (info.section != .normal) continue;
        const index = document_indices[file_index] orelse return error.InvalidPsdSections;
        const layer = &document.layers.items[index];
        var mask_offset: ?usize = null;
        var mask_channel: ?Channel = null;
        for (info.channels) |channel| {
            if (channel.id == -2) {
                mask_offset = reader.offset;
                mask_channel = channel;
                try reader.skip(channel.length);
            } else {
                try readChannel(&reader, &layer.pixels, info, channel, width, height, depth);
            }
        }
        const layer_channel_end = reader.offset;
        if (mask_channel) |channel| {
            reader.offset = mask_offset.?;
            try readMaskChannel(&reader, allocator, info, channel, layer, width, height, depth);
            reader.offset = layer_channel_end;
        }
    }
    document.active = 0;
    return document;
}

fn appendInteger(bytes: *std.ArrayList(u8), allocator: Allocator, comptime T: type, value: T) !void {
    var encoded: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &encoded, value, .big);
    try bytes.appendSlice(allocator, &encoded);
}

fn modeKey(mode: blend.Mode) ![]const u8 {
    return switch (mode) {
        .normal => "norm",
        .multiply => "mul ",
        .screen => "scrn",
        .overlay => "over",
        .difference => "diff",
        .darken => "dark",
        .lighten => "lite",
        .hard_light => "hLit",
        .soft_light => "sLit",
        .color_burn => "idiv",
        .color_dodge => "div ",
        .additive => "lddg",
        .linear_burn => "lbrn",
        .subtract => "fsub",
        .divide => "fdiv",
        .exclusion => "smud",
        else => error.UnsupportedPsdBlendMode,
    };
}

fn utf8ToUtf16(allocator: Allocator, text: []const u8) ![]u16 {
    var units: std.ArrayList(u16) = .empty;
    errdefer units.deinit(allocator);
    var iterator = (try std.unicode.Utf8View.init(text)).iterator();
    while (iterator.nextCodepoint()) |codepoint| {
        if (codepoint <= 0xffff) {
            try units.append(allocator, @intCast(codepoint));
        } else {
            const adjusted = codepoint - 0x10000;
            try units.append(allocator, @intCast(0xd800 + (adjusted >> 10)));
            try units.append(allocator, @intCast(0xdc00 + (adjusted & 0x3ff)));
        }
    }
    return units.toOwnedSlice(allocator);
}

fn appendLayerInfo(bytes: *std.ArrayList(u8), allocator: Allocator, layer: @import("document.zig").Layer, document_width: u32, document_height: u32) !void {
    const right = @as(i64, layer.offset_x) + document_width;
    const bottom = @as(i64, layer.offset_y) + document_height;
    if (right < std.math.minInt(i32) or right > std.math.maxInt(i32) or bottom < std.math.minInt(i32) or bottom > std.math.maxInt(i32)) return error.InvalidPsdLayerBounds;
    try appendInteger(bytes, allocator, i32, layer.offset_x);
    try appendInteger(bytes, allocator, i32, layer.offset_y);
    try appendInteger(bytes, allocator, i32, @intCast(right));
    try appendInteger(bytes, allocator, i32, @intCast(bottom));
    try appendInteger(bytes, allocator, u16, 4);
    const channel_length: u32 = @intCast(2 + (std.math.mul(usize, document_width, document_height) catch return error.PsdTooLarge));
    for ([_]i16{ 0, 1, 2, -1 }) |channel_id| {
        try appendInteger(bytes, allocator, i16, channel_id);
        try appendInteger(bytes, allocator, u32, channel_length);
    }
    try bytes.appendSlice(allocator, "8BIM");
    try bytes.appendSlice(allocator, try modeKey(layer.mode));
    try appendInteger(bytes, allocator, u8, layer.opacity);
    try appendInteger(bytes, allocator, u8, @intFromBool(layer.clipping));
    try appendInteger(bytes, allocator, u8, if (layer.visible) 0 else 2);
    try appendInteger(bytes, allocator, u8, 0);
    const unicode_name = try utf8ToUtf16(allocator, layer.name);
    defer allocator.free(unicode_name);
    const legacy_name = layer.name[0..@min(layer.name.len, 255)];
    const padded_name = (1 + legacy_name.len + 3) & ~@as(usize, 3);
    const unicode_length = 12 + 4 + unicode_name.len * 2;
    try appendInteger(bytes, allocator, u32, @intCast(4 + 4 + padded_name + unicode_length));
    try appendInteger(bytes, allocator, u32, 0);
    try appendInteger(bytes, allocator, u32, 0);
    try bytes.append(allocator, @intCast(legacy_name.len));
    try bytes.appendSlice(allocator, legacy_name);
    for (0..padded_name - 1 - legacy_name.len) |_| try bytes.append(allocator, 0);
    try bytes.appendSlice(allocator, "8BIMluni");
    try appendInteger(bytes, allocator, u32, @intCast(4 + unicode_name.len * 2));
    try appendInteger(bytes, allocator, u32, @intCast(unicode_name.len));
    for (unicode_name) |unit| try appendInteger(bytes, allocator, u16, unit);
}

const ExportRecord = struct { layer_index: ?usize, section_type: ?u32 = null };

fn appendExportRecords(records: *std.ArrayList(ExportRecord), allocator: Allocator, document: Document, parent: ?u32, depth: usize) anyerror!void {
    if (depth > 32) return error.UnsupportedPsdGroup;
    var index = document.layers.items.len;
    while (index > 0) {
        index -= 1;
        const layer = document.layers.items[index];
        if (layer.parent != parent) continue;
        try records.append(allocator, .{ .layer_index = index });
        if (layer.group) {
            try appendExportRecords(records, allocator, document, layer.id, depth + 1);
            try records.append(allocator, .{ .layer_index = null, .section_type = 1 });
        }
    }
}

fn appendGroupInfo(bytes: *std.ArrayList(u8), allocator: Allocator, layer: @import("document.zig").Layer) !void {
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, u16, 0);
    try bytes.appendSlice(allocator, "8BIMpass");
    try appendInteger(bytes, allocator, u8, layer.opacity);
    try appendInteger(bytes, allocator, u8, 0);
    try appendInteger(bytes, allocator, u8, if (layer.visible) 0 else 2);
    try appendInteger(bytes, allocator, u8, 0);
    const unicode_name = try utf8ToUtf16(allocator, layer.name);
    defer allocator.free(unicode_name);
    const legacy_name = layer.name[0..@min(layer.name.len, 255)];
    const padded_name = (1 + legacy_name.len + 3) & ~@as(usize, 3);
    const extra_length = 4 + 4 + padded_name + 12 + 16 + 12 + 4 + unicode_name.len * 2;
    try appendInteger(bytes, allocator, u32, @intCast(extra_length));
    try appendInteger(bytes, allocator, u32, 0);
    try appendInteger(bytes, allocator, u32, 0);
    try bytes.append(allocator, @intCast(legacy_name.len));
    try bytes.appendSlice(allocator, legacy_name);
    for (0..padded_name - 1 - legacy_name.len) |_| try bytes.append(allocator, 0);
    try bytes.appendSlice(allocator, "8BIMlsct");
    try appendInteger(bytes, allocator, u32, 16);
    try appendInteger(bytes, allocator, u32, 3);
    try bytes.appendSlice(allocator, "8BIMpass");
    try appendInteger(bytes, allocator, u32, 0);
    try bytes.appendSlice(allocator, "8BIMluni");
    try appendInteger(bytes, allocator, u32, @intCast(4 + unicode_name.len * 2));
    try appendInteger(bytes, allocator, u32, @intCast(unicode_name.len));
    for (unicode_name) |unit| try appendInteger(bytes, allocator, u16, unit);
}

pub fn encode(allocator: Allocator, document: Document) ![]u8 {
    if (document.width == 0 or document.height == 0 or document.layers.items.len == 0 or document.layers.items.len > 256) return error.InvalidPsdLayers;
    var records: std.ArrayList(ExportRecord) = .empty;
    defer records.deinit(allocator);
    try appendExportRecords(&records, allocator, document, null, 0);
    if (records.items.len > 32767) return error.InvalidPsdLayers;
    var expected_records = document.layers.items.len;
    for (document.layers.items) |layer| if (layer.group) {
        expected_records += 1;
    };
    if (records.items.len != expected_records) return error.UnsupportedPsdGroup;
    var layer_info: std.ArrayList(u8) = .empty;
    defer layer_info.deinit(allocator);
    try appendInteger(&layer_info, allocator, i16, @intCast(records.items.len));
    for (records.items) |record| {
        if (record.layer_index) |index| {
            const layer = document.layers.items[index];
            if (layer.group) try appendGroupInfo(&layer_info, allocator, layer) else try appendLayerInfo(&layer_info, allocator, layer, document.width, document.height);
        } else try appendSectionRecord(&layer_info, allocator, "</Layer group>", record.section_type.?);
    }
    while (layer_info.items.len % 2 != 0) try layer_info.append(allocator, 0);
    for (records.items) |record| {
        const layer_index = record.layer_index orelse continue;
        const layer = document.layers.items[layer_index];
        if (layer.group) continue;
        inline for ([_]u8{ 0, 1, 2 }) |channel| {
            try appendInteger(&layer_info, allocator, u16, 0);
            for (0..document.height) |row| for (0..document.width) |column| {
                const pixel = layer.pixels.get(@intCast(column), @intCast(row));
                try layer_info.append(allocator, switch (channel) {
                    0 => pixel.red,
                    1 => pixel.green,
                    else => pixel.blue,
                });
            };
        }
        try appendInteger(&layer_info, allocator, u16, 0);
        for (0..document.height) |row| for (0..document.width) |column| {
            try layer_info.append(allocator, layer.pixels.get(@intCast(column), @intCast(row)).alpha);
        };
    }

    var composite = try document.composite();
    defer composite.deinit();

    var psd: std.ArrayList(u8) = .empty;
    errdefer psd.deinit(allocator);
    try psd.appendSlice(allocator, "8BPS");
    try appendInteger(&psd, allocator, u16, 1);
    try psd.appendNTimes(allocator, 0, 6);
    try appendInteger(&psd, allocator, u16, 4);
    try appendInteger(&psd, allocator, u32, document.height);
    try appendInteger(&psd, allocator, u32, document.width);
    try appendInteger(&psd, allocator, u16, 8);
    try appendInteger(&psd, allocator, u16, 3);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u32, @intCast(4 + layer_info.items.len + 4));
    try appendInteger(&psd, allocator, u32, @intCast(layer_info.items.len));
    try psd.appendSlice(allocator, layer_info.items);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u16, 0);
    inline for ([_]u8{ 0, 1, 2 }) |channel| {
        for (0..document.height) |row| for (0..document.width) |column| {
            const pixel = composite.get(@intCast(column), @intCast(row));
            try psd.append(allocator, switch (channel) {
                0 => pixel.red,
                1 => pixel.green,
                else => pixel.blue,
            });
        };
    }
    for (0..document.height) |row| for (0..document.width) |column| {
        try psd.append(allocator, composite.get(@intCast(column), @intCast(row)).alpha);
    };
    return psd.toOwnedSlice(allocator);
}

fn appendLayerRecord(bytes: *std.ArrayList(u8), allocator: Allocator, name: []const u8, unicode_name: ?[]const u16, with_mask: bool, sample_bytes: u8, packbits: bool, clipping: u8) !void {
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, i32, 2);
    try appendInteger(bytes, allocator, i32, 1);
    try appendInteger(bytes, allocator, u16, if (with_mask) 5 else 4);
    const channel_ids = if (with_mask) [_]i16{ 0, 1, 2, -1, -2 } else [_]i16{ 0, 1, 2, -1, 0 };
    for (channel_ids[0..if (with_mask) 5 else 4]) |channel_id| {
        try appendInteger(bytes, allocator, i16, channel_id);
        const payload_size: u32 = if (packbits) 2 + 2 + 1 + 2 * sample_bytes else 2 + 2 * sample_bytes;
        try appendInteger(bytes, allocator, u32, payload_size);
    }
    try bytes.appendSlice(allocator, "8BIMnorm");
    try bytes.appendSlice(allocator, &.{ 173, clipping, 0, 0 });
    const padded_name = (1 + name.len + 3) & ~@as(usize, 3);
    var unicode_length: usize = 0;
    if (unicode_name) |units| unicode_length = 12 + 4 + units.len * 2;
    const extra_length: u32 = @intCast(4 + (if (with_mask) @as(usize, 20) else 0) + 4 + padded_name + unicode_length);
    try appendInteger(bytes, allocator, u32, extra_length);
    try appendInteger(bytes, allocator, u32, if (with_mask) 20 else 0);
    if (with_mask) {
        try appendInteger(bytes, allocator, i32, 0);
        try appendInteger(bytes, allocator, i32, 0);
        try appendInteger(bytes, allocator, i32, 1);
        try appendInteger(bytes, allocator, i32, 2);
        try appendInteger(bytes, allocator, u8, 255);
        try appendInteger(bytes, allocator, u8, 0);
        try appendInteger(bytes, allocator, u16, 0);
    }
    try appendInteger(bytes, allocator, u32, 0);
    try bytes.append(allocator, @intCast(name.len));
    try bytes.appendSlice(allocator, name);
    const padding = ((1 + name.len + 3) & ~@as(usize, 3)) - 1 - name.len;
    for (0..padding) |_| try bytes.append(allocator, 0);
    if (unicode_name) |units| {
        try bytes.appendSlice(allocator, "8BIMluni");
        try appendInteger(bytes, allocator, u32, @intCast(4 + units.len * 2));
        try appendInteger(bytes, allocator, u32, @intCast(units.len));
        for (units) |unit| try appendInteger(bytes, allocator, u16, unit);
    }
}

fn appendSectionRecord(bytes: *std.ArrayList(u8), allocator: Allocator, name: []const u8, section_type: u32) !void {
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, i32, 0);
    try appendInteger(bytes, allocator, u16, 0);
    try bytes.appendSlice(allocator, "8BIM");
    try bytes.appendSlice(allocator, if (section_type == 3) "pass" else "norm");
    try bytes.appendSlice(allocator, &.{ 255, 0, 0, 0 });
    const padded_name = (1 + name.len + 3) & ~@as(usize, 3);
    const extra_length: u32 = @intCast(4 + 4 + padded_name + 12 + 16);
    try appendInteger(bytes, allocator, u32, extra_length);
    try appendInteger(bytes, allocator, u32, 0);
    try appendInteger(bytes, allocator, u32, 0);
    try bytes.append(allocator, @intCast(name.len));
    try bytes.appendSlice(allocator, name);
    for (0..padded_name - 1 - name.len) |_| try bytes.append(allocator, 0);
    try bytes.appendSlice(allocator, "8BIMlsct");
    try appendInteger(bytes, allocator, u32, 16);
    try appendInteger(bytes, allocator, u32, section_type);
    try bytes.appendSlice(allocator, "8BIM");
    try bytes.appendSlice(allocator, if (section_type == 3) "pass" else "norm");
    try appendInteger(bytes, allocator, u32, 0);
}

fn makeGroupedPsd(allocator: Allocator) ![]u8 {
    var layer_info: std.ArrayList(u8) = .empty;
    defer layer_info.deinit(allocator);
    try appendInteger(&layer_info, allocator, i16, 5);
    try appendSectionRecord(&layer_info, allocator, "Folder", 3);
    try appendSectionRecord(&layer_info, allocator, "Nested", 3);
    try appendLayerRecord(&layer_info, allocator, "Child", null, false, 1, false, 0);
    try appendSectionRecord(&layer_info, allocator, "</Layer group>", 1);
    try appendSectionRecord(&layer_info, allocator, "</Layer group>", 2);
    for ([_][]const u8{ &.{ 255, 0 }, &.{ 0, 128 }, &.{ 0, 255 }, &.{ 255, 200 } }) |channel| {
        try appendInteger(&layer_info, allocator, u16, 0);
        try layer_info.appendSlice(allocator, channel);
    }

    var layer_mask: std.ArrayList(u8) = .empty;
    defer layer_mask.deinit(allocator);
    try appendInteger(&layer_mask, allocator, u32, @intCast(layer_info.items.len));
    try layer_mask.appendSlice(allocator, layer_info.items);
    try appendInteger(&layer_mask, allocator, u32, 0);

    var psd: std.ArrayList(u8) = .empty;
    errdefer psd.deinit(allocator);
    try psd.appendSlice(allocator, "8BPS");
    try appendInteger(&psd, allocator, u16, 1);
    try psd.appendNTimes(allocator, 0, 6);
    try appendInteger(&psd, allocator, u16, 4);
    try appendInteger(&psd, allocator, u32, 1);
    try appendInteger(&psd, allocator, u32, 2);
    try appendInteger(&psd, allocator, u16, 8);
    try appendInteger(&psd, allocator, u16, 3);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u32, @intCast(layer_mask.items.len));
    try psd.appendSlice(allocator, layer_mask.items);
    try appendInteger(&psd, allocator, u16, 0);
    for ([_][]const u8{ &.{ 0, 255 }, &.{ 0, 0 }, &.{ 0, 128 }, &.{ 255, 200 } }) |channel| try psd.appendSlice(allocator, channel);
    return psd.toOwnedSlice(allocator);
}

fn appendTestChannel(layer_info: *std.ArrayList(u8), allocator: Allocator, channel: []const u8, packbits: bool) !void {
    try appendInteger(layer_info, allocator, u16, if (packbits) 1 else 0);
    if (packbits) {
        try appendInteger(layer_info, allocator, u16, @intCast(channel.len + 1));
        try layer_info.append(allocator, @intCast(channel.len - 1));
    }
    try layer_info.appendSlice(allocator, channel);
}

fn makeTestPsd(allocator: Allocator, depth: u16, packbits: bool) ![]u8 {
    const sample_bytes: u8 = @intCast(depth / 8);
    var layer_info: std.ArrayList(u8) = .empty;
    defer layer_info.deinit(allocator);
    try appendInteger(&layer_info, allocator, i16, 1);
    try appendLayerRecord(&layer_info, allocator, "Ink", null, true, sample_bytes, packbits, 0);
    const channel_data = if (depth == 16) [_][]const u8{
        &.{ 128, 0, 255, 255 },
        &.{ 0, 0, 64, 0 },
        &.{ 255, 255, 0, 0 },
        &.{ 255, 255, 128, 0 },
        &.{ 128, 0, 0, 0 },
    } else [_][]const u8{
        &.{ 255, 0 },
        &.{ 0, 128 },
        &.{ 0, 255 },
        &.{ 255, 200 },
        &.{ 128, 0 },
    };
    for (channel_data) |channel| {
        try appendTestChannel(&layer_info, allocator, channel, packbits);
    }

    var layer_mask: std.ArrayList(u8) = .empty;
    defer layer_mask.deinit(allocator);
    try appendInteger(&layer_mask, allocator, u32, @intCast(layer_info.items.len));
    try layer_mask.appendSlice(allocator, layer_info.items);
    try appendInteger(&layer_mask, allocator, u32, 0);

    var psd: std.ArrayList(u8) = .empty;
    errdefer psd.deinit(allocator);
    try psd.appendSlice(allocator, "8BPS");
    try appendInteger(&psd, allocator, u16, 1);
    try psd.appendNTimes(allocator, 0, 6);
    try appendInteger(&psd, allocator, u16, 4);
    try appendInteger(&psd, allocator, u32, 1);
    try appendInteger(&psd, allocator, u32, 2);
    try appendInteger(&psd, allocator, u16, depth);
    try appendInteger(&psd, allocator, u16, 3);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u32, @intCast(layer_mask.items.len));
    try psd.appendSlice(allocator, layer_mask.items);
    try appendInteger(&psd, allocator, u16, 0);
    for (channel_data[0..4]) |channel| {
        try appendInteger(&psd, allocator, u16, 0);
        try psd.appendSlice(allocator, channel);
    }
    return psd.toOwnedSlice(allocator);
}

fn makeUnicodeNamedPsd(allocator: Allocator) ![]u8 {
    var layer_info: std.ArrayList(u8) = .empty;
    defer layer_info.deinit(allocator);
    try appendInteger(&layer_info, allocator, i16, 1);
    try appendLayerRecord(&layer_info, allocator, "Layer 1", &.{ '墨', '层' }, false, 1, false, 0);
    for ([_][]const u8{ &.{ 0, 10 }, &.{ 0, 20 }, &.{ 0, 30 }, &.{ 0, 255 } }) |channel| {
        try appendInteger(&layer_info, allocator, u16, 0);
        try layer_info.appendSlice(allocator, channel);
    }

    var layer_mask: std.ArrayList(u8) = .empty;
    defer layer_mask.deinit(allocator);
    try appendInteger(&layer_mask, allocator, u32, @intCast(layer_info.items.len));
    try layer_mask.appendSlice(allocator, layer_info.items);
    try appendInteger(&layer_mask, allocator, u32, 0);

    var psd: std.ArrayList(u8) = .empty;
    errdefer psd.deinit(allocator);
    try psd.appendSlice(allocator, "8BPS");
    try appendInteger(&psd, allocator, u16, 1);
    try psd.appendNTimes(allocator, 0, 6);
    try appendInteger(&psd, allocator, u16, 4);
    try appendInteger(&psd, allocator, u32, 1);
    try appendInteger(&psd, allocator, u32, 2);
    try appendInteger(&psd, allocator, u16, 8);
    try appendInteger(&psd, allocator, u16, 3);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u32, 0);
    try appendInteger(&psd, allocator, u32, @intCast(layer_mask.items.len));
    try psd.appendSlice(allocator, layer_mask.items);
    try appendInteger(&psd, allocator, u16, 0);
    for ([_][]const u8{ &.{ 0, 10 }, &.{ 0, 20 }, &.{ 0, 30 }, &.{ 0, 255 } }) |channel| try psd.appendSlice(allocator, channel);
    return psd.toOwnedSlice(allocator);
}

test "PSD luni block supplies a Unicode layer name" {
    const bytes = try makeUnicodeNamedPsd(std.testing.allocator);
    defer std.testing.allocator.free(bytes);
    var document = try decode(std.testing.allocator, bytes);
    defer document.deinit();
    try std.testing.expectEqualStrings("墨层", document.layers.items[0].name);
}

test "PSD section divider records import nested layer groups" {
    const bytes = try makeGroupedPsd(std.testing.allocator);
    defer std.testing.allocator.free(bytes);
    var document = try decode(std.testing.allocator, bytes);
    defer document.deinit();
    try std.testing.expectEqual(@as(usize, 3), document.layers.items.len);
    var child_index: ?usize = null;
    var group_index: ?usize = null;
    var nested_index: ?usize = null;
    for (document.layers.items, 0..) |layer, index| {
        if (std.mem.eql(u8, layer.name, "Child")) child_index = index;
        if (std.mem.eql(u8, layer.name, "Folder")) group_index = index;
        if (std.mem.eql(u8, layer.name, "Nested")) nested_index = index;
    }
    const child_position = child_index orelse return error.TestUnexpectedResult;
    const group_position = group_index orelse return error.TestUnexpectedResult;
    const nested_position = nested_index orelse return error.TestUnexpectedResult;
    const child = document.layers.items[child_position];
    const group = document.layers.items[group_position];
    const nested = document.layers.items[nested_position];
    try std.testing.expect(group.group);
    try std.testing.expect(nested.group);
    try std.testing.expectEqual(group.id, nested.parent.?);
    try std.testing.expectEqual(nested.id, child.parent.?);
    try std.testing.expect(child.pixels.get(1, 0).eql(.{ .red = 0, .green = 128, .blue = 255, .alpha = 200 }));
}

test "PSD user layer mask multiplies imported layer alpha" {
    const bytes = try makeTestPsd(std.testing.allocator, 8, false);
    defer std.testing.allocator.free(bytes);
    var document = try decode(std.testing.allocator, bytes);
    defer document.deinit();
    try std.testing.expectEqual(@as(u32, 2), document.width);
    try std.testing.expectEqual(@as(u32, 1), document.height);
    try std.testing.expectEqual(@as(usize, 1), document.layers.items.len);
    try std.testing.expectEqualStrings("Ink", document.layers.items[0].name);
    try std.testing.expectEqual(@as(u8, 173), document.layers.items[0].opacity);
    try std.testing.expectEqual(@as(i32, 0), document.layers.items[0].offset_x);
    try std.testing.expect(document.layers.items[0].pixels.get(0, 0).eql(.{ .red = 255, .green = 0, .blue = 0, .alpha = 128 }));
    try std.testing.expect(document.layers.items[0].pixels.get(1, 0).eql(.{ .red = 0, .green = 128, .blue = 255, .alpha = 0 }));
}

test "PSD 16-bit RGB channels and masks round to 8-bit pixels" {
    const bytes = try makeTestPsd(std.testing.allocator, 16, false);
    defer std.testing.allocator.free(bytes);
    var document = try decode(std.testing.allocator, bytes);
    defer document.deinit();
    try std.testing.expect(document.layers.items[0].pixels.get(0, 0).eql(.{ .red = 128, .green = 0, .blue = 255, .alpha = 128 }));
    try std.testing.expect(document.layers.items[0].pixels.get(1, 0).eql(.{ .red = 255, .green = 64, .blue = 0, .alpha = 0 }));
}

test "PSD 16-bit PackBits RGB channels and masks round to 8-bit pixels" {
    const bytes = try makeTestPsd(std.testing.allocator, 16, true);
    defer std.testing.allocator.free(bytes);
    var document = try decode(std.testing.allocator, bytes);
    defer document.deinit();
    try std.testing.expect(document.layers.items[0].pixels.get(0, 0).eql(.{ .red = 128, .green = 0, .blue = 255, .alpha = 128 }));
    try std.testing.expect(document.layers.items[0].pixels.get(1, 0).eql(.{ .red = 255, .green = 64, .blue = 0, .alpha = 0 }));
}

test "PSD PackBits channel rows decode and reject truncated runs" {
    var pixels: [4]u8 = undefined;
    try unpackPackBits(&.{ 3, 10, 20, 30, 40 }, &pixels);
    try std.testing.expectEqualSlices(u8, &.{ 10, 20, 30, 40 }, &pixels);
    try unpackPackBits(&.{ 253, 77 }, &pixels);
    try std.testing.expectEqualSlices(u8, &.{ 77, 77, 77, 77 }, &pixels);
    try std.testing.expectError(error.InvalidPsdRle, unpackPackBits(&.{255}, &pixels));
}

test "PSD rejects truncated files and unsupported channel formats" {
    try std.testing.expectError(error.InvalidPsdData, decode(std.testing.allocator, "8BPS"));
    const bytes = try makeTestPsd(std.testing.allocator, 8, false);
    defer std.testing.allocator.free(bytes);
    const layer_mask_end = 38 + std.mem.readInt(u32, bytes[34..38], .big);
    try std.testing.expectError(error.InvalidPsdData, decode(std.testing.allocator, bytes[0 .. layer_mask_end - 1]));
    const unsupported = try std.testing.allocator.dupe(u8, bytes);
    defer std.testing.allocator.free(unsupported);
    unsupported[25] = 1;
    try std.testing.expectError(error.UnsupportedPsdColorMode, decode(std.testing.allocator, unsupported));
}

test "PSD layered export round-trips offsets, names, opacity and blend modes" {
    var document = try Document.init(std.testing.allocator, 4, 3);
    defer document.deinit();
    try document.activePixels().set(1, 1, .{ .red = 200, .green = 30, .blue = 90, .alpha = 128 });
    try document.addLayer("墨层");
    document.layers.items[1].offset_x = 2;
    document.layers.items[1].offset_y = 1;
    document.layers.items[1].opacity = 173;
    document.layers.items[1].mode = .multiply;
    document.layers.items[1].visible = false;
    try document.activePixels().set(1, 1, .{ .red = 10, .green = 220, .blue = 40, .alpha = 255 });
    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(u32, 4), decoded.width);
    try std.testing.expectEqual(@as(u32, 3), decoded.height);
    try std.testing.expectEqual(@as(usize, 2), decoded.layers.items.len);
    try std.testing.expectEqualStrings("墨层", decoded.layers.items[1].name);
    try std.testing.expectEqual(@as(i32, 2), decoded.layers.items[1].offset_x);
    try std.testing.expectEqual(@as(i32, 1), decoded.layers.items[1].offset_y);
    try std.testing.expectEqual(@as(u8, 173), decoded.layers.items[1].opacity);
    try std.testing.expectEqual(blend.Mode.multiply, decoded.layers.items[1].mode);
    try std.testing.expect(!decoded.layers.items[1].visible);
    try std.testing.expect(decoded.layers.items[1].pixels.get(1, 1).eql(.{ .red = 10, .green = 220, .blue = 40, .alpha = 255 }));
    try std.testing.expect(decoded.layers.items[0].pixels.get(1, 1).eql(.{ .red = 200, .green = 30, .blue = 90, .alpha = 128 }));
}

test "PSD layered export round-trips nested groups and their children" {
    var document = try Document.init(std.testing.allocator, 2, 2);
    defer document.deinit();
    try document.activePixels().set(0, 0, .{ .red = 30, .green = 40, .blue = 50, .alpha = 255 });
    try document.addLayer("文件夹");
    document.layers.items[document.active].group = true;
    const group_id = document.layers.items[document.active].id;
    document.layers.items[document.active].opacity = 177;
    try document.addLayer("子图层");
    try document.setParent(document.active, group_id);
    try document.activePixels().set(1, 1, .{ .red = 210, .green = 120, .blue = 60, .alpha = 200 });
    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(usize, 3), decoded.layers.items.len);
    const decoded_group_id = decoded.layers.items[2].id;
    try std.testing.expect(decoded.layers.items[2].group);
    try std.testing.expectEqualStrings("文件夹", decoded.layers.items[2].name);
    try std.testing.expectEqual(@as(u8, 177), decoded.layers.items[2].opacity);
    try std.testing.expectEqual(decoded_group_id, decoded.layers.items[1].parent.?);
    try std.testing.expect(decoded.layers.items[1].pixels.get(1, 1).eql(.{ .red = 210, .green = 120, .blue = 60, .alpha = 200 }));
    try std.testing.expect(decoded.layers.items[0].pixels.get(0, 0).eql(.{ .red = 30, .green = 40, .blue = 50, .alpha = 255 }));
}

test "PSD export rejects unmapped blend modes" {
    var document = try Document.init(std.testing.allocator, 2, 2);
    defer document.deinit();
    document.layers.items[0].mode = .reflect;
    try std.testing.expectError(error.UnsupportedPsdBlendMode, encode(std.testing.allocator, document));
}
