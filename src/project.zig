const std = @import("std");
const Document = @import("document.zig").Document;
const Color = @import("color.zig").Color;
const Mode = @import("blend.zig").Mode;
const Allocator = std.mem.Allocator;
const tile_side = @import("surface.zig").tile_side;
const magic_v1 = "PZDOC001";
const magic_v2 = "PZDOC002";
const magic_v3 = "PZDOC003";
const magic_v4 = "PZDOC004";
const magic_v5 = "PZDOC005";
const magic_v6 = "PZDOC006";
const magic = "PZDOC007";
const vector_magic = "PZDOC008";
pub const max_file_size = 256 * 1024 * 1024;

pub fn encode(allocator: Allocator, document: Document) ![]u8 {
    const pixels: u64 = @as(u64, document.width) * document.height * 4;
    const extended = document.vector != null or document.frame_count > 1 or document.frame_delays[0] != 10 or for (document.layers.items) |layer| {
        if (layer.joined) break true;
    } else false;
    var total: u64 = 37 + if (document.icc) |bytes| @as(u64, @intCast(bytes.len)) else 0;
    if (extended) total += 2 + @as(u64, document.frame_count) * 2 + document.layers.items.len * 2;
    if (document.vector) |source| total += 8 + source.bytes.len;
    for (document.layers.items) |layer| {
        total += pixels + layer.name.len + 24;
        if (layer.text) |text| total += 22 + text.content.len;
    }
    if (document.selection != null) total += pixels / 4;
    if (total > max_file_size) return error.ProjectTooLarge;
    const bytes = try allocator.alloc(u8, @intCast(total));
    errdefer allocator.free(bytes);
    var cursor: usize = 0;
    @memcpy(bytes[cursor..][0..magic.len], if (document.vector != null) vector_magic else if (extended) magic else magic_v6);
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
    bytes[cursor] = @backingInt(document.profile);
    std.mem.writeInt(u32, bytes[cursor + 1 ..][0..4], document.next_layer_id, .little);
    std.mem.writeInt(u32, bytes[cursor + 5 ..][0..4], if (document.icc) |profile| @intCast(profile.len) else 0, .little);
    cursor += 9;
    if (document.icc) |profile| {
        @memcpy(bytes[cursor..][0..profile.len], profile);
        cursor += profile.len;
    }
    if (document.vector) |source| {
        std.mem.writeInt(u32, bytes[cursor..][0..4], source.layer_id, .little);
        std.mem.writeInt(u32, bytes[cursor + 4 ..][0..4], @intCast(source.bytes.len), .little);
        @memcpy(bytes[cursor + 8 ..][0..source.bytes.len], source.bytes);
        cursor += 8 + source.bytes.len;
    }
    if (extended) {
        std.mem.writeInt(u16, bytes[cursor..][0..2], document.frame_count, .little);
        cursor += 2;
        for (document.frame_delays[0..document.frame_count]) |delay| {
            std.mem.writeInt(u16, bytes[cursor..][0..2], delay, .little);
            cursor += 2;
        }
    }
    for (document.layers.items) |layer| {
        if (extended) {
            bytes[cursor..][0..2].* = .{ layer.frame, @intFromBool(layer.joined) };
            cursor += 2;
        }
        std.mem.writeInt(u32, bytes[cursor..][0..4], layer.id, .little);
        std.mem.writeInt(u32, bytes[cursor + 4 ..][0..4], layer.parent orelse 0, .little);
        bytes[cursor + 8] = @intFromBool(layer.group);
        bytes[cursor + 9] = @intFromBool(layer.clipping);
        std.mem.writeInt(i32, bytes[cursor + 10 ..][0..4], layer.offset_x, .little);
        std.mem.writeInt(i32, bytes[cursor + 14 ..][0..4], layer.offset_y, .little);
        cursor += 18;
        std.mem.writeInt(u16, bytes[cursor..][0..2], @intCast(layer.name.len), .little);
        cursor += 2;
        bytes[cursor] = @intFromBool(layer.visible);
        bytes[cursor + 1] = layer.opacity;
        bytes[cursor + 2] = @backingInt(layer.mode);
        bytes[cursor + 3] = @as(u8, @intFromBool(layer.locked)) | (if (layer.text != null) @as(u8, 2) else 0);
        cursor += 4;
        @memcpy(bytes[cursor..][0..layer.name.len], layer.name);
        cursor += layer.name.len;
        for (0..document.height) |row| {
            const tile_row = row / tile_side;
            const tile_inner_row = row % tile_side;
            var column: usize = 0;
            while (column < document.width) {
                const tile_column = column / tile_side;
                const span = @min(tile_side - column % tile_side, document.width - column);
                if (layer.pixels.tiles[tile_row * layer.pixels.columns + tile_column]) |tile| {
                    const source = std.mem.sliceAsBytes(tile.pixels[tile_inner_row * tile_side + column % tile_side ..][0..span]);
                    @memcpy(bytes[cursor..][0 .. span * 4], source);
                } else @memset(bytes[cursor..][0 .. span * 4], 0);
                cursor += span * 4;
                column += span;
            }
        }
        if (layer.text) |text| {
            std.mem.writeInt(i32, bytes[cursor..][0..4], text.horizontal, .little);
            std.mem.writeInt(i32, bytes[cursor + 4 ..][0..4], text.vertical, .little);
            std.mem.writeInt(u16, bytes[cursor + 8 ..][0..2], text.size, .little);
            bytes[cursor + 10 ..][0..4].* = .{ text.color.red, text.color.green, text.color.blue, text.color.alpha };
            std.mem.writeInt(u32, bytes[cursor + 14 ..][0..4], @intCast(text.content.len), .little);
            bytes[cursor + 18 ..][0..4].* = .{ @backingInt(text.font_family), @intFromBool(text.bold), @intFromBool(text.italic), @backingInt(text.alignment) };
            cursor += 22;
            @memcpy(bytes[cursor..][0..text.content.len], text.content);
            cursor += text.content.len;
        }
    }
    if (document.selection) |selection| for (0..document.height) |row| {
        const tile_row = row / tile_side;
        const tile_inner_row = row % tile_side;
        var column: usize = 0;
        while (column < document.width) {
            const tile_column = column / tile_side;
            const span = @min(tile_side - column % tile_side, document.width - column);
            if (selection.mask.tiles[tile_row * selection.mask.columns + tile_column]) |tile| {
                for (0..span) |offset| bytes[cursor + offset] = tile.pixels[tile_inner_row * tile_side + column % tile_side + offset].alpha;
            } else @memset(bytes[cursor..][0..span], 0);
            cursor += span;
            column += span;
        }
    };
    std.mem.writeInt(u32, bytes[cursor..][0..4], @import("checksum.zig").hash(bytes[0..cursor]), .little);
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
    const version_eight = std.mem.startsWith(u8, bytes, vector_magic);
    if (bytes.len < 24 or (!version_eight and !std.mem.startsWith(u8, bytes, magic) and !std.mem.startsWith(u8, bytes, magic_v6) and !std.mem.startsWith(u8, bytes, magic_v5) and !std.mem.startsWith(u8, bytes, magic_v4) and !std.mem.startsWith(u8, bytes, magic_v3) and !std.mem.startsWith(u8, bytes, magic_v2) and !std.mem.startsWith(u8, bytes, magic_v1))) return error.InvalidProject;
    if (@import("checksum.zig").hash(bytes[0 .. bytes.len - 4]) != std.mem.readInt(u32, bytes[bytes.len - 4 ..][0..4], .little)) return error.ProjectChecksumMismatch;
    const version_seven = version_eight or std.mem.startsWith(u8, bytes, magic);
    const version_six = version_seven or std.mem.startsWith(u8, bytes, magic_v6);
    const version_five = version_six or std.mem.startsWith(u8, bytes, magic_v5);
    const version_four = version_five or std.mem.startsWith(u8, bytes, magic_v4);
    const version_three = version_four or std.mem.startsWith(u8, bytes, magic_v3);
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
    var next_id: u32 = 0;
    if (version_four) {
        const profile = try cursor.integer(u8);
        if (profile > 1) return error.InvalidProject;
        document.profile = @fromBackingInt(@intCast(profile));
        next_id = try cursor.integer(u32);
        const length = try cursor.integer(u32);
        if (length > 0) try document.assignIcc(try cursor.take(length));
    }
    if (version_eight) {
        const layer_id = try cursor.integer(u32);
        const length = try cursor.integer(u32);
        if (length == 0 or length > 32 * 1024 * 1024) return error.InvalidProject;
        try document.setVector(layer_id, try cursor.take(length));
    }
    if (version_seven) {
        document.frame_count = try cursor.integer(u16);
        if (document.frame_count == 0 or document.frame_count > layer_count) return error.InvalidProject;
        for (document.frame_delays[0..document.frame_count]) |*delay| {
            delay.* = try cursor.integer(u16);
            if (delay.* == 0) return error.InvalidProject;
        }
    }
    for (0..layer_count) |index| {
        const frame = if (version_seven) try cursor.integer(u8) else 0;
        const joined = if (version_seven) try cursor.integer(u8) else 0;
        const id = if (version_four) try cursor.integer(u32) else @as(u32, @intCast(index + 1));
        const parent_id = if (version_four) try cursor.integer(u32) else 0;
        const group = if (version_four) try cursor.integer(u8) else 0;
        const clipping = if (version_six) try cursor.integer(u8) else 0;
        const offset_x = if (version_four) try cursor.integer(i32) else 0;
        const offset_y = if (version_four) try cursor.integer(i32) else 0;
        if (id == 0 or group > 1 or clipping > 1 or joined > group or frame >= document.frame_count or @abs(@as(i64, offset_x)) > 1000000 or @abs(@as(i64, offset_y)) > 1000000) return error.InvalidProject;
        const name_length = try cursor.integer(u16);
        const metadata = try cursor.take(4);
        if (metadata[0] > 1 or metadata[2] >= std.enums.values(Mode).len or metadata[3] > (if (version_three) @as(u8, 3) else 0)) return error.InvalidProject;
        const name = try cursor.take(name_length);
        if (index == 0) try document.renameLayer(0, name) else try document.addLayer(name);
        const layer = &document.layers.items[index];
        for (document.layers.items[0..index]) |previous| if (previous.id == id) return error.InvalidProject;
        layer.id = id;
        layer.frame = frame;
        layer.joined = joined == 1;
        layer.parent = if (parent_id == 0) null else parent_id;
        layer.group = group == 1;
        layer.clipping = clipping == 1;
        layer.offset_x = offset_x;
        layer.offset_y = offset_y;
        layer.visible = metadata[0] != 0;
        layer.opacity = metadata[1];
        layer.mode = @fromBackingInt(@intCast(metadata[2]));
        layer.locked = metadata[3] & 1 != 0;
        const pixels = try cursor.take(@as(usize, width) * height * 4);
        for (0..height) |row| {
            const tile_row = row / tile_side;
            const tile_inner_row = row % tile_side;
            var column: usize = 0;
            while (column < width) {
                const tile_column = column / tile_side;
                const span = @min(tile_side - column % tile_side, width - column);
                const source = pixels[(row * width + column) * 4 ..][0 .. span * 4];
                const tile_index = tile_row * layer.pixels.columns + tile_column;
                if (layer.pixels.tiles[tile_index] != null or !std.mem.allEqual(u8, source, 0)) {
                    const destination = try layer.pixels.writableTile(tile_index);
                    @memcpy(std.mem.sliceAsBytes(destination[tile_inner_row * tile_side + column % tile_side ..][0..span]), source);
                }
                column += span;
            }
        }
        if (metadata[3] & 2 != 0) {
            const horizontal = try cursor.integer(i32);
            const vertical = try cursor.integer(i32);
            const size = try cursor.integer(u16);
            const color = try cursor.take(4);
            const length = try cursor.integer(u32);
            if (length > 65536) return error.InvalidText;
            const text_style = if (version_five) try cursor.take(4) else &[_]u8{ 0, 0, 0, 0 };
            if (text_style[0] >= std.enums.values(@import("text.zig").FontFamily).len or text_style[1] > 1 or text_style[2] > 1 or text_style[3] >= std.enums.values(@import("text.zig").Alignment).len) return error.InvalidText;
            layer.text = try @import("text.zig").Text.initStyled(allocator, try cursor.take(length), horizontal, vertical, size, Color.rgba(color[0], color[1], color[2], color[3]), .{
                .font_family = @fromBackingInt(@intCast(text_style[0])),
                .bold = text_style[1] == 1,
                .italic = text_style[2] == 1,
                .alignment = @fromBackingInt(@intCast(text_style[3])),
            });
        }
    }
    if (has_selection) {
        var selection = try @import("selection.zig").Selection.init(allocator, width, height);
        errdefer selection.deinit();
        for (0..height) |row| {
            const tile_row = row / tile_side;
            const tile_inner_row = row % tile_side;
            var column: usize = 0;
            while (column < width) {
                const tile_column = column / tile_side;
                const span = @min(tile_side - column % tile_side, width - column);
                const source = try cursor.take(span);
                var nonzero = false;
                for (source) |alpha| nonzero = nonzero or alpha != 0;
                if (nonzero) {
                    const destination = try selection.mask.writableTile(tile_row * selection.mask.columns + tile_column);
                    for (source, 0..) |alpha, offset| destination[tile_inner_row * tile_side + column % tile_side + offset].alpha = alpha;
                }
                column += span;
            }
        }
        document.selection = selection;
    }
    if (cursor.offset != cursor.bytes.len) return error.InvalidProject;
    document.active = active;
    if (version_four) {
        var roots: [256]bool = @splat(false);
        for (document.layers.items, 0..) |layer, index| {
            if (layer.id >= next_id) return error.InvalidProject;
            try document.setParent(index, layer.parent);
            if (layer.parent == null) roots[layer.frame] = true;
        }
        for (roots[0..document.frame_count]) |present| if (!present) return error.InvalidProject;
        document.next_layer_id = next_id;
    }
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

test "project v4 preserves group ancestry offsets and color profile" {
    var document = try Document.init(std.testing.allocator, 3, 2);
    defer document.deinit();
    try document.addLayer("Group");
    const group_id = document.layers.items[document.active].id;
    document.layers.items[document.active].group = true;
    try document.addLayer("Offset child");
    try document.setParent(document.active, group_id);
    document.layers.items[document.active].offset_x = -3;
    document.profile = .display_p3;
    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(@as(?u32, group_id), decoded.layers.items[2].parent);
    try std.testing.expect(decoded.layers.items[1].group);
    try std.testing.expectEqual(@as(i32, -3), decoded.layers.items[2].offset_x);
    try std.testing.expectEqual(@import("profile.zig").Profile.display_p3, decoded.profile);
}

test "project v5 preserves editable text style" {
    var document = try Document.init(std.testing.allocator, 8, 4);
    defer document.deinit();
    var text = try @import("text.zig").Text.initStyled(std.testing.allocator, "ZIG", 4, 1, 7, .white, .{ .font_family = .monospace, .bold = true, .italic = true, .alignment = .center });
    defer text.deinit(std.testing.allocator);
    try document.setText(text, null);
    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.startsWith(u8, bytes, "PZDOC006"));
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    const actual = decoded.layers.items[0].text.?;
    try std.testing.expectEqualStrings("ZIG", actual.content);
    try std.testing.expectEqual(@import("text.zig").FontFamily.monospace, actual.font_family);
    try std.testing.expect(actual.bold and actual.italic);
    try std.testing.expectEqual(@import("text.zig").Alignment.center, actual.alignment);
}

test "project v6 preserves clipping layers" {
    var document = try Document.init(std.testing.allocator, 2, 1);
    defer document.deinit();
    try document.addLayer("Clip");
    document.layers.items[document.active].clipping = true;
    const bytes = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(bytes);
    var decoded = try decode(std.testing.allocator, bytes);
    defer decoded.deinit();
    try std.testing.expect(decoded.layers.items[1].clipping);
    try std.testing.expect(!decoded.layers.items[0].clipping);
}

test "project v7 keeps joined layers separable and frame edits independent" {
    const allocator = std.testing.allocator;
    var document = try Document.init(allocator, 3, 2);
    defer document.deinit();
    const bottom = Color.rgba(175, 120, 220, 255);
    const ink = Color.rgba(70, 220, 115, 200);
    try document.activePixels().fill(bottom);
    try document.addLayer("Ink");
    try document.activePixels().set(0, 0, ink);
    document.layers.items[document.active].mode = .multiply;
    document.layers.items[document.active].opacity = 180;
    document.layers.items[document.active].offset_x = 1;
    var before = try document.composite();
    defer before.deinit();
    try document.joinLayers(false);
    var joined = try document.composite();
    defer joined.deinit();
    try std.testing.expectEqual(before.get(1, 0), joined.get(1, 0));
    try document.insertFrame(true);
    document.frame_delays[1] = 35;
    const bytes = try encode(allocator, document);
    defer allocator.free(bytes);
    try std.testing.expectEqualStrings("PZDOC007", bytes[0..8]);
    var reopened = try decode(allocator, bytes);
    defer reopened.deinit();
    try std.testing.expectEqual(1, reopened.activeFrame());
    try std.testing.expectEqualSlices(u16, &.{ 10, 35 }, reopened.frame_delays[0..2]);
    try reopened.duplicateLayer(reopened.active);
    try std.testing.expect(reopened.layers.items[reopened.active].joined);
    try reopened.splitLayer();
    const restored = reopened.layers.items[reopened.active];
    try std.testing.expectEqualStrings("Ink", restored.name);
    try std.testing.expectEqual(.multiply, restored.mode);
    try std.testing.expectEqual(180, restored.opacity);
    try std.testing.expectEqual(1, restored.offset_x);
    try std.testing.expectEqual(ink, restored.pixels.get(0, 0));
    try reopened.activePixels().set(0, 0, .transparent);
    try reopened.selectFrame(0);
    try std.testing.expect(reopened.layers.items[reopened.active].joined);
    try reopened.splitLayer();
    try std.testing.expectEqual(ink, reopened.activePixels().get(0, 0));
    var split = try reopened.composite();
    defer split.deinit();
    try std.testing.expectEqual(before.get(1, 0), split.get(1, 0));
}

test "project v4 text opens with default style" {
    var document = try Document.init(std.testing.allocator, 1, 1);
    defer document.deinit();
    try document.renameLayer(0, "L");
    var text = try @import("text.zig").Text.initStyled(std.testing.allocator, "A", 0, 0, 7, .white, .{ .font_family = .serif, .bold = true, .alignment = .right });
    defer text.deinit(std.testing.allocator);
    try document.setText(text, null);
    const current = try encode(std.testing.allocator, document);
    defer std.testing.allocator.free(current);
    // Drop both the v6 clipping byte and the v5 text-style bytes.
    const legacy = try std.testing.allocator.alloc(u8, current.len - 5);
    defer std.testing.allocator.free(legacy);
    // v4 has no clipping byte in the layer header and no text style after the content length.
    const clipping_offset = 42;
    const legacy_style = 79;
    const current_style = 80;
    @memcpy(legacy[0..clipping_offset], current[0..clipping_offset]);
    @memcpy(legacy[clipping_offset..legacy_style], current[clipping_offset + 1 .. current_style]);
    @memcpy(legacy[legacy_style..], current[current_style + 4 ..]);
    @memcpy(legacy[0..8], magic_v4);
    std.mem.writeInt(u32, legacy[legacy.len - 4 ..][0..4], @import("checksum.zig").hash(legacy[0 .. legacy.len - 4]), .little);
    var decoded = try decode(std.testing.allocator, legacy);
    defer decoded.deinit();
    const actual = decoded.layers.items[0].text.?;
    try std.testing.expectEqual(@import("text.zig").FontFamily.sans_serif, actual.font_family);
    try std.testing.expect(!actual.bold and !actual.italic);
    try std.testing.expectEqual(@import("text.zig").Alignment.left, actual.alignment);
}
