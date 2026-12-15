const std = @import("std");
const Document = @import("document.zig").Document;
const project = @import("project.zig");
const ora = @import("openraster.zig");
const codec = @import("codec.zig");
const pdn = @import("pdn_format.zig");
const psd = @import("psd_format.zig");
const gif = @import("gif.zig");

fn animatedGifDocument(allocator: std.mem.Allocator, animation: *const gif.Animation) !Document {
    const frames = animation.frames.items;
    if (frames.len > 256) return error.TooManyLayers;
    var document = try Document.init(allocator, frames[0].pixels.width, frames[0].pixels.height);
    errdefer document.deinit();
    document.activePixels().deinit();
    document.layers.items[0].pixels = try frames[0].pixels.clone();
    for (frames[1..], 1..) |*frame, index| {
        const delayed = frame.delay != 0;
        const name = if (delayed)
            try std.fmt.allocPrint(allocator, "帧 {d} · {d}.{d:0>2} 秒", .{ index + 1, frame.delay / 100, frame.delay % 100 })
        else
            try std.fmt.allocPrint(allocator, "帧 {d}", .{index + 1});
        defer allocator.free(name);
        try document.addLayer(name);
        document.activePixels().deinit();
        document.layers.items[document.active].pixels = try frame.pixels.clone();
    }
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
        if (animation.frames.items.len > 1) return animatedGifDocument(allocator, &animation);
    }
    var pixels = try codec.decode(allocator, bytes);
    errdefer pixels.deinit();
    var document = try Document.init(allocator, pixels.width, pixels.height);
    document.activePixels().deinit();
    document.layers.items[0].pixels = pixels;
    return document;
}

pub fn encode(allocator: std.mem.Allocator, document: Document, path: []const u8) ![]u8 {
    if (ora.isPath(path)) return ora.encode(allocator, document);
    if (std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".psd")) return psd.encode(allocator, document);
    if (std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".pdn")) return pdn.encode(allocator, document);
    if (std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".pzdoc")) return project.encode(allocator, document);
    const format = codec.Format.fromPath(path) orelse return error.UnsupportedOutput;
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

test "animated GIF imports every frame as a layer with its delay" {
    const bytes = "\x47\x49\x46\x38\x39\x61\x04\x00\x04\x00\x81\x00\x00\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x21\xff\x0b\x4e\x45\x54\x53\x43\x41\x50\x45\x32\x2e\x30\x03\x01\x00\x00\x00\x21\xf9\x04\x04\x0a\x00\x00\x00\x2c\x00\x00\x00\x00\x04\x00\x04\x00\x00\x08\x09\x00\x01\x08\x1c\x48\xb0\x20\x80\x80\x00\x21\xf9\x04\x09\x14\x00\x02\x00\x2c\x01\x00\x01\x00\x02\x00\x02\x00\x81\xff\x00\x00\x00\xff\x00\x00\x00\x00\x00\x00\x00\x08\x06\x00\x03\x08\x0c\x10\x10\x00\x3b";
    var document = try decode(std.testing.allocator, bytes);
    defer document.deinit();
    try std.testing.expectEqual(@as(u32, 4), document.width);
    try std.testing.expectEqual(@as(usize, 2), document.layers.items.len);
    try std.testing.expectEqualStrings("Background", document.layers.items[0].name);
    try std.testing.expectEqualStrings("帧 2 · 0.20 秒", document.layers.items[1].name);
    try std.testing.expect(document.layers.items[0].pixels.get(0, 0).eql(.{ .red = 255, .alpha = 255 }));
    try std.testing.expect(document.layers.items[1].pixels.get(1, 1).eql(.{ .green = 255, .alpha = 255 }));
}
