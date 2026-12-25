const std = @import("std");
const Document = @import("document.zig").Document;
const project = @import("project.zig");
const ora = @import("openraster.zig");
const codec = @import("codec.zig");
const pdn = @import("pdn_format.zig");
const psd = @import("psd_format.zig");
const gif = @import("gif.zig");

fn gifDocument(allocator: std.mem.Allocator, animation: *const gif.Animation) !Document {
    const frames = animation.frames.items;
    if (frames.len > 256) return error.TooManyFrames;
    var document = try Document.init(allocator, frames[0].pixels.width, frames[0].pixels.height);
    errdefer document.deinit();
    for (frames, 0..) |*frame, index| {
        if (index > 0) try document.insertFrame(false);
        const replacement = try frame.pixels.clone();
        document.activePixels().deinit();
        document.activePixels().* = replacement;
        document.frame_delays[index] = if (frame.delay == 0) @import("document.zig").default_delay else frame.delay;
    }
    try document.selectFrame(0);
    return document;
}

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !Document {
    if (bytes.len > project.max_file_size) return error.FileTooLarge;
    if (std.mem.startsWith(u8, bytes, "PZDOC")) return project.decode(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, "PDN3")) return pdn.decode(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, "8BPS")) return psd.decode(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, "PK")) return ora.decode(allocator, bytes);
    if (gif.isGif(bytes)) {
        var animation = try gif.decodeAnimation(allocator, bytes);
        defer animation.deinit(allocator);
        return gifDocument(allocator, &animation);
    }
    var pixels = try codec.decode(allocator, bytes);
    errdefer pixels.deinit();
    var document = try Document.init(allocator, pixels.width, pixels.height);
    document.activePixels().deinit();
    document.layers.items[0].pixels = pixels;
    return document;
}

pub fn encode(allocator: std.mem.Allocator, document: Document, path: []const u8) ![]u8 {
    const extension = std.fs.path.extension(path);
    if (std.ascii.eqlIgnoreCase(extension, ".pzdoc")) return project.encode(allocator, document);
    const is_psd = std.ascii.eqlIgnoreCase(extension, ".psd");
    const is_pdn = std.ascii.eqlIgnoreCase(extension, ".pdn");
    if (ora.isPath(path) or is_psd or is_pdn) {
        if (document.frame_count == 1) return if (is_psd) psd.encode(allocator, document) else if (is_pdn) pdn.encode(allocator, document) else ora.encode(allocator, document);
        var still = try document.clone();
        defer still.deinit();
        still.keepActiveFrame();
        return if (is_psd) psd.encode(allocator, still) else if (is_pdn) pdn.encode(allocator, still) else ora.encode(allocator, still);
    }
    const format = codec.Format.fromPath(path) orelse return error.UnsupportedOutput;
    if (format == .gif) return gif.encodeDocument(allocator, document);
    var pixels = try document.composite();
    defer pixels.deinit();
    return codec.encode(allocator, pixels, format);
}

test "document format dispatch preserves layers and rejects unknown outputs" {
    var document = try Document.init(std.testing.allocator, 2, 3);
    defer document.deinit();
    try document.addLayer("Ink");
    for ([_][]const u8{ "test.ORA", "test.PZDOC", "test.PDN", "test.PSD", "test.png", "test.bmp", "test.ppm", "test.tga", "test.WEBP", "test.DDS", "test.TIF" }) |path| {
        const bytes = try encode(std.testing.allocator, document, path);
        defer std.testing.allocator.free(bytes);
        var decoded = try decode(std.testing.allocator, bytes);
        defer decoded.deinit();
        try std.testing.expectEqual(2, decoded.width);
        try std.testing.expectEqual(3, decoded.height);
        try std.testing.expectEqual(@as(usize, if (ora.isPath(path) or std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".PZDOC") or std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".PDN") or std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".PSD")) 2 else 1), decoded.layers.items.len);
    }
    const jpeg = try encode(std.testing.allocator, document, "test.jpg");
    defer std.testing.allocator.free(jpeg);
    try std.testing.expect(std.mem.startsWith(u8, jpeg, &.{ 0xff, 0xd8 }));
    var decoded_jpeg = try decode(std.testing.allocator, jpeg);
    defer decoded_jpeg.deinit();
    try std.testing.expectEqual(2, decoded_jpeg.width);
    try std.testing.expectEqual(3, decoded_jpeg.height);
    try std.testing.expectError(error.UnsupportedOutput, encode(std.testing.allocator, document, "test.unknown"));
}

test "SVG cannot silently round-trip through the raster document dispatcher" {
    const svg =
        \\<?xml version="1.0" encoding="UTF-8"?>
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 12 12">
        \\  <defs><linearGradient id="ink"><stop offset="0" stop-color="#00f"/></linearGradient></defs>
        \\  <g transform="translate(1 1)"><path d="M0 0 L10 0 L0 10 Z" fill="url(#ink)"/></g>
        \\  <text x="2" y="8">Vector</text>
        \\</svg>
    ;
    const root = svg[std.mem.indexOfScalarPos(u8, svg, 1, '<').?..];
    for ([_][]const u8{ svg, root, "\xef\xbb\xbf \n" ++ svg }) |bytes| {
        try std.testing.expectError(error.UnsupportedXml, decode(std.testing.allocator, bytes));
    }
    var document = try Document.init(std.testing.allocator, 12, 12);
    defer document.deinit();
    try std.testing.expectError(error.UnsupportedOutput, encode(std.testing.allocator, document, "vector.SVG"));
}

test "animated GIF imports frames and preserves their timing on export" {
    const bytes = "\x47\x49\x46\x38\x39\x61\x04\x00\x04\x00\x81\x00\x00\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x21\xff\x0b\x4e\x45\x54\x53\x43\x41\x50\x45\x32\x2e\x30\x03\x01\x00\x00\x00\x21\xf9\x04\x04\x0a\x00\x00\x00\x2c\x00\x00\x00\x00\x04\x00\x04\x00\x00\x08\x09\x00\x01\x08\x1c\x48\xb0\x20\x80\x80\x00\x21\xf9\x04\x09\x14\x00\x02\x00\x2c\x01\x00\x01\x00\x02\x00\x02\x00\x81\xff\x00\x00\x00\xff\x00\x00\x00\x00\x00\x00\x00\x08\x06\x00\x03\x08\x0c\x10\x10\x00\x3b";
    var document = try decode(std.testing.allocator, bytes);
    defer document.deinit();
    try std.testing.expectEqual(@as(u32, 4), document.width);
    try std.testing.expectEqual(@as(usize, 2), document.layers.items.len);
    try std.testing.expectEqualStrings("Background", document.layers.items[0].name);
    try std.testing.expectEqual(@as(u16, 2), document.frame_count);
    try std.testing.expectEqualSlices(u16, &.{ 10, 20 }, document.frame_delays[0..2]);
    try std.testing.expect(document.layers.items[0].pixels.get(0, 0).eql(.{ .red = 255, .alpha = 255 }));
    try std.testing.expect(document.layers.items[1].pixels.get(1, 1).eql(.{ .green = 255, .alpha = 255 }));
    const exported = try encode(std.testing.allocator, document, "motion.gif");
    defer std.testing.allocator.free(exported);
    var reopened = try decode(std.testing.allocator, exported);
    defer reopened.deinit();
    try std.testing.expectEqualSlices(u16, &.{ 10, 20 }, reopened.frame_delays[0..2]);
    try std.testing.expectEqualDeep(document.layers.items[1].pixels.get(0, 0), reopened.layers.items[1].pixels.get(0, 0));
}
