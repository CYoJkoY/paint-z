const std = @import("std");
const Document = @import("document.zig").Document;
const Color = @import("color.zig").Color;
const Mode = @import("blend.zig").Mode;
const Allocator = std.mem.Allocator;
const magic_v1 = "PZDOC001";
const magic_v2 = "PZDOC002";
const magic = "PZDOC003";
pub const max_file_size = 256 * 1024 * 1024;

pub fn encode(allocator: Allocator, document: Document) ![]u8 {
    const pixels: u64 = @as(u64, document.width) * document.height * 4;
    var total: u64 = 28;
    for (document.layers.items) |layer| {
        total += pixels + layer.name.len + 6;
        if (layer.text) |text| total += 18 + text.content.len;
    }
    if (document.selection != null) total += pixels / 4;
    if (total > max_file_size) return error.ProjectTooLarge;
    const bytes = try allocator.alloc(u8, @intCast(total));
    errdefer allocator.free(bytes);
    var cursor: usize = 0;
    @memcpy(bytes[cursor..][0..magic.len], magic);
    cursor += magic.len;
    std.mem.writeInt(u32, bytes[cursor..][0..4], document.width, .little);
    cursor += 4;
    std.mem.writeInt(u32, bytes[cursor..][0..4], document.height, .little);
    cursor += 4;
    std.mem.writeInt(u16, bytes[cursor..][0..2], @intCast(document.layers.items.len), .little);
    cursor += 2;
    std.mem.writeInt(u16, bytes[cursor..][0..2], @intCast(document.active), .little);
    cursor += 2;
    bytes[cursor] = @intFromBool(document.selection != null);
    @memset(bytes[cursor + 1 ..][0..3], 0);
    cursor += 4;
    for (document.layers.items) |layer| {
        std.mem.writeInt(u16, bytes[cursor..][0..2], @intCast(layer.name.len), .little);
        cursor += 2;
        bytes[cursor] = @intFromBool(layer.visible);
        bytes[cursor + 1] = layer.opacity;
        bytes[cursor + 2] = @backingInt(layer.mode);
        bytes[cursor + 3] = @as(u8, @intFromBool(layer.locked)) | (if (layer.text != null) @as(u8, 2) else 0);
        cursor += 4;
        @memcpy(bytes[cursor..][0..layer.name.len], layer.name);
        cursor += layer.name.len;
        for (0..document.height) |row| for (0..document.width) |column| {
            const value = layer.pixels.get(@intCast(column), @intCast(row));
            bytes[cursor..][0..4].* = .{ value.red, value.green, value.blue, value.alpha };
            cursor += 4;
        };
        if (layer.text) |text| {
            std.mem.writeInt(i32, bytes[cursor..][0..4], text.horizontal, .little);
            std.mem.writeInt(i32, bytes[cursor + 4 ..][0..4], text.vertical, .little);
            std.mem.writeInt(u16, bytes[cursor + 8 ..][0..2], text.size, .little);
            bytes[cursor + 10 ..][0..4].* = .{ text.color.red, text.color.green, text.color.blue, text.color.alpha };
            std.mem.writeInt(u32, bytes[cursor + 14 ..][0..4], @intCast(text.content.len), .little);
            cursor += 18;
            @memcpy(bytes[cursor..][0..text.content.len], text.content);
            cursor += text.content.len;
        }
    }
    if (document.selection) |selection| for (0..document.height) |row| for (0..document.width) |column| {
        bytes[cursor] = selection.coverage(@intCast(column), @intCast(row));
        cursor += 1;
    };
    std.mem.writeInt(u32, bytes[cursor..][0..4], std.hash.Crc32.hash(bytes[0..cursor]), .little);
    return bytes;
}

const Cursor = struct {
    bytes: []const u8,
    offset: usize = 0,

    fn take(self: *Cursor, count: usize) ![]const u8 {
        if (count > self.bytes.len - self.offset) return error.TruncatedProject;
        const result = self.bytes[self.offset..][0..count];
        self.offset += count;
        return result;
    }

    fn integer(self: *Cursor, comptime Integer: type) !Integer {
        const bytes = try self.take(@sizeOf(Integer));
        return std.mem.readInt(Integer, bytes[0..@sizeOf(Integer)], .little);
    }
};

pub fn decode(allocator: Allocator, bytes: []const u8) !Document {
    if (bytes.len > max_file_size) return error.ProjectTooLarge;
    if (bytes.len < 24 or (!std.mem.startsWith(u8, bytes, magic) and !std.mem.startsWith(u8, bytes, magic_v2) and !std.mem.startsWith(u8, bytes, magic_v1))) return error.InvalidProject;
    if (std.hash.Crc32.hash(bytes[0 .. bytes.len - 4]) != std.mem.readInt(u32, bytes[bytes.len - 4 ..][0..4], .little)) return error.ProjectChecksumMismatch;
    const version_three = std.mem.startsWith(u8, bytes, magic);
    const version_two = version_three or std.mem.startsWith(u8, bytes, magic_v2);
    var cursor: Cursor = .{ .bytes = bytes[0 .. bytes.len - 4], .offset = magic.len };
    const width = try cursor.integer(u32);
    const height = try cursor.integer(u32);
    try @import("surface.zig").validateDimensions(width, height);
    const layer_count = try cursor.integer(u16);
    const active = try cursor.integer(u16);
    if (layer_count == 0 or layer_count > 256 or active >= layer_count) return error.InvalidProject;
    var has_selection = false;
    if (version_two) {
        const metadata = try cursor.take(4);
        if (metadata[0] > 1 or metadata[1] != 0 or metadata[2] != 0 or metadata[3] != 0) return error.InvalidProject;
        has_selection = metadata[0] == 1;
    }
    if (@as(u64, width) * height * 4 * layer_count > bytes.len) return error.TruncatedProject;
    var document = try Document.init(allocator, width, height);
    errdefer document.deinit();
    for (0..layer_count) |index| {
        const name_length = try cursor.integer(u16);
        const metadata = try cursor.take(4);
        if (metadata[0] > 1 or metadata[2] >= std.enums.values(Mode).len or metadata[3] > (if (version_three) @as(u8, 3) else 0)) return error.InvalidProject;
        const name = try cursor.take(name_length);
        if (index == 0) try document.renameLayer(0, name) else try document.addLayer(name);
        const layer = &document.layers.items[index];
        layer.visible = metadata[0] != 0;
        layer.opacity = metadata[1];
        layer.mode = @fromBackingInt(@intCast(metadata[2]));
        layer.locked = metadata[3] & 1 != 0;
        const pixels = try cursor.take(@as(usize, width) * height * 4);
        for (0..height) |row| for (0..width) |column| {
            const pixel = pixels[(row * width + column) * 4 ..][0..4];
            try layer.pixels.set(@intCast(column), @intCast(row), Color.rgba(pixel[0], pixel[1], pixel[2], pixel[3]));
        };
        if (metadata[3] & 2 != 0) {
            const horizontal = try cursor.integer(i32);
            const vertical = try cursor.integer(i32);
            const size = try cursor.integer(u16);
            const color = try cursor.take(4);
            const length = try cursor.integer(u32);
            if (length > 65536) return error.InvalidText;
            layer.text = try @import("text.zig").Text.init(allocator, try cursor.take(length), horizontal, vertical, size, Color.rgba(color[0], color[1], color[2], color[3]));
        }
    }
    if (has_selection) {
        var selection = try @import("selection.zig").Selection.init(allocator, width, height);
        errdefer selection.deinit();
        for (0..height) |row| for (0..width) |column| {
            const alpha = try cursor.take(1);
            try selection.mask.set(@intCast(column), @intCast(row), .{ .alpha = alpha[0] });
        };
        document.selection = selection;
    }
    if (cursor.offset != cursor.bytes.len) return error.InvalidProject;
    document.active = active;
    return document;
}

fn allocationScenario(allocator: Allocator) !void {
    var document = try Document.init(allocator, 4, 3);
    defer document.deinit();
    try document.addLayer("Ink / 墨迹");
    try document.activePixels().set(3, 2, .white);
    document.layers.items[0].visible = false;
    document.layers.items[1].mode = .screen;
    const bytes = try encode(allocator, document);
    defer allocator.free(bytes);
    var decoded = try decode(allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(1, decoded.active);
    try std.testing.expectEqual(Mode.screen, decoded.layers.items[1].mode);
    try std.testing.expect(!decoded.layers.items[0].visible);
    try std.testing.expect(decoded.activePixels().get(3, 2).eql(.white));
}

test "project round trip and all allocation failure paths" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationScenario, .{});
}

test "project rejects corrupt and truncated data" {
    try std.testing.expectError(error.InvalidProject, decode(std.testing.allocator, "PZDOC001"));
    var document = try Document.init(std.testing.allocator, 1, 1);
    defer document.deinit();
    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    bytes[8] ^= 1;
    try std.testing.expectError(error.ProjectChecksumMismatch, decode(std.testing.allocator, bytes));
}
