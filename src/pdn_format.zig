const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("document.zig").Document;
const Surface = @import("surface.zig").Surface;
const blend = @import("blend.zig");

pub const max_file_size = 256 * 1024 * 1024;
const max_objects = 1_000_000;
const max_records = 4_000_000;
const max_string = 1024 * 1024;
const pdn_chunk_size: u32 = 1024 * 1024;

const Value = union(enum) {
    null,
    boolean: bool,
    integer: i64,
    string: []const u8,
    bytes: []const u8,
    reference: i32,
    null_run: usize,
    library,
    object: std.StringHashMap(Value),
    array: std.ArrayList(Value),

    fn deinit(self: *Value, allocator: Allocator) void {
        switch (self.*) {
            .object => |*object| {
                var iterator = object.iterator();
                while (iterator.next()) |entry| entry.value_ptr.deinit(allocator);
                object.deinit();
            },
            .array => |*array| {
                for (array.items) |*item| item.deinit(allocator);
                array.deinit(allocator);
            },
            else => {},
        }
    }
};

const MemberType = struct { binary: u8, additional: u8 = 0 };
const Metadata = struct { names: [][]const u8, types: []MemberType };

const Parser = struct {
    allocator: Allocator,
    bytes: []const u8,
    offset: usize,
    root_id: i32 = 0,
    objects: std.AutoHashMap(i32, Value),
    metadata: std.AutoHashMap(i32, Metadata),
    records: usize = 0,

    fn init(allocator: Allocator, bytes: []const u8) Parser {
        return .{ .allocator = allocator, .bytes = bytes, .offset = 0, .objects = .init(allocator), .metadata = .init(allocator) };
    }

    fn deinit(self: *Parser) void {
        var objects = self.objects.valueIterator();
        while (objects.next()) |value| value.deinit(self.allocator);
        self.objects.deinit();
        var metadata = self.metadata.valueIterator();
        while (metadata.next()) |entry| {
            self.allocator.free(entry.names);
            self.allocator.free(entry.types);
        }
        self.metadata.deinit();
    }

    fn take(self: *Parser, count: usize) ![]const u8 {
        if (self.offset > self.bytes.len or count > self.bytes.len - self.offset) return error.InvalidPdnData;
        const result = self.bytes[self.offset..][0..count];
        self.offset += count;
        return result;
    }

    fn int(self: *Parser, comptime T: type) !T {
        const source = try self.take(@sizeOf(T));
        return std.mem.readInt(T, source[0..@sizeOf(T)], .little);
    }

    fn byte(self: *Parser) !u8 {
        return (try self.take(1))[0];
    }

    fn string(self: *Parser) ![]const u8 {
        var length: u32 = 0;
        var shift: u5 = 0;
        while (shift < 35) : (shift += 7) {
            const next = try self.byte();
            length |= @as(u32, next & 0x7f) << shift;
            if (next & 0x80 == 0) break;
        }
        if (length > max_string) return error.PdnStringTooLarge;
        const value = try self.take(length);
        if (!std.unicode.utf8ValidateSlice(value)) return error.InvalidPdnString;
        return value;
    }

    fn insert(self: *Parser, id: i32, value: Value) !Value {
        if (id == 0 or self.objects.count() >= max_objects or self.objects.contains(id)) return error.InvalidPdnObjectId;
        try self.objects.put(id, value);
        return .{ .reference = id };
    }

    fn readPrimitive(self: *Parser, kind: u8) !Value {
        return switch (kind) {
            1 => .{ .boolean = (try self.byte()) != 0 },
            2 => .{ .integer = try self.byte() },
            7 => .{ .integer = try self.int(i16) },
            8 => .{ .integer = try self.int(i32) },
            9 => .{ .integer = try self.int(i64) },
            10 => .{ .integer = try self.int(i8) },
            14 => .{ .integer = try self.int(u16) },
            15 => .{ .integer = try self.int(u32) },
            16 => .{ .integer = @intCast(try self.int(u64)) },
            17 => .null,
            18 => .{ .string = try self.string() },
            else => error.UnsupportedPdnPrimitive,
        };
    }

    fn additional(self: *Parser, binary: u8) !u8 {
        return switch (binary) {
            0, 7 => try self.byte(),
            3, 4 => blk: {
                _ = try self.string();
                if (binary == 4) _ = try self.int(i32);
                break :blk 0;
            },
            1, 2, 5, 6 => 0,
            else => error.UnsupportedPdnMemberType,
        };
    }

    fn classInfo(self: *Parser) !struct { id: i32, info: Metadata } {
        const id = try self.int(i32);
        const name = try self.string();
        if (name.len == 0) return error.InvalidPdnClass;
        const count = try self.int(i32);
        if (count < 0 or count > 4096) return error.InvalidPdnClass;
        const names = try self.allocator.alloc([]const u8, @intCast(count));
        errdefer self.allocator.free(names);
        for (names) |*member| member.* = try self.string();
        const types = try self.allocator.alloc(MemberType, @intCast(count));
        errdefer self.allocator.free(types);
        @memset(types, .{ .binary = 2 });
        return .{ .id = id, .info = .{ .names = names, .types = types } };
    }

    fn readTypedMetadata(self: *Parser, info: *Metadata, has_library: bool) !void {
        for (info.types) |*member| member.binary = try self.byte();
        for (info.types) |*member| member.additional = try self.additional(member.binary);
        if (has_library) _ = try self.int(i32);
    }

    fn readClassMembers(self: *Parser, id: i32, info: Metadata) !Value {
        var object: Value = .{ .object = .init(self.allocator) };
        errdefer object.deinit(self.allocator);
        var index: usize = 0;
        while (index < info.names.len) {
            const value = if (info.types[index].binary == 0)
                try self.readPrimitive(info.types[index].additional)
            else blk: {
                const member = try self.record();
                if (member == .library) continue;
                if (member == .null) {
                    index += 1;
                    continue;
                }
                if (member == .null_run) {
                    const count = member.null_run;
                    if (count == 0 or count > info.names.len - index) return error.InvalidPdnNullRun;
                    index += count;
                    continue;
                }
                break :blk member;
            };
            try object.object.put(info.names[index], value);
            index += 1;
        }
        return self.insert(id, object);
    }

    fn record(self: *Parser) anyerror!Value {
        self.records += 1;
        if (self.records > max_records) return error.TooManyPdnRecords;
        const kind = try self.byte();
        switch (kind) {
            0 => {
                self.root_id = try self.int(i32);
                _ = try self.int(i32);
                if (try self.int(i32) != 1 or try self.int(i32) != 0) return error.UnsupportedPdnVersion;
                return .null;
            },
            1 => {
                const id = try self.int(i32);
                const metadata_id = try self.int(i32);
                const info = self.metadata.get(metadata_id) orelse return error.InvalidPdnMetadata;
                return self.readClassMembers(id, info);
            },
            2, 3, 4, 5 => {
                var parsed = try self.classInfo();
                if (kind == 4 or kind == 5) try self.readTypedMetadata(&parsed.info, kind == 5);
                if (kind == 3) _ = try self.int(i32);
                try self.metadata.put(parsed.id, parsed.info);
                return self.readClassMembers(parsed.id, parsed.info);
            },
            6 => {
                const id = try self.int(i32);
                return self.insert(id, .{ .string = try self.string() });
            },
            8 => return self.readPrimitive(try self.byte()),
            9 => return .{ .reference = try self.int(i32) },
            10 => return .null,
            11 => return error.PdnMessageEnd,
            12 => {
                _ = try self.int(i32);
                _ = try self.string();
                return .library;
            },
            13 => return .{ .null_run = try self.byte() },
            14 => return .{ .null_run = @intCast(try self.int(i32)) },
            15 => {
                const id = try self.int(i32);
                const length = try self.int(i32);
                const primitive = try self.byte();
                if (length < 0 or length > max_file_size) return error.PdnArrayTooLarge;
                if (primitive != 2) return error.UnsupportedPdnArray;
                return self.insert(id, .{ .bytes = try self.take(@intCast(length)) });
            },
            16, 17 => {
                const id = try self.int(i32);
                const length = try self.int(i32);
                if (length < 0 or length > max_objects) return error.PdnArrayTooLarge;
                const item_count: usize = @intCast(length);
                var array: Value = .{ .array = .empty };
                errdefer array.deinit(self.allocator);
                try array.array.ensureTotalCapacity(self.allocator, item_count);
                var index: usize = 0;
                while (index < item_count) {
                    const value = try self.record();
                    if (value == .library) continue;
                    if (value == .null_run) {
                        if (value.null_run == 0 or value.null_run > item_count - index) return error.InvalidPdnNullRun;
                        for (0..value.null_run) |_| array.array.appendAssumeCapacity(.null);
                        index += value.null_run;
                        continue;
                    }
                    array.array.appendAssumeCapacity(value);
                    index += 1;
                }
                return self.insert(id, array);
            },
            7 => {
                const id = try self.int(i32);
                const array_type = try self.byte();
                if (array_type > 5) return error.UnsupportedPdnBinaryArray;
                const rank = try self.int(i32);
                if (rank < 0 or rank > 32) return error.UnsupportedPdnBinaryArray;
                var item_count: usize = 1;
                for (0..@intCast(rank)) |_| {
                    const length = try self.int(i32);
                    if (length < 0 or length > max_objects) return error.PdnArrayTooLarge;
                    item_count = std.math.mul(usize, item_count, @intCast(length)) catch return error.PdnArrayTooLarge;
                }
                if (array_type == 3 or array_type == 4 or array_type == 5) {
                    for (0..@intCast(rank)) |_| _ = try self.int(i32);
                }
                const binary_type = try self.byte();
                var array: Value = .{ .array = .empty };
                errdefer array.deinit(self.allocator);
                try array.array.ensureTotalCapacity(self.allocator, item_count);
                switch (binary_type) {
                    0, 7 => {
                        const primitive = try self.byte();
                        for (0..item_count) |_| array.array.appendAssumeCapacity(try self.readPrimitive(primitive));
                    },
                    3 => _ = try self.string(),
                    4 => {
                        _ = try self.string();
                        _ = try self.int(i32);
                    },
                    1, 2, 5, 6 => {},
                    else => return error.UnsupportedPdnBinaryArray,
                }
                if (binary_type != 0 and binary_type != 7) {
                    var index: usize = 0;
                    while (index < item_count) {
                        const value = try self.record();
                        if (value == .library) continue;
                        if (value == .null_run) {
                            if (value.null_run == 0 or value.null_run > item_count - index) return error.InvalidPdnNullRun;
                            for (0..value.null_run) |_| array.array.appendAssumeCapacity(.null);
                            index += value.null_run;
                            continue;
                        }
                        array.array.appendAssumeCapacity(value);
                        index += 1;
                    }
                }
                return self.insert(id, array);
            },
            else => return error.UnsupportedPdnRecord,
        }
    }

    fn parse(self: *Parser) !Value {
        _ = try self.record();
        while (true) {
            const offset = self.offset;
            const value = self.record() catch |err| switch (err) {
                error.PdnMessageEnd => break,
                else => return err,
            };
            if (self.offset == offset and value == .null) continue;
        }
        return self.objects.get(self.root_id) orelse error.InvalidPdnRoot;
    }
};

fn resolve(parser: *Parser, value: Value) !Value {
    return if (value == .reference) parser.objects.get(value.reference) orelse error.InvalidPdnReference else value;
}

fn field(parser: *Parser, value: Value, name: []const u8) !Value {
    const resolved = try resolve(parser, value);
    if (resolved != .object) return error.InvalidPdnObject;
    return lookup(resolved.object, name) orelse error.MissingPdnField;
}

/// NRBF member names come straight from .NET metadata, where nested types
/// use `+` (`Layer+properties`, `ArrayList+_items`). Callers spell them the
/// way pypdn documents them, with `_`, so also try replacing each underscore
/// with a plus.
fn lookup(object: std.StringHashMap(Value), name: []const u8) ?Value {
    if (object.get(name)) |member| return member;
    var buffer: [256]u8 = undefined;
    if (name.len > buffer.len) return null;
    @memcpy(buffer[0..name.len], name);
    for (buffer[0..name.len], 0..) |character, index| {
        if (character != '_') continue;
        buffer[index] = '+';
        if (object.get(buffer[0..name.len])) |member| return member;
        buffer[index] = '_';
    }
    return null;
}

fn intField(parser: *Parser, value: Value, name: []const u8) !i64 {
    const member = try resolve(parser, try field(parser, value, name));
    if (member != .integer) return error.InvalidPdnField;
    return member.integer;
}

fn boolField(parser: *Parser, value: Value, name: []const u8) !bool {
    const member = try resolve(parser, try field(parser, value, name));
    if (member != .boolean) return error.InvalidPdnField;
    return member.boolean;
}

fn stringField(parser: *Parser, value: Value, name: []const u8) ![]const u8 {
    const member = try resolve(parser, try field(parser, value, name));
    if (member != .string) return error.InvalidPdnField;
    return member.string;
}

fn layerMode(parser: *Parser, props: Value) !blend.Mode {
    const value = try field(parser, props, "blendMode");
    const resolved = try resolve(parser, value);
    const code = if (resolved == .object) try intField(parser, resolved, "value__") else if (resolved == .integer) resolved.integer else return error.InvalidPdnBlendMode;
    return switch (code) {
        0 => .normal,
        1 => .multiply,
        2 => .additive,
        3 => .color_burn,
        4 => .color_dodge,
        5 => .reflect,
        6 => .glow,
        7 => .overlay,
        8 => .difference,
        9 => .negation,
        10 => .lighten,
        11 => .darken,
        12 => .screen,
        13 => .xor,
        else => error.UnsupportedPdnBlendMode,
    };
}

fn readInteger(bytes: []const u8, offset: *usize, comptime T: type, endian: std.builtin.Endian) !T {
    if (offset.* > bytes.len or @sizeOf(T) > bytes.len - offset.*) return error.InvalidPdnData;
    const result = std.mem.readInt(T, bytes[offset.*..][0..@sizeOf(T)], endian);
    offset.* += @sizeOf(T);
    return result;
}

fn readChunkInteger(parser: *Parser, comptime T: type) !T {
    var offset = parser.offset;
    const value = try readInteger(parser.bytes, &offset, T, .big);
    parser.offset = offset;
    return value;
}

fn decompressChunk(allocator: Allocator, source: []const u8, output: []u8) !void {
    var reader: std.Io.Reader = .fixed(source);
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var decompressor: std.compress.flate.Decompress = .init(&reader, .gzip, &window);
    decompressor.reader.readSliceAll(output) catch return error.InvalidPdnChunk;
    var extra: [1]u8 = undefined;
    const count = decompressor.reader.readSliceShort(&extra) catch return error.InvalidPdnChunk;
    if (count != 0 or decompressor.err != null or reader.seek != source.len) return error.InvalidPdnChunk;
    _ = allocator;
}

fn compressChunk(allocator: Allocator, source: []const u8) ![]u8 {
    var compressed: std.Io.Writer.Allocating = try .initCapacity(allocator, 4096);
    defer compressed.deinit();
    var window: [std.compress.flate.max_window_len]u8 = undefined;
    var compressor = try std.compress.flate.Compress.init(&compressed.writer, &window, .gzip, .default);
    try compressor.writer.writeAll(source);
    try compressor.finish();
    return compressed.toOwnedSlice();
}

fn decodeInternal(allocator: Allocator, bytes: []const u8) !Document {
    if (bytes.len > max_file_size) return error.PdnTooLarge;
    if (bytes.len < 11 or !std.mem.startsWith(u8, bytes, "PDN3")) return error.InvalidPdnHeader;
    const header_length = @as(u32, bytes[4]) | (@as(u32, bytes[5]) << 8) | (@as(u32, bytes[6]) << 16);
    if (header_length > 16 * 1024 * 1024 or header_length > bytes.len - 9) return error.InvalidPdnHeader;
    const body_start = 7 + header_length;
    if (body_start + 2 > bytes.len or !std.mem.eql(u8, bytes[body_start..][0..2], "\x00\x01")) return error.InvalidPdnHeader;
    var parser = Parser.init(allocator, bytes[body_start + 2 ..]);
    defer parser.deinit();
    const root = try parser.parse();
    const width_value = try intField(&parser, root, "width");
    const height_value = try intField(&parser, root, "height");
    if (width_value <= 0 or height_value <= 0 or width_value > std.math.maxInt(u32) or height_value > std.math.maxInt(u32)) return error.InvalidPdnDimensions;
    const width: u32 = @intCast(width_value);
    const height: u32 = @intCast(height_value);
    try @import("surface.zig").validateDimensions(width, height);
    const collection = try field(&parser, root, "layers");
    const layer_values = try resolve(&parser, try field(&parser, collection, "ArrayList__items"));
    if (layer_values != .array) return error.InvalidPdnLayers;
    const layer_count_value = try intField(&parser, collection, "ArrayList__size");
    if (layer_count_value <= 0 or layer_count_value > 256 or layer_count_value > layer_values.array.items.len) return error.InvalidPdnLayers;
    const total_pixels = @as(u64, width) * height * @as(u64, @intCast(layer_count_value));
    if (total_pixels > @import("surface.zig").max_pixels) return error.PdnTooLarge;
    var document = Document{ .allocator = allocator, .width = width, .height = height };
    errdefer document.deinit();
    for (0..@intCast(layer_count_value)) |index| {
        const source_layer = try resolve(&parser, layer_values.array.items[index]);
        const properties = try field(&parser, source_layer, "Layer_properties");
        const name = try stringField(&parser, properties, "name");
        try document.addLayer(if (name.len == 0) "Layer" else name);
        const layer = &document.layers.items[document.active];
        layer.visible = try boolField(&parser, properties, "visible");
        const opacity = try intField(&parser, properties, "opacity");
        if (opacity < 0 or opacity > 255) return error.InvalidPdnOpacity;
        layer.opacity = @intCast(opacity);
        layer.mode = try layerMode(&parser, properties);
        const layer_width = try intField(&parser, source_layer, "Layer_width");
        const layer_height = try intField(&parser, source_layer, "Layer_height");
        if (layer_width != width or layer_height != height) return error.InvalidPdnDimensions;
        const surface = try field(&parser, source_layer, "surface");
        const stride_value = try intField(&parser, surface, "stride");
        const scan0 = try field(&parser, surface, "scan0");
        const length_value = try intField(&parser, scan0, "length64");
        if (stride_value < @as(i64, width) * 4 or stride_value > @as(i64, width) * 8 or length_value != stride_value * height or length_value > max_file_size) return error.InvalidPdnSurface;
        const stride: usize = @intCast(stride_value);
        const length: usize = @intCast(length_value);
        const format = try parser.byte();
        if (format > 1) return error.UnsupportedPdnCompression;
        const chunk_size = try readChunkInteger(&parser, u32);
        if (chunk_size == 0 or chunk_size > 16 * 1024 * 1024) return error.InvalidPdnChunk;
        const chunk_count = std.math.divCeil(usize, length, chunk_size) catch return error.InvalidPdnChunk;
        var raw = try allocator.alloc(u8, length);
        defer allocator.free(raw);
        var found = try allocator.alloc(bool, chunk_count);
        defer allocator.free(found);
        @memset(found, false);
        for (0..chunk_count) |_| {
            const chunk_index = try readChunkInteger(&parser, u32);
            const data_size = try readChunkInteger(&parser, u32);
            if (chunk_index >= chunk_count or found[chunk_index] or data_size > parser.bytes.len - parser.offset) return error.InvalidPdnChunk;
            found[chunk_index] = true;
            const start = @as(usize, chunk_index) * chunk_size;
            const target = raw[start..@min(length, start + chunk_size)];
            const source = try parser.take(data_size);
            if (format == 0) try decompressChunk(allocator, source, target) else {
                if (source.len != target.len) return error.InvalidPdnChunk;
                @memcpy(target, source);
            }
        }
        for (0..height) |row| for (0..width) |column| {
            const offset = row * stride + column * 4;
            try layer.pixels.set(@intCast(column), @intCast(row), .{ .blue = raw[offset], .green = raw[offset + 1], .red = raw[offset + 2], .alpha = raw[offset + 3] });
        };
    }
    return document;
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Document {
    return decodeInternal(allocator, bytes) catch |err| switch (err) {
        error.WriteFailed => error.OutOfMemory,
        else => err,
    };
}

const Writer = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,
    next_id: i32 = 2,

    fn deinit(self: *Writer) void {
        self.bytes.deinit(self.allocator);
    }

    fn raw(self: *Writer, value: []const u8) !void {
        try self.bytes.appendSlice(self.allocator, value);
    }

    fn byte(self: *Writer, value: u8) !void {
        try self.bytes.append(self.allocator, value);
    }

    fn integer(self: *Writer, comptime T: type, value: T, endian: std.builtin.Endian) !void {
        var encoded: [@sizeOf(T)]u8 = undefined;
        std.mem.writeInt(T, &encoded, value, endian);
        try self.raw(&encoded);
    }

    fn sevenBit(self: *Writer, initial: usize) !void {
        var value = initial;
        while (value >= 0x80) {
            try self.byte(@as(u8, @truncate(value)) | 0x80);
            value >>= 7;
        }
        try self.byte(@intCast(value));
    }

    fn stringBytes(self: *Writer, value: []const u8) !void {
        if (value.len > max_string or !std.unicode.utf8ValidateSlice(value)) return error.InvalidPdnString;
        try self.sevenBit(value.len);
        try self.raw(value);
    }

    fn string(self: *Writer, value: []const u8) !void {
        try self.byte(6);
        const id = self.takeId();
        try self.integer(i32, id, .little);
        try self.stringBytes(value);
    }

    fn primitive(self: *Writer, kind: u8, value: anytype) !void {
        try self.byte(8);
        try self.byte(kind);
        try self.integer(@TypeOf(value), value, .little);
    }

    fn boolean(self: *Writer, value: bool) !void {
        try self.byte(8);
        try self.byte(1);
        try self.byte(@intFromBool(value));
    }

    fn reference(self: *Writer, id: i32) !void {
        try self.byte(9);
        try self.integer(i32, id, .little);
    }

    fn takeId(self: *Writer) i32 {
        const result = self.next_id;
        self.next_id += 1;
        return result;
    }

    fn class(self: *Writer, id: i32, name: []const u8, library: i32, members: []const []const u8) !void {
        try self.byte(3);
        try self.integer(i32, id, .little);
        try self.stringBytes(name);
        try self.integer(i32, @intCast(members.len), .little);
        for (members) |member| try self.stringBytes(member);
        try self.integer(i32, library, .little);
    }

    fn objectArray(self: *Writer, id: i32, count: usize) !void {
        try self.byte(16);
        try self.integer(i32, id, .little);
        try self.integer(i32, @intCast(count), .little);
    }
};

fn pdnBlendMode(mode: blend.Mode) !i32 {
    return switch (mode) {
        .normal => 0,
        .multiply => 1,
        .additive => 2,
        .color_burn => 3,
        .color_dodge => 4,
        .reflect => 5,
        .glow => 6,
        .overlay => 7,
        .difference => 8,
        .negation => 9,
        .lighten => 10,
        .darken => 11,
        .screen => 12,
        .xor => 13,
        else => error.UnsupportedPdnBlendMode,
    };
}

fn blendClassName(code: i32) []const u8 {
    return switch (code) {
        0 => "PaintDotNet.UserBlendOps+NormalBlendOp",
        1 => "PaintDotNet.UserBlendOps+MultiplyBlendOp",
        2 => "PaintDotNet.UserBlendOps+AdditiveBlendOp",
        3 => "PaintDotNet.UserBlendOps+ColorBurnBlendOp",
        4 => "PaintDotNet.UserBlendOps+ColorDodgeBlendOp",
        5 => "PaintDotNet.UserBlendOps+ReflectBlendOp",
        6 => "PaintDotNet.UserBlendOps+GlowBlendOp",
        7 => "PaintDotNet.UserBlendOps+OverlayBlendOp",
        8 => "PaintDotNet.UserBlendOps+DifferenceBlendOp",
        9 => "PaintDotNet.UserBlendOps+NegationBlendOp",
        10 => "PaintDotNet.UserBlendOps+LightenBlendOp",
        11 => "PaintDotNet.UserBlendOps+DarkenBlendOp",
        12 => "PaintDotNet.UserBlendOps+ScreenBlendOp",
        13 => "PaintDotNet.UserBlendOps+XorBlendOp",
        else => unreachable,
    };
}

fn writePdnLayer(writer: *Writer, layer: anytype, width: u32, height: u32, id: i32) !void {
    const code = try pdnBlendMode(layer.mode);
    const bitmap_properties = writer.takeId();
    const surface_id = writer.takeId();
    const memory_id = writer.takeId();
    const layer_properties = writer.takeId();
    try writer.class(id, "PaintDotNet.BitmapLayer", 2, &.{ "properties", "surface", "Layer+isDisposed", "Layer+width", "Layer+height", "Layer+properties" });
    try writer.class(bitmap_properties, "PaintDotNet.BitmapLayer+BitmapLayerProperties", 2, &.{"blendOp"});
    const blend_id = writer.takeId();
    try writer.class(blend_id, blendClassName(code), 2, &.{});
    try writer.class(surface_id, "PaintDotNet.Surface", 34, &.{ "width", "height", "stride", "scan0" });
    try writer.primitive(8, @as(i32, @intCast(width)));
    try writer.primitive(8, @as(i32, @intCast(height)));
    const stride = std.math.mul(u32, width, 4) catch return error.PdnTooLarge;
    try writer.primitive(8, @as(i32, @intCast(stride)));
    try writer.class(memory_id, "PaintDotNet.MemoryBlock", 34, &.{ "length64", "hasParent", "deferred" });
    const length = std.math.mul(usize, @as(usize, stride), height) catch return error.PdnTooLarge;
    if (length > max_file_size) return error.PdnTooLarge;
    try writer.primitive(9, @as(i64, @intCast(length)));
    try writer.boolean(false);
    try writer.boolean(true);
    try writer.boolean(false);
    try writer.primitive(8, @as(i32, @intCast(width)));
    try writer.primitive(8, @as(i32, @intCast(height)));
    try writer.class(layer_properties, "PaintDotNet.Layer+LayerProperties", 2, &.{ "name", "userMetadataItems", "visible", "isBackground", "opacity", "blendMode" });
    try writer.string(layer.name);
    const metadata_id = writer.takeId();
    try writer.objectArray(metadata_id, 0);
    try writer.boolean(layer.visible);
    try writer.boolean(false);
    try writer.primitive(2, layer.opacity);
    const mode_id = writer.takeId();
    try writer.class(mode_id, "PaintDotNet.LayerBlendMode", 2, &.{"value__"});
    try writer.primitive(8, code);
}

fn encodeInternal(allocator: Allocator, document: Document, rasterize_groups: bool) ![]u8 {
    if (document.width == 0 or document.height == 0 or document.layers.items.len == 0 or document.layers.items.len > 256) return error.InvalidPdnDocument;
    var layer_count: usize = 0;
    for (document.layers.items) |layer| {
        if (!rasterize_groups and (layer.group or layer.parent != null)) return error.UnsupportedPdnGroups;
        if (layer.parent != null) {
            var ancestor = layer.parent;
            var depth: usize = 0;
            while (ancestor) |id| {
                const parent = document.layers.items[document.layerIndex(id) orelse return error.InvalidParent];
                if (!parent.group or depth >= 32) return error.InvalidParent;
                ancestor = parent.parent;
                depth += 1;
            }
            continue;
        }
        layer_count += 1;
        _ = try pdnBlendMode(layer.mode);
    }
    const total_pixels = @as(u64, document.width) * document.height * layer_count;
    if (total_pixels > @import("surface.zig").max_pixels) return error.PdnTooLarge;

    var writer = Writer{ .allocator = allocator };
    defer writer.deinit();
    const header = try std.fmt.allocPrint(allocator, "<pdnImage width=\"{d}\" height=\"{d}\" layers=\"{d}\" savedWithVersion=\"4.21.6589.7045\"></pdnImage>", .{ document.width, document.height, layer_count });
    defer allocator.free(header);
    if (header.len > 0x00ff_ffff) return error.PdnHeaderTooLarge;
    try writer.raw("PDN3");
    try writer.byte(@truncate(header.len));
    try writer.byte(@truncate(header.len >> 8));
    try writer.byte(@truncate(header.len >> 16));
    try writer.raw(header);
    try writer.raw("\x00\x01");
    try writer.byte(0);
    try writer.integer(i32, 1, .little);
    try writer.integer(i32, -1, .little);
    try writer.integer(i32, 1, .little);
    try writer.integer(i32, 0, .little);
    try writer.byte(12);
    try writer.integer(i32, 2, .little);
    try writer.stringBytes("PaintDotNet.Data, Version=4.21.6589.7045, Culture=neutral, PublicKeyToken=null");
    try writer.byte(12);
    try writer.integer(i32, 34, .little);
    try writer.stringBytes("PaintDotNet.Core, Version=4.21.6589.7045, Culture=neutral, PublicKeyToken=null");

    const layers_id = writer.takeId();
    const array_id = writer.takeId();
    const version_id = writer.takeId();
    const metadata_id = writer.takeId();
    try writer.class(1, "PaintDotNet.Document", 2, &.{ "isDisposed", "layers", "width", "height", "savedWith", "userMetadataItems" });
    try writer.boolean(false);
    try writer.class(layers_id, "PaintDotNet.LayerList", 2, &.{ "parent", "ArrayList+_items", "ArrayList+_size", "ArrayList+_version" });
    try writer.reference(1);
    try writer.objectArray(array_id, layer_count);
    for (document.layers.items) |layer| {
        if (layer.parent == null) try writePdnLayer(&writer, layer, document.width, document.height, writer.takeId());
    }
    try writer.primitive(8, @as(i32, @intCast(layer_count)));
    try writer.primitive(8, @as(i32, @intCast(layer_count)));
    try writer.primitive(8, @as(i32, @intCast(document.width)));
    try writer.primitive(8, @as(i32, @intCast(document.height)));
    try writer.class(version_id, "System.Version", 2, &.{ "Major", "Minor", "Build", "Revision" });
    try writer.primitive(8, @as(i32, 4));
    try writer.primitive(8, @as(i32, 21));
    try writer.primitive(8, @as(i32, 6589));
    try writer.primitive(8, @as(i32, 7045));
    try writer.objectArray(metadata_id, 0);
    try writer.byte(11);

    const raw_layer_size = @as(u64, document.width) * document.height * 4;
    if (raw_layer_size > max_file_size) return error.PdnTooLarge;
    for (document.layers.items, 0..) |source, index| {
        if (source.parent != null) continue;
        var layer = source;
        if (source.group) {
            layer.pixels = try document.compositeGroupContents(index);
            layer.offset_x = 0;
            layer.offset_y = 0;
        }
        defer if (source.group) layer.pixels.deinit();
        try writer.byte(0);
        try writer.integer(u32, pdn_chunk_size, .big);
        var offset: usize = 0;
        const layer_end: usize = @intCast(raw_layer_size);
        var chunk_index: u32 = 0;
        while (offset < layer_end) : (chunk_index += 1) {
            const count: usize = @intCast(@min(pdn_chunk_size, layer_end - offset));
            const raw = try allocator.alloc(u8, count);
            defer allocator.free(raw);
            for (0..count / 4) |pixel_offset| {
                const pixel_index = offset / 4 + pixel_offset;
                const column: u32 = @intCast(pixel_index % document.width);
                const row: u32 = @intCast(pixel_index / document.width);
                const source_x: i64 = @as(i64, column) - layer.offset_x;
                const source_y: i64 = @as(i64, row) - layer.offset_y;
                const color = if (source_x < 0 or source_y < 0 or source_x >= layer.pixels.width or source_y >= layer.pixels.height)
                    @import("color.zig").Color.transparent
                else
                    layer.pixels.get(@intCast(source_x), @intCast(source_y));
                const bgra = [_]u8{ color.blue, color.green, color.red, color.alpha };
                @memcpy(raw[pixel_offset * 4 ..][0..4], &bgra);
            }
            {
                const compressed = try compressChunk(allocator, raw);
                defer allocator.free(compressed);
                try writer.integer(u32, chunk_index, .big);
                try writer.integer(u32, @intCast(compressed.len), .big);
                try writer.raw(compressed);
            }
            offset += count;
        }
    }
    if (writer.bytes.items.len > max_file_size) return error.PdnTooLarge;
    return writer.bytes.toOwnedSlice(allocator);
}

pub fn encode(allocator: Allocator, document: Document) ![]u8 {
    return encodeInternal(allocator, document, false);
}

pub fn encodeRasterizedGroups(allocator: Allocator, document: Document) ![]u8 {
    return encodeInternal(allocator, document, true);
}

test "PDN export round trips supported layer properties pixels and offsets" {
    var document = try Document.init(std.testing.allocator, 8, 6);
    defer document.deinit();
    document.allocator.free(document.layers.items[0].name);
    document.layers.items[0].name = try document.allocator.dupe(u8, "Canvas");
    try document.layers.items[0].pixels.set(1, 2, .{ .red = 25, .green = 70, .blue = 180, .alpha = 255 });
    try document.addLayer("Offset Color Dodge");
    const layer = &document.layers.items[document.active];
    layer.mode = .color_dodge;
    layer.visible = false;
    layer.opacity = 173;
    layer.offset_x = 2;
    layer.offset_y = 1;
    try layer.pixels.set(3, 2, .{ .red = 210, .green = 120, .blue = 40, .alpha = 211 });

    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\x1f\x8b") != null);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(document.width, decoded.width);
    try std.testing.expectEqual(document.height, decoded.height);
    try std.testing.expectEqual(document.layers.items.len, decoded.layers.items.len);
    try std.testing.expectEqualStrings("Offset Color Dodge", decoded.layers.items[1].name);
    try std.testing.expectEqual(blend.Mode.color_dodge, decoded.layers.items[1].mode);
    try std.testing.expect(!decoded.layers.items[1].visible);
    try std.testing.expectEqual(@as(u8, 173), decoded.layers.items[1].opacity);
    try std.testing.expect(decoded.layers.items[1].pixels.get(5, 3).eql(.{ .red = 210, .green = 120, .blue = 40, .alpha = 211 }));
    try std.testing.expect(decoded.layers.items[1].pixels.get(3, 2).eql(.transparent));
}

test "PDN export round trips every Paint.NET 4 blend mode" {
    const modes = [_]blend.Mode{
        .normal,
        .multiply,
        .additive,
        .color_burn,
        .color_dodge,
        .reflect,
        .glow,
        .overlay,
        .difference,
        .negation,
        .lighten,
        .darken,
        .screen,
        .xor,
    };
    var document = try Document.init(std.testing.allocator, 1, 1);
    defer document.deinit();
    for (modes[1..], 1..) |mode, index| {
        const name = try std.fmt.allocPrint(std.testing.allocator, "Mode {d}", .{index});
        defer std.testing.allocator.free(name);
        try document.addLayer(name);
        document.layers.items[index].mode = mode;
    }

    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(modes.len, decoded.layers.items.len);
    for (modes, decoded.layers.items) |expected, layer|
        try std.testing.expectEqual(expected, layer.mode);
}

test "PDN export rejects unrepresentable groups and blend modes" {
    var document = try Document.init(std.testing.allocator, 2, 2);
    defer document.deinit();
    document.layers.items[0].group = true;
    try std.testing.expectError(error.UnsupportedPdnGroups, encode(std.testing.allocator, document));
    document.layers.items[0].group = false;
    document.layers.items[0].mode = .soft_light;
    try std.testing.expectError(error.UnsupportedPdnBlendMode, encode(std.testing.allocator, document));
}

test "PDN export rasterizes top level groups into bitmap layers on request" {
    var document = try Document.init(std.testing.allocator, 4, 4);
    defer document.deinit();
    try document.layers.items[0].pixels.set(3, 3, .{ .red = 9, .green = 8, .blue = 7, .alpha = 255 });
    try document.addLayer("Group");
    const group_id = document.layers.items[document.active].id;
    document.layers.items[document.active].group = true;
    document.layers.items[document.active].offset_x = 1;
    document.layers.items[document.active].offset_y = 1;
    try document.addLayer("Child");
    try document.setParent(document.active, group_id);
    try document.layers.items[document.active].pixels.set(0, 0, .{ .red = 200, .green = 100, .blue = 50, .alpha = 255 });

    try std.testing.expectError(error.UnsupportedPdnGroups, encode(std.testing.allocator, document));
    const bytes = try encodeRasterizedGroups(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(usize, 2), decoded.layers.items.len);
    try std.testing.expect(decoded.layers.items[0].pixels.get(3, 3).eql(.{ .red = 9, .green = 8, .blue = 7, .alpha = 255 }));
    try std.testing.expect(decoded.layers.items[1].pixels.get(1, 1).eql(.{ .red = 200, .green = 100, .blue = 50, .alpha = 255 }));
    try std.testing.expect(decoded.layers.items[1].pixels.get(0, 0).eql(.transparent));
}

test "PDN export round trips layers spanning multiple chunk boundaries" {
    // 640x480 is 1,228,800 raw bytes per layer, so each layer spans more than
    // one 1 MiB chunk and the second layer must restart chunk indices at 0.
    var document = try Document.init(std.testing.allocator, 640, 480);
    defer document.deinit();
    try document.layers.items[0].pixels.set(0, 0, .{ .red = 1, .green = 2, .blue = 3, .alpha = 255 });
    try document.layers.items[0].pixels.set(639, 479, .{ .red = 4, .green = 5, .blue = 6, .alpha = 255 });
    try document.addLayer("Offset");
    const layer = &document.layers.items[document.active];
    layer.mode = .screen;
    layer.opacity = 91;
    layer.offset_x = 5;
    layer.offset_y = 7;
    try layer.pixels.set(0, 0, .{ .red = 200, .green = 100, .blue = 50, .alpha = 220 });
    try layer.pixels.set(634, 472, .{ .red = 9, .green = 8, .blue = 7, .alpha = 6 });

    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(u32, 640), decoded.width);
    try std.testing.expectEqual(@as(u32, 480), decoded.height);
    try std.testing.expectEqual(@as(usize, 2), decoded.layers.items.len);
    try std.testing.expect(decoded.layers.items[0].pixels.get(0, 0).eql(.{ .red = 1, .green = 2, .blue = 3, .alpha = 255 }));
    try std.testing.expect(decoded.layers.items[0].pixels.get(639, 479).eql(.{ .red = 4, .green = 5, .blue = 6, .alpha = 255 }));
    try std.testing.expectEqual(blend.Mode.screen, decoded.layers.items[1].mode);
    try std.testing.expectEqual(@as(u8, 91), decoded.layers.items[1].opacity);
    try std.testing.expect(decoded.layers.items[1].pixels.get(5, 7).eql(.{ .red = 200, .green = 100, .blue = 50, .alpha = 220 }));
    try std.testing.expect(decoded.layers.items[1].pixels.get(639, 479).eql(.{ .red = 9, .green = 8, .blue = 7, .alpha = 6 }));
    try std.testing.expect(decoded.layers.items[1].pixels.get(0, 0).eql(.transparent));
}

test "PDN rejects malformed headers and unsupported legacy streams" {
    try std.testing.expectError(error.InvalidPdnHeader, decode(std.testing.allocator, "not pdn"));
    const bytes = "PDN3\x00\x00\x00\x00\x00\x00\x01";
    try std.testing.expectError(error.InvalidPdnHeader, decode(std.testing.allocator, bytes));
}

test "PDN reads a Paint.NET 4.2 document written by the real application" {
    // 800x600, 14 layers from Paint.NET 4.21 (pypdn's FlattenBlendTest.pdn):
    // each blend mode once, plus a sparse top layer. The NRBF stream uses
    // `Layer+properties`-style member names, a `BinaryArray` for the
    // collection version, and big-endian chunk headers. Expected values were
    // read from pypdn and the flattened result matches it pixel for pixel.
    const fixture = @embedFile("pdn_42_fixture.pdn");
    var document = try decode(std.testing.allocator, fixture);
    defer document.deinit();
    try std.testing.expectEqual(@as(u32, 800), document.width);
    try std.testing.expectEqual(@as(u32, 600), document.height);
    try std.testing.expectEqual(@as(usize, 14), document.layers.items.len);
    try std.testing.expectEqualStrings("Background", document.layers.items[0].name);
    try std.testing.expectEqualStrings("XOR", document.layers.items[13].name);
    try std.testing.expect(document.layers.items[0].visible);
    try std.testing.expect(!document.layers.items[1].visible);
    try std.testing.expectEqual(@as(u8, 255), document.layers.items[0].opacity);
    try std.testing.expectEqual(blend.Mode.multiply, document.layers.items[1].mode);
    try std.testing.expectEqual(blend.Mode.xor, document.layers.items[13].mode);
    try std.testing.expect(document.layers.items[0].pixels.get(0, 0).eql(.{ .red = 35, .green = 128, .blue = 255, .alpha = 255 }));
    try std.testing.expect(document.layers.items[2].pixels.get(241, 110).eql(.{ .red = 128, .blue = 255, .alpha = 255 }));
    try std.testing.expect(document.layers.items[13].pixels.get(284, 175).eql(.{ .red = 187, .green = 112, .blue = 200, .alpha = 255 }));
    try std.testing.expectEqual(@as(u8, 0), document.layers.items[13].pixels.get(0, 0).alpha);
}
