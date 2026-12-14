const std = @import("std");
const Document = @import("document.zig").Document;
const project = @import("project.zig");
const ora = @import("openraster.zig");
const codec = @import("codec.zig");
const pdn = @import("pdn_format.zig");
const psd = @import("psd_format.zig");

pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) !Document {
    if (bytes.len > project.max_file_size) return error.FileTooLarge;
    if (std.mem.startsWith(u8, bytes, "PZDOC")) return project.decode(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, "PDN3")) return pdn.decode(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, "8BPS")) return psd.decode(allocator, bytes);
    if (std.mem.startsWith(u8, bytes, "PK")) return ora.decode(allocator, bytes);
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
    for ([_][]const u8{ "test.ORA", "test.PZDOC", "test.PDN", "test.PSD", "test.png", "test.bmp", "test.ppm", "test.tga" }) |path| {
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
