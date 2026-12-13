const std = @import("std");
const Document = @import("document.zig").Document;
const Color = @import("color.zig").Color;
const Mode = @import("blend.zig").Mode;
const Allocator = std.mem.Allocator;
const magic = "PZDOC001";
pub const max_file_size = 256 * 1024 * 1024;

pub fn encode(allocator: Allocator, document: Document) ![]u8 {
    const pixels: u64 = @as(u64, document.width) * document.height * 4;
    var total: u64 = 24;
    for (document.layers.items) |layer| total += pixels + layer.name.len + 6;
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
    for (document.layers.items) |layer| {
        std.mem.writeInt(u16, bytes[cursor..][0..2], @intCast(layer.name.len), .little);
        cursor += 2;
        bytes[cursor] = @intFromBool(layer.visible);
        bytes[cursor + 1] = layer.opacity;
        bytes[cursor + 2] = @backingInt(layer.mode);
        bytes[cursor + 3] = 0;
        cursor += 4;
        @memcpy(bytes[cursor..][0..layer.name.len], layer.name);
        cursor += layer.name.len;
        for (0..document.height) |row| for (0..document.width) |column| {
            const value = layer.pixels.get(@intCast(column), @intCast(row));
            bytes[cursor..][0..4].* = .{ value.red, value.green, value.blue, value.alpha };
            cursor += 4;
        };
    }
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
    if (bytes.len < 24 or !std.mem.startsWith(u8, bytes, magic)) return error.InvalidProject;
    if (std.hash.Crc32.hash(bytes[0 .. bytes.len - 4]) != std.mem.readInt(u32, bytes[bytes.len - 4 ..][0..4], .little)) return error.ProjectChecksumMismatch;
    var cursor: Cursor = .{ .bytes = bytes[0 .. bytes.len - 4], .offset = magic.len };
    const width = try cursor.integer(u32);
    const height = try cursor.integer(u32);
    try @import("surface.zig").validateDimensions(width, height);
    const layer_count = try cursor.integer(u16);
    const active = try cursor.integer(u16);
    if (layer_count == 0 or layer_count > 256 or active >= layer_count) return error.InvalidProject;
    if (@as(u64, width) * height * 4 * layer_count > bytes.len) return error.TruncatedProject;
    var document = try Document.init(allocator, width, height);
    errdefer document.deinit();
    for (0..layer_count) |index| {
        const name_length = try cursor.integer(u16);
        const metadata = try cursor.take(4);
        if (metadata[0] > 1 or metadata[2] >= std.enums.values(Mode).len or metadata[3] != 0) return error.InvalidProject;
        const name = try cursor.take(name_length);
        if (index == 0) try document.renameLayer(0, name) else try document.addLayer(name);
        const layer = &document.layers.items[index];
        layer.visible = metadata[0] != 0;
        layer.opacity = metadata[1];
        layer.mode = @fromBackingInt(@intCast(metadata[2]));
        const pixels = try cursor.take(@as(usize, width) * height * 4);
        for (0..height) |row| for (0..width) |column| {
            const pixel = pixels[(row * width + column) * 4 ..][0..4];
            try layer.pixels.set(@intCast(column), @intCast(row), Color.rgba(pixel[0], pixel[1], pixel[2], pixel[3]));
        };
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
