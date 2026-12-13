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
    for (document.layers.items) |layer| if (layer.group or layer.parent != null or layer.offset_x != 0 or layer.offset_y != 0) return error.UnsupportedOraStructure;
    if (document.profile != .srgb or document.icc != null) return error.UnsupportedOraProfile;
    return encodeInternal(allocator, document) catch |err| switch (err) {
        error.WriteFailed => error.OutOfMemory,
        else => err,
    };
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
    var remaining = document.layers.items.len;
    while (remaining > 0) {
        remaining -= 1;
        const layer = document.layers.items[remaining];
        const mode = try modeName(layer.mode);
        var path_buffer: [64]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "data/layer{d}.png", .{remaining});
        try stack.writer.writeAll("<layer name=\"");
        try xml.escape(&stack.writer, layer.name);
        try stack.writer.print("\" src=\"{s}\" x=\"0\" y=\"0\" opacity=\"{d:.8}\" visibility=\"{s}\" composite-op=\"{s}\" selected=\"{s}\"/>\n", .{
            path, @as(f64, @floatFromInt(layer.opacity)) / 255, if (layer.visible) "visible" else "hidden", mode, if (remaining == document.active) "true" else "false",
        });
        const png = try codec.encodePng(allocator, layer.pixels);
        defer allocator.free(png);
        try archive.add(path, png);
    }
    try stack.writer.writeAll("</stack></image>\n");
    try archive.add("stack.xml", stack.written());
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
    const root = try require(&parser, "stack", false);
    if (root.empty) return error.InvalidOraStack;
    if (try opacity(root.get("opacity") orelse "1") != 255 or
        !std.mem.eql(u8, root.get("visibility") orelse "visible", "visible") or
        try parseMode(root.get("composite-op") orelse "svg:src-over") != .normal or
        try number(i32, root.get("x") orelse "0") != 0 or try number(i32, root.get("y") orelse "0") != 0) return error.UnsupportedOraStructure;
    var document: Document = .{ .allocator = allocator, .width = width, .height = height };
    errdefer document.deinit();
    var selected: ?usize = null;
    var pixel_count: u64 = 0;
    while (true) {
        const tag = try parser.next() orelse return error.InvalidOraXml;
        if (tag.is("stack", true)) break;
        if (!tag.is("layer", false)) return error.UnsupportedOraStructure;
        const path = tag.get("src") orelse return error.InvalidOraStack;
        if (!zip.validPath(path)) return error.InvalidOraPath;
        if (!std.mem.endsWith(u8, path, ".png")) return error.UnsupportedOraLayer;
        const entry = archive.find(path) orelse return error.MissingOraLayer;
        const png = try entry.extract(allocator);
        defer allocator.free(png);
        if (png.len < 24 or !std.mem.startsWith(u8, png, "\x89PNG\r\n\x1a\n")) return error.InvalidPng;
        const source_width = std.mem.readInt(u32, png[16..20], .big);
        const source_height = std.mem.readInt(u32, png[20..24], .big);
        try @import("surface.zig").validateDimensions(source_width, source_height);
        pixel_count += @as(u64, @max(source_width, width)) * @max(source_height, height);
        if (pixel_count > @import("surface.zig").max_pixels) return error.OraTooLarge;
        const horizontal = try number(i32, tag.get("x") orelse "0");
        const vertical = try number(i32, tag.get("y") orelse "0");
        const name = tag.get("name") orelse "Layer";
        try document.addLayer(if (name.len == 0) "Layer" else name);
        const layer = &document.layers.items[document.active];
        layer.opacity = try opacity(tag.get("opacity") orelse "1");
        layer.mode = try parseMode(tag.get("composite-op") orelse "svg:src-over");
        const visibility = tag.get("visibility") orelse "visible";
        if (!std.mem.eql(u8, visibility, "visible") and !std.mem.eql(u8, visibility, "hidden")) return error.InvalidOraXml;
        layer.visible = std.mem.eql(u8, visibility, "visible");
        if (tag.get("selected")) |value| {
            if (std.mem.eql(u8, value, "true")) {
                if (selected != null) return error.InvalidOraStack;
                selected = document.active;
            } else if (!std.mem.eql(u8, value, "false")) return error.InvalidOraXml;
        }
        var source = try codec.decodePng(allocator, png);
        defer source.deinit();
        const left = @max(0, -@as(i64, horizontal));
        const top = @max(0, -@as(i64, vertical));
        const right = @min(@as(i64, source.width), @as(i64, width) - horizontal);
        const bottom = @min(@as(i64, source.height), @as(i64, height) - vertical);
        if (right > left and bottom > top) {
            for (@intCast(top)..@intCast(bottom)) |row| for (@intCast(left)..@intCast(right)) |column| {
                try layer.pixels.set(@intCast(@as(i64, @intCast(column)) + horizontal), @intCast(@as(i64, @intCast(row)) + vertical), source.get(@intCast(column), @intCast(row)));
            };
        }
        if (!tag.empty) _ = try require(&parser, "layer", true);
    }
    _ = try require(&parser, "image", true);
    if (try parser.next() != null or document.layers.items.len == 0) return error.InvalidOraStack;
    std.mem.reverse(@import("document.zig").Layer, document.layers.items);
    document.active = if (selected) |index| document.layers.items.len - 1 - index else document.layers.items.len - 1;
    return document;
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
    try std.testing.expect(document.layers.items[1].pixels.get(0, 0).eql(.white));
    try std.testing.expectEqual(0, document.layers.items[0].pixels.allocatedTiles());
    try std.testing.expect(document.layers.items[1].pixels.get(1, 1).eql(.transparent));
}

test "OpenRaster rejects damaged archives, invalid XML and unsupported structure without leaks" {
    const allocator = std.testing.allocator;
    const cases = .{
        .{ "<image version='0.0.3' w='2' h='2'><stack><stack/></stack></image>", error.UnsupportedOraStructure },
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
