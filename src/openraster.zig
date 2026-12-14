const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("document.zig").Document;
const Mode = @import("blend.zig").Mode;
const codec = @import("codec.zig");
const zip = @import("ora_zip.zig");
const xml = @import("ora_xml.zig");
pub const max_file_size = zip.limit;
const mimetype = "image/openraster";
const modes = .{
    .{ Mode.normal, "svg:src-over" },
    .{ Mode.multiply, "svg:multiply" },
    .{ Mode.screen, "svg:screen" },
    .{ Mode.overlay, "svg:overlay" },
    .{ Mode.darken, "svg:darken" },
    .{ Mode.lighten, "svg:lighten" },
    .{ Mode.color_dodge, "svg:color-dodge" },
    .{ Mode.color_burn, "svg:color-burn" },
    .{ Mode.hard_light, "svg:hard-light" },
    .{ Mode.soft_light, "svg:soft-light" },
    .{ Mode.difference, "svg:difference" },
};

fn modeName(mode: Mode) ![]const u8 {
    inline for (modes) |pair| if (mode == pair[0]) return pair[1];
    return error.UnsupportedOraBlendMode;
}

fn parseMode(name: []const u8) !Mode {
    inline for (modes) |pair| if (std.mem.eql(u8, name, pair[1])) return pair[0];
    return error.UnsupportedOraBlendMode;
}

pub fn isPath(path: []const u8) bool {
    return std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".ora");
}

pub fn encode(allocator: Allocator, document: Document) ![]u8 {
    if (document.profile != .srgb or document.icc != null) return error.UnsupportedOraProfile;
    return encodeInternal(allocator, document) catch |err| switch (err) {
        error.WriteFailed => error.OutOfMemory,
        else => err,
    };
}

fn writeLayer(writer: *std.Io.Writer, document: Document, index: usize, active: bool) !void {
    const layer = document.layers.items[index];
    const mode = try modeName(layer.mode);
    if (layer.group) {
        try writer.writeAll("<stack name=\"");
        try xml.escape(writer, layer.name);
        try writer.print("\" opacity=\"{d:.8}\" visibility=\"{s}\" composite-op=\"{s}\" x=\"{d}\" y=\"{d}\" selected=\"{s}\">\n", .{
            @as(f64, @floatFromInt(layer.opacity)) / 255,
            if (layer.visible) "visible" else "hidden",
            mode,
            layer.offset_x,
            layer.offset_y,
            if (active) "true" else "false",
        });
        try writeChildren(writer, document, layer.id);
        try writer.writeAll("</stack>\n");
    } else {
        var path_buffer: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "data/layer{d}.png", .{index});
        try writer.writeAll("<layer name=\"");
        try xml.escape(writer, layer.name);
        try writer.print("\" src=\"{s}\" x=\"{d}\" y=\"{d}\" opacity=\"{d:.8}\" visibility=\"{s}\" composite-op=\"{s}\" selected=\"{s}\"/>\n", .{
            path,
            layer.offset_x,
            layer.offset_y,
            @as(f64, @floatFromInt(layer.opacity)) / 255,
            if (layer.visible) "visible" else "hidden",
            mode,
            if (active) "true" else "false",
        });
    }
}

fn writeChildren(writer: *std.Io.Writer, document: Document, parent: ?u32) anyerror!void {
    var remaining = document.layers.items.len;
    while (remaining > 0) {
        remaining -= 1;
        if (document.layers.items[remaining].parent == parent) try writeLayer(writer, document, remaining, remaining == document.active);
    }
}

fn encodeInternal(allocator: Allocator, document: Document) ![]u8 {
    if (document.layers.items.len == 0 or document.layers.items.len > 256) return error.InvalidOraStack;
    if (@as(u64, document.width) * document.height * document.layers.items.len > @import("surface.zig").max_pixels) return error.OraTooLarge;
    var archive = zip.Encoder.init(allocator);
    defer archive.deinit();
    try archive.add("mimetype", mimetype);
    var stack: std.Io.Writer.Allocating = .init(allocator);
    defer stack.deinit();
    try stack.writer.print("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<image version=\"0.0.3\" w=\"{d}\" h=\"{d}\"><stack>\n", .{ document.width, document.height });
    try writeChildren(&stack.writer, document, null);
    try stack.writer.writeAll("</stack></image>\n");
    try archive.add("stack.xml", stack.written());
    for (document.layers.items, 0..) |layer, index| {
        if (layer.group) continue;
        var path_buffer: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "data/layer{d}.png", .{index});
        const png = try codec.encodePng(allocator, layer.pixels);
        defer allocator.free(png);
        try archive.add(path, png);
    }
    var composite = try document.composite();
    defer composite.deinit();
    const merged = try codec.encodePng(allocator, composite);
    defer allocator.free(merged);
    try archive.add("mergedimage.png", merged);
    const largest = @max(document.width, document.height);
    var thumbnail = try @import("transform.zig").surface(composite, .{ .resize = .{
        .width = if (largest <= 256) document.width else @max(1, document.width * 256 / largest),
        .height = if (largest <= 256) document.height else @max(1, document.height * 256 / largest),
        .filter = .bilinear,
    } });
    defer thumbnail.deinit();
    const preview = try codec.encodePng(allocator, thumbnail);
    defer allocator.free(preview);
    try archive.add("Thumbnails/thumbnail.png", preview);
    return archive.finish();
}

fn number(comptime Integer: type, value: []const u8) !Integer {
    return std.fmt.parseInt(Integer, value, 10) catch return error.InvalidOraXml;
}

fn opacity(value: []const u8) !u8 {
    const parsed = std.fmt.parseFloat(f64, value) catch return error.InvalidOraXml;
    if (!std.math.isFinite(parsed) or parsed < 0 or parsed > 1) return error.InvalidOraXml;
    return @intFromFloat(@round(parsed * 255));
}

fn require(parser: *xml.Parser, name: []const u8, closing: bool) !xml.Tag {
    const tag = try parser.next() orelse return error.InvalidOraXml;
    if (!tag.is(name, closing)) return error.UnsupportedOraStructure;
    return tag;
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Document {
    return decodeInternal(allocator, bytes) catch |err| switch (err) {
        error.WriteFailed => error.OutOfMemory,
        else => err,
    };
}

fn decodeInternal(allocator: Allocator, bytes: []const u8) !Document {
    var archive = try zip.Archive.init(allocator, bytes);
    defer archive.deinit();
    const mime = archive.find("mimetype") orelse return error.InvalidOraMimetype;
    if (mime.offset != 0 or mime.method != 0 or mime.extra_length != 0) return error.InvalidOraMimetype;
    const mime_bytes = try mime.extract(allocator);
    defer allocator.free(mime_bytes);
    if (!std.mem.eql(u8, mime_bytes, mimetype)) return error.InvalidOraMimetype;
    const stack_entry = archive.find("stack.xml") orelse return error.InvalidOraStack;
    if (stack_entry.size > 1024 * 1024) return error.OraTooLarge;
    const stack_bytes = try stack_entry.extract(allocator);
    defer allocator.free(stack_bytes);
    try xml.validate(stack_bytes);
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var parser: xml.Parser = .{ .allocator = arena.allocator(), .bytes = stack_bytes };
    const image = try require(&parser, "image", false);
    if (image.empty) return error.InvalidOraStack;
    const width = try number(u32, image.get("w") orelse return error.InvalidOraStack);
    const height = try number(u32, image.get("h") orelse return error.InvalidOraStack);
    try @import("surface.zig").validateDimensions(width, height);
    const version = image.get("version") orelse return error.InvalidOraStack;
    const parsed_version = std.SemanticVersion.parse(version) catch return error.InvalidOraXml;
    if (parsed_version.major != 0 or parsed_version.minor != 0 or parsed_version.patch > 6) return error.UnsupportedOraVersion;
    var document: Document = .{ .allocator = allocator, .width = width, .height = height };
    errdefer document.deinit();
    var selected: ?usize = null;
    var pixel_count: u64 = 0;
    // OpenRaster stores the topmost layer first; paint-z stores bottom-up, so
    // the whole tree is read into a temporary list and reversed afterwards.
    // Names and PNG payloads live in an arena so a failed parse frees them all.
    var pending_arena: std.heap.ArenaAllocator = .init(allocator);
    defer pending_arena.deinit();
    var pending: std.ArrayList(Pending) = .empty;
    defer pending.deinit(pending_arena.allocator());
    const root = try require(&parser, "stack", false);
    if (root.empty) return error.InvalidOraStack;
    if (try opacity(root.get("opacity") orelse "1") != 255 or
        !std.mem.eql(u8, root.get("visibility") orelse "visible", "visible") or
        try parseMode(root.get("composite-op") orelse "svg:src-over") != .normal or
        try number(i32, root.get("x") orelse "0") != 0 or try number(i32, root.get("y") orelse "0") != 0) return error.UnsupportedOraStructure;
    try readStack(&parser, &archive, pending_arena.allocator(), width, height, &pending, null, &pixel_count, 0);
    _ = try require(&parser, "image", true);
    if (try parser.next() != null or pending.items.len == 0) return error.InvalidOraStack;
    try documentFromPending(&document, allocator, &pending, &selected);
    return document;
}

const Pending = struct {
    name: []u8,
    png: ?[]u8,
    group: bool,
    parent: ?usize,
    opacity: u8,
    mode: Mode,
    visible: bool,
    offset_x: i32,
    offset_y: i32,
    selected: bool,
};

fn readAttributes(tag: xml.Tag, pending: *Pending) !void {
    pending.opacity = try opacity(tag.get("opacity") orelse "1");
    pending.mode = try parseMode(tag.get("composite-op") orelse "svg:src-over");
    const visibility = tag.get("visibility") orelse "visible";
    if (!std.mem.eql(u8, visibility, "visible") and !std.mem.eql(u8, visibility, "hidden")) return error.InvalidOraXml;
    pending.visible = std.mem.eql(u8, visibility, "visible");
    pending.offset_x = try number(i32, tag.get("x") orelse "0");
    pending.offset_y = try number(i32, tag.get("y") orelse "0");
    if (tag.get("selected")) |value| {
        if (std.mem.eql(u8, value, "true")) {
            pending.selected = true;
        } else if (!std.mem.eql(u8, value, "false")) return error.InvalidOraXml;
    }
}

fn readStack(parser: *xml.Parser, archive: *zip.Archive, allocator: Allocator, width: u32, height: u32, pending: *std.ArrayList(Pending), parent: ?usize, pixel_count: *u64, depth: usize) !void {
    if (depth > 32 or pending.items.len >= 256) return error.TooManyLayers;
    while (true) {
        const tag = try parser.next() orelse return error.InvalidOraXml;
        if (tag.is("stack", true)) return;
        if (!tag.is("stack", false) and !tag.is("layer", false)) return error.UnsupportedOraStructure;
        const name = tag.get("name") orelse if (tag.is("stack", false)) "Group" else "Layer";
        if (name.len > 4096) return error.InvalidOraStack;
        var entry: Pending = .{
            .name = try allocator.dupe(u8, if (name.len == 0) "Layer" else name),
            .png = null,
            .group = tag.is("stack", false),
            .parent = parent,
            .opacity = 255,
            .mode = .normal,
            .visible = true,
            .offset_x = 0,
            .offset_y = 0,
            .selected = false,
        };
        try readAttributes(tag, &entry);
        if (!entry.group) {
            const path = tag.get("src") orelse return error.InvalidOraStack;
            if (!zip.validPath(path)) return error.InvalidOraPath;
            if (!std.mem.endsWith(u8, path, ".png")) return error.UnsupportedOraLayer;
            const source = archive.find(path) orelse return error.MissingOraLayer;
            const png = try source.extract(allocator);
            if (png.len < 24 or !std.mem.startsWith(u8, png, "\x89PNG\r\n\x1a\n")) return error.InvalidPng;
            const source_width = std.mem.readInt(u32, png[16..20], .big);
            const source_height = std.mem.readInt(u32, png[20..24], .big);
            try @import("surface.zig").validateDimensions(source_width, source_height);
            pixel_count.* += @as(u64, @max(source_width, width)) * @max(source_height, height);
            if (pixel_count.* > @import("surface.zig").max_pixels) return error.OraTooLarge;
            entry.png = png;
        }
        try pending.append(allocator, entry);
        if (entry.group) {
            if (!tag.empty) try readStack(parser, archive, allocator, width, height, pending, pending.items.len - 1, pixel_count, depth + 1);
        } else if (!tag.empty) _ = try require(parser, "layer", true);
    }
}

fn documentFromPending(document: *Document, allocator: Allocator, pending: *std.ArrayList(Pending), selected: *?usize) !void {
    if (pending.items.len > 256) return error.TooManyLayers;
    {
        var groups: usize = 0;
        for (pending.items) |item| if (item.group) {
            groups += 1;
        };
        if (groups == pending.items.len) return error.InvalidOraStack;
    }
    // Map the temporary top-down indexes to reversed, bottom-up indexes.
    const count = pending.items.len;
    var ids = try allocator.alloc(u32, count);
    defer allocator.free(ids);
    @memset(ids, 0);
    for (0..count) |index| {
        const item = &pending.items[count - 1 - index];
        try document.addLayer(item.name);
        const layer = &document.layers.items[document.active];
        ids[index] = layer.id;
        layer.group = item.group;
        if (!item.group) {
            var source = try codec.decodePng(allocator, item.png.?);
            defer source.deinit();
            const left = @max(0, -@as(i64, item.offset_x));
            const top = @max(0, -@as(i64, item.offset_y));
            const right = @min(@as(i64, source.width), @as(i64, document.width) - item.offset_x);
            const bottom = @min(@as(i64, source.height), @as(i64, document.height) - item.offset_y);
            if (right > left and bottom > top) {
                for (@intCast(top)..@intCast(bottom)) |row| for (@intCast(left)..@intCast(right)) |column| {
                    // Pixels stay layer-local; the layer offset is applied once at composite time.
                    try layer.pixels.set(@intCast(column), @intCast(row), source.get(@intCast(column), @intCast(row)));
                };
            }
        }
        layer.offset_x = item.offset_x;
        layer.offset_y = item.offset_y;
        layer.opacity = item.opacity;
        layer.mode = item.mode;
        layer.visible = item.visible;
        if (item.selected) {
            if (selected.* != null) return error.InvalidOraStack;
            selected.* = document.active;
        }
    }
    for (0..count) |index| {
        const item = pending.items[count - 1 - index];
        if (item.parent) |parent| document.layers.items[index].parent = ids[count - 1 - parent];
    }
    document.active = selected.* orelse (count - 1);
}

fn roundTrip(allocator: Allocator) !void {
    var document = try Document.init(allocator, 3, 2);
    defer document.deinit();
    try document.renameLayer(0, "纸 & <墨> \"'\n\t\r");
    try document.activePixels().fill(.white);
    try document.addLayer("文字 / 墨迹");
    var text = try @import("text.zig").Text.init(allocator, "Z", 0, 0, 7, .black);
    defer text.deinit(allocator);
    try document.setText(text, null);
    try document.activePixels().set(1, 0, .{ .red = 220, .green = 30, .blue = 90, .alpha = 100 });
    document.layers.items[1].mode = .multiply;
    document.layers.items[1].opacity = 128;
    document.layers.items[1].locked = true;
    try document.addLayer("Hidden");
    document.layers.items[2].visible = false;
    document.active = 1;
    var selection = try @import("selection.zig").Selection.init(allocator, 3, 2);
    defer selection.deinit();
    try document.setSelection(selection);
    const bytes = try encode(allocator, document);
    defer allocator.free(bytes);
    var decoded = try decode(allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(3, decoded.layers.items.len);
    try std.testing.expectEqual(1, decoded.active);
    for (document.layers.items, decoded.layers.items) |original, actual| {
        try std.testing.expectEqualStrings(original.name, actual.name);
        try std.testing.expectEqual(original.mode, actual.mode);
        try std.testing.expectEqual(original.opacity, actual.opacity);
        try std.testing.expectEqual(original.visible, actual.visible);
        try std.testing.expect(actual.text == null and !actual.locked);
        for (0..2) |row| for (0..3) |column| {
            try std.testing.expect(original.pixels.get(@intCast(column), @intCast(row)).eql(actual.pixels.get(@intCast(column), @intCast(row))));
        };
    }
    try std.testing.expect(decoded.selection == null);
    var expected = try document.composite();
    defer expected.deinit();
    var actual = try decoded.composite();
    defer actual.deinit();
    for (0..2) |row| for (0..3) |column| {
        try std.testing.expect(expected.get(@intCast(column), @intCast(row)).eql(actual.get(@intCast(column), @intCast(row))));
    };
}

test "OpenRaster preserves layers and rasterized text through every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, roundTrip, .{});
}

fn fixture(allocator: Allocator, stack: []const u8, mime: []const u8, path: []const u8) ![]u8 {
    var archive = zip.Encoder.init(allocator);
    defer archive.deinit();
    try archive.add("mimetype", mime);
    try archive.add("stack.xml", stack);
    var source = try @import("surface.zig").Surface.init(allocator, 2, 2);
    defer source.deinit();
    try source.set(0, 0, .black);
    try source.set(1, 1, .white);
    const png = try codec.encodePng(allocator, source);
    defer allocator.free(png);
    try archive.add(path, png);
    return archive.finish();
}

test "OpenRaster offsets clip signed extremes, XML entities and paired layers" {
    const allocator = std.testing.allocator;
    const bytes = try fixture(allocator, "\xef\xbb\xbf<?xml version='1.0' encoding='UTF-8'?>\n<!-- external document -->" ++
        "<image version='0.0.6' w='3' h='2'><stack>" ++
        "<layer src='data/p.png' name='&#x58;&#89; &amp; &#20013;&#25991;' x='-1' y='-1' opacity='0.5' visibility='hidden'></layer>" ++
        "<layer src='data/p.png' x='2147483647' y='-2147483648'/>" ++
        "</stack></image>", mimetype, "data/p.png");
    defer allocator.free(bytes);
    var document = try decode(allocator, bytes);
    defer document.deinit();
    try std.testing.expectEqualStrings("XY & 中文", document.layers.items[1].name);
    try std.testing.expectEqual(128, document.layers.items[1].opacity);
    try std.testing.expect(!document.layers.items[1].visible);
    // Offsets are preserved on the layer and applied once at composite time.
    try std.testing.expectEqual(-1, document.layers.items[1].offset_x);
    try std.testing.expectEqual(-1, document.layers.items[1].offset_y);
    try std.testing.expect(document.layers.items[1].pixels.get(0, 0).eql(.transparent));
    try std.testing.expect(document.layers.items[1].pixels.get(1, 1).eql(.white));
    try std.testing.expectEqual(0, document.layers.items[0].pixels.allocatedTiles());
    var composite = try document.composite();
    defer composite.deinit();
    try std.testing.expect(composite.get(0, 0).eql(.transparent));
}

test "OpenRaster rejects damaged archives, invalid XML and unsupported structure without leaks" {
    const allocator = std.testing.allocator;
    const cases = .{
        .{ "<image version='0.0.3' w='2' h='2'><stack><stack/></stack></image>", error.InvalidOraStack },
        .{ "<image version='0.0.3' w='2' h='2'><stack><layer src='../evil.png'/></stack></image>", error.InvalidOraPath },
        .{ "<!DOCTYPE image [<!ENTITY x SYSTEM 'file:///secret'>]><image/>", error.InvalidOraXml },
        .{ "<image w='2' w='3' h='2' version='0.0.3'><stack/></image>", error.InvalidOraXml },
        .{ "<image version='0.0.3' w='2' h='2'><stack><layer src='data/p.png' opacity='nan'/></stack></image>", error.InvalidOraXml },
        .{ "<image version='0.0.3' w='2' h='2'><stack><layer src='data/p.png' composite-op='svg:plus'/></stack></image>", error.UnsupportedOraBlendMode },
        .{ "<image version='0.0.3' w='2' h='2'><stack><layer src='data/missing.png'/></stack></image>", error.MissingOraLayer },
        .{ "<image version='0.0.3' w='2' h='2'><stack><layer src='data/p.png' name='&unknown;'/></stack></image>", error.InvalidOraXml },
        .{ "<image version='0.0.3' w='2' h='2'><stack><layer src='data/p.png'/></image>", error.UnsupportedOraStructure },
        .{ "<image version='0.0.3' w='2' h='2'><stack><layer src='data/p.png'/></stack></image><image/>", error.InvalidOraStack },
        .{ "<image version='0.0.3' w='2' h='2'><stack></stack></image>", error.InvalidOraStack },
        .{ "<image version='0.0.3' w='99999999' h='2'><stack></stack></image>", error.InvalidDimensions },
        .{ "<image version='0.0.3' w='2' h='2'><stack opacity='0.5'><layer src='data/p.png'/></stack></image>", error.UnsupportedOraStructure },
        .{ "<image version='0.0.3' w='2' h='2'><stack x='3'><layer src='data/p.png'/></stack></image>", error.UnsupportedOraStructure },
        .{ "<image version='0.0.3' w='2' h='2'><stack><layer src='data/p.png' selected='true'/><layer src='data/p.png' selected='true'/></stack></image>", error.InvalidOraStack },
    };
    inline for (cases) |case| {
        const bytes = try fixture(allocator, case[0], mimetype, "data/p.png");
        defer allocator.free(bytes);
        try std.testing.expectError(case[1], decode(allocator, bytes));
    }
    const valid = "<image version='0.0.3' w='2' h='2'><stack><layer src='data/p.png'/></stack></image>";
    const bad_mime = try fixture(allocator, valid, "image/not-openraster", "data/p.png");
    defer allocator.free(bad_mime);
    try std.testing.expectError(error.InvalidOraMimetype, decode(allocator, bad_mime));
    const bad_path = try fixture(allocator, valid, mimetype, "../evil.png");
    defer allocator.free(bad_path);
    try std.testing.expectError(error.InvalidOraPath, decode(allocator, bad_path));
    const bytes = try fixture(allocator, valid, mimetype, "data/p.png");
    defer allocator.free(bytes);
    for (0..bytes.len) |length| try std.testing.expectError(error.InvalidOraZip, decode(allocator, bytes[0..length]));
    bytes[38] ^= 1;
    try std.testing.expectError(error.OraChecksumMismatch, decode(allocator, bytes));
}

test "OpenRaster covers portable modes and rejects unsupported export modes" {
    var document = try Document.init(std.testing.allocator, 1, 1);
    defer document.deinit();
    for (std.enums.values(Mode)) |mode| {
        document.layers.items[0].mode = mode;
        if (modeName(mode)) |_| {
            const bytes = try encode(std.testing.allocator, document);
            defer std.testing.allocator.free(bytes);
            var decoded = try decode(std.testing.allocator, bytes);
            defer decoded.deinit();
            try std.testing.expectEqual(mode, decoded.layers.items[0].mode);
        } else |_| try std.testing.expectError(error.UnsupportedOraBlendMode, encode(std.testing.allocator, document));
    }
}

test "OpenRaster round trips nested groups, offsets and group blend state" {
    const allocator = std.testing.allocator;
    var document = try Document.init(allocator, 4, 3);
    defer document.deinit();
    try document.activePixels().fill(.white);
    try document.addLayer("Inner");
    document.layers.items[document.active].offset_x = 1;
    document.layers.items[document.active].offset_y = -1;
    try document.activePixels().set(0, 1, .{ .red = 200, .green = 20, .blue = 50, .alpha = 255 });
    try document.addLayer("Top");
    document.layers.items[document.active].mode = .multiply;
    document.layers.items[document.active].opacity = 100;
    document.layers.items[document.active].visible = false;
    try document.addLayer("Nested");
    const nested_id = document.layers.items[document.active].id;
    document.layers.items[document.active].group = true;
    document.layers.items[document.active].opacity = 200;
    try document.setParent(2, nested_id);
    try document.addLayer("Group");
    const source_group_id = document.layers.items[document.active].id;
    document.layers.items[document.active].group = true;
    document.layers.items[document.active].offset_x = 2;
    document.layers.items[document.active].mode = .screen;
    try document.setParent(1, source_group_id);
    try document.setParent(3, source_group_id);
    document.active = 1;
    const bytes = try encode(allocator, document);
    defer allocator.free(bytes);
    var decoded = try decode(allocator, bytes);
    defer decoded.deinit();
    try std.testing.expectEqual(5, decoded.layers.items.len);
    const group_index = for (decoded.layers.items, 0..) |layer, index| {
        if (layer.group and std.mem.eql(u8, layer.name, "Group")) break index;
    } else return error.TestUnexpectedResult;
    try std.testing.expect(decoded.layers.items[group_index].group);
    try std.testing.expectEqual(2, decoded.layers.items[group_index].offset_x);
    try std.testing.expectEqual(Mode.screen, decoded.layers.items[group_index].mode);
    const group_id = decoded.layers.items[group_index].id;
    const nested_index = for (decoded.layers.items, 0..) |layer, index| {
        if (layer.group and std.mem.eql(u8, layer.name, "Nested")) break index;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(200, decoded.layers.items[nested_index].opacity);
    try std.testing.expectEqual(group_id, decoded.layers.items[nested_index].parent.?);
    const decoded_nested_id = decoded.layers.items[nested_index].id;
    for (decoded.layers.items) |layer| {
        if (std.mem.eql(u8, layer.name, "Background") or std.mem.eql(u8, layer.name, "Group") or std.mem.eql(u8, layer.name, "Nested")) continue;
        const expected_parent = if (std.mem.eql(u8, layer.name, "Top")) decoded_nested_id else group_id;
        try std.testing.expectEqual(expected_parent, layer.parent orelse return error.TestUnexpectedResult);
    }
    try std.testing.expectEqualStrings("Top", decoded.layers.items[2].name);
    try std.testing.expect(!decoded.layers.items[2].visible);
    try std.testing.expectEqual(100, decoded.layers.items[2].opacity);
    try std.testing.expectEqual(Mode.multiply, decoded.layers.items[2].mode);
    const inner = for (decoded.layers.items, 0..) |layer, index| {
        if (std.mem.eql(u8, layer.name, "Inner")) break index;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(1, decoded.layers.items[inner].offset_x);
    try std.testing.expectEqual(-1, decoded.layers.items[inner].offset_y);
    var expected = try document.composite();
    defer expected.deinit();
    var actual = try decoded.composite();
    defer actual.deinit();
    for (0..3) |row| for (0..4) |column| {
        try std.testing.expect(expected.get(@intCast(column), @intCast(row)).eql(actual.get(@intCast(column), @intCast(row))));
    };
}
