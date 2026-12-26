const std = @import("std");
const Document = @import("document.zig").Document;
const project = @import("project.zig");
const ora = @import("openraster.zig");
const codec = @import("codec.zig");
const pdn = @import("pdn_format.zig");
const psd = @import("psd_format.zig");
const gif = @import("gif.zig");
pub const vector = @import("svg.zig");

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
    if (std.mem.startsWith(u8, vector.trimmed(bytes), "<") and std.mem.indexOf(u8, bytes, "<svg") != null) return vector.decode(allocator, bytes);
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
    if (std.ascii.eqlIgnoreCase(extension, ".svg")) return vector.encode(allocator, document);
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

test "SVG retains source nodes, edits fills and reopens its paint across project saves" {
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
        const allocator = std.testing.allocator;
        var original = try decode(allocator, bytes);
        defer original.deinit();
        try std.testing.expect(original.layers.items[0].pixels.get(2, 2).eql(.rgba(0, 0, 255, 255)));
        const unchanged = try encode(allocator, original, "vector.svg");
        defer allocator.free(unchanged);
        try std.testing.expectEqualSlices(u8, bytes, unchanged);
        var document = try original.clone();
        defer document.deinit();
        try vector.recolor(&document, 2, 2, .white);
        try std.testing.expectEqual(255, document.layers.items[0].pixels.get(2, 2).red);
        try std.testing.expectEqualSlices(u8, bytes, original.vector.?.bytes);
        try document.activePixels().set(11, 11, .black);
        const project_bytes = try encode(allocator, document, "vector.pzdoc");
        defer allocator.free(project_bytes);
        var restored = try decode(allocator, project_bytes);
        defer restored.deinit();
        const output = try encode(allocator, restored, "vector.SVG");
        defer allocator.free(output);
        for ([_][]const u8{ "<linearGradient", "<text", "translate(1 1)", "fill=\"#FFFFFF\"", "data:image/png;base64," }) |part| try std.testing.expect(std.mem.indexOf(u8, output, part) != null);
        var reopened = try decode(allocator, output);
        defer reopened.deinit();
        try std.testing.expect(reopened.activePixels().get(11, 11).eql(.black));
        try std.testing.expectEqualSlices(u8, document.vector.?.bytes, reopened.vector.?.bytes);
        var expected = try document.composite();
        defer expected.deinit();
        var actual = try reopened.composite();
        defer actual.deinit();
        for (0..document.height) |row| for (0..document.width) |column| {
            try std.testing.expect(expected.get(@intCast(column), @intCast(row)).eql(actual.get(@intCast(column), @intCast(row))));
        };
        reopened.layers.items[0].visible = false;
        try std.testing.expectError(error.ModifiedSvgBase, encode(allocator, reopened, "bad.svg"));
    }
    var document = try Document.init(std.testing.allocator, 12, 12);
    defer document.deinit();
    const embedded = try encode(std.testing.allocator, document, "vector.SVG");
    defer std.testing.allocator.free(embedded);
    var reopened = try decode(std.testing.allocator, embedded);
    defer reopened.deinit();
    try std.testing.expectEqual(12, reopened.width);
    try std.testing.expectError(error.UnsafeSvg, decode(std.testing.allocator, "<svg><script/></svg>"));
    try std.testing.expectError(error.UnsafeSvg, decode(std.testing.allocator, "<svg><image href='file:///tmp/picture'/></svg>"));
}

test "SVG paint inherits currentColor and replaces inherited paint opacity" {
    const Color = @import("color.zig").Color;
    const source =
        \\<svg width="16" height="8" color="red" fill="currentColor" fill-opacity="25%">
        \\  <g opacity="0.1" style="opacity: 50%; stroke-opacity: 25%; stroke-width: 2px">
        \\    <rect width="4" height="4" color="#1aB8" fill-opacity="50%"/>
        \\    <rect x="4" width="4" height="4" style="fill: inherit; COLOR: rgb(100% 0% 20% / 80%);"/>
        \\    <rect x="8" width="4" height="4" fill="blue" style="fill: rgba(1, 2, 3, 0.5); fill-opacity: 1"/>
        \\    <line x1="1" y1="6" x2="7" y2="6" stroke="#0f0" style="stroke-opacity: 50%"/>
        \\    <line x1="9" y1="6" x2="15" y2="6" style="stroke: rgb(0, 128, 255)"/>
        \\  </g>
        \\  <rect x="12" width="4" height="4" style="fill: navy; fill: #xyz !important; fill-opacity: 100%; fill-opacity: nope"/>
        \\  <rect x="12" y="4" width="4" height="1" style="fill: hsl(.5turn 100% 50% / 50%); fill-opacity: initial"/>
        \\</svg>
    ;
    var document = try decode(std.testing.allocator, source);
    defer document.deinit();
    const pixels = document.layers.items[0].pixels;
    try std.testing.expectEqual(Color.rgba(17, 170, 187, 34), pixels.get(1, 1));
    try std.testing.expectEqual(Color.rgba(255, 0, 51, 26), pixels.get(5, 1));
    try std.testing.expectEqual(Color.rgba(1, 2, 3, 64), pixels.get(9, 1));
    try std.testing.expectEqual(Color.rgba(0, 255, 0, 64), pixels.get(3, 5));
    try std.testing.expectEqual(Color.rgba(0, 128, 255, 32), pixels.get(12, 6));
    try std.testing.expectEqual(Color.rgba(0, 0, 128, 255), pixels.get(13, 1));
    try std.testing.expectEqual(Color.rgba(0, 255, 255, 128), pixels.get(13, 4));
}

test "SVG group and shape opacity apply once after overlapping paints" {
    const Color = @import("color.zig").Color;
    const source =
        \\<svg width="10" height="6">
        \\  <g opacity=".5"><g opacity="inherit"><rect width="4" height="4" fill="red"/><rect x="2" width="3" height="4" fill="blue"/></g></g>
        \\  <rect x="6" y="1" width="3" height="4" style="opacity: 50%; fill: red; stroke: blue; stroke-width: 2"/>
        \\</svg>
    ;
    var document = try decode(std.testing.allocator, source);
    defer document.deinit();
    const pixels = document.layers.items[0].pixels;
    try std.testing.expectEqual(Color.rgba(0, 0, 255, 64), pixels.get(3, 2));
    try std.testing.expectEqual(Color.rgba(0, 0, 255, 128), pixels.get(6, 2));
    try std.testing.expectError(error.InvalidSvg, decode(std.testing.allocator, "<svg width='4' height='4'><g opacity='.5'><rect width='4' height='4'/></svg>"));
}

test "SVG recolor changes only the winning fill and preserves XML through overlays" {
    const Color = @import("color.zig").Color;
    const allocator = std.testing.allocator;
    const prefix = "\xef\xbb\xbf<svg width='8' height='4' style='fill: teal; color: #abc'>\r\n" ++
        "<rect width='4' height='4' fill='red' style='fill: blue;\r\n stroke: none;&#32;FiLL : ";
    const suffix = "  !important; fill: green; fill-opacity: 50%'/>" ++
        "<rect x='4' width='4' height='4' style='stroke: none'/><!-- tail --></svg>\n";
    const source = prefix ++ "&#35;F808" ++ suffix;
    var document = try decode(allocator, source);
    defer document.deinit();
    const unchanged = try encode(allocator, document, "test.svg");
    defer allocator.free(unchanged);
    try std.testing.expectEqualStrings(source, unchanged);
    try vector.recolor(&document, 2, 2, Color.rgba(17, 34, 51, 128));
    try std.testing.expectEqualStrings(prefix ++ "#11223380" ++ suffix, document.vector.?.bytes);
    try std.testing.expectEqual(Color.rgba(17, 34, 51, 64), document.layers.items[0].pixels.get(2, 2));
    try std.testing.expectEqual(Color.rgba(0, 128, 128, 255), document.layers.items[0].pixels.get(6, 2));
    try vector.recolor(&document, 6, 2, .white);
    try document.activePixels().set(0, 0, .black);
    const saved = try encode(allocator, document, "test.svg");
    defer allocator.free(saved);
    var reopened = try decode(allocator, saved);
    defer reopened.deinit();
    try std.testing.expectEqualStrings(document.vector.?.bytes, reopened.vector.?.bytes);
    try std.testing.expectEqual(Color.rgba(17, 34, 51, 64), reopened.layers.items[0].pixels.get(2, 2));
    try std.testing.expectEqual(Color.white, reopened.layers.items[0].pixels.get(6, 2));
    try std.testing.expectEqual(Color.black, reopened.activePixels().get(0, 0));
}

test "SVG inline paint rejects external resources and active styles" {
    for ([_][]const u8{
        "<svg><style>rect{fill:red}</style></svg>",
        "<svg style='fill:url(https://example.org/a)'/>",
        "<svg style='stroke:URL(&#x66;ile:///image)'/>",
        "<svg style='fill:u\\72l(https://example.org/a)'/>",
        "<svg style='@import url(#a)'/>",
        "<svg style='fill:expression(alert(1))'/>",
    }) |source| try std.testing.expectError(error.UnsafeSvg, decode(std.testing.allocator, source));
}

test "SVG gradients survive painted overlays, inheritance, transforms and forward references" {
    const allocator = std.testing.allocator;
    const source =
        \\<svg width="4" height="5">
        \\ <g fill="url(#line)"><rect width="4" height="1"/><rect y="1" width="4" height="1" fill="white"/></g>
        \\ <rect y="2" width="4" height="3" fill="url(#spot)" fill-opacity="50%"/>
        \\ <defs><linearGradient id="line"><stop stop-color="#f00"/><stop offset="100%" stop-color="#00f"/></linearGradient>
        \\ <radialGradient id="spot" gradientUnits="userSpaceOnUse" gradientTransform="translate(1 3)" cx=".5" cy=".5" r="1">
        \\ <stop style="stop-color:#0f0;stop-opacity:50%"/><stop offset="1" stop-color="#fff"/></radialGradient></defs>
        \\</svg>
    ;
    var document = try decode(allocator, source);
    defer document.deinit();
    const base = document.layers.items[0].pixels;
    try std.testing.expect(base.get(0, 0).eql(.rgba(223, 0, 32, 255)));
    try std.testing.expect(base.get(3, 0).eql(.rgba(32, 0, 223, 255)));
    try std.testing.expect(base.get(0, 1).eql(.white));
    try std.testing.expect(base.get(1, 3).eql(.rgba(0, 255, 0, 64)));
    try std.testing.expect(base.get(2, 3).eql(.rgba(255, 255, 255, 128)));
    try document.activePixels().set(1, 3, .rgba(60, 80, 120, 190));
    const output = try encode(allocator, document, "paint.svg");
    defer allocator.free(output);
    try std.testing.expect(std.mem.indexOf(u8, output, "<radialGradient") != null);
    var restored = try decode(allocator, output);
    defer restored.deinit();
    for (document.layers.items, restored.layers.items) |before, after| {
        for (0..5) |row| for (0..4) |column| {
            try std.testing.expect(before.pixels.get(@intCast(column), @intCast(row)).eql(after.pixels.get(@intCast(column), @intCast(row))));
        };
    }
}

test "old flat gradient previews can be exported but not after a raster edit" {
    const allocator = std.testing.allocator;
    const source = "<svg width='2' height='1'><linearGradient id='a'><stop stop-color='red'/></linearGradient><rect width='2' height='1' fill='url(#a)' opacity='.5'/></svg>";
    var old = try decode(allocator, "<svg width='2' height='1'><rect width='2' height='1' opacity='.5'/></svg>");
    defer old.deinit();
    try old.setVector(old.layers.items[0].id, source);
    const output = try encode(allocator, old, "old.svg");
    defer allocator.free(output);
    try std.testing.expectEqualStrings(source, output);
    try old.layers.items[0].pixels.set(0, 0, .white);
    try std.testing.expectError(error.ModifiedSvgBase, encode(allocator, old, "old.svg"));
}

test "SVG export accepts an exact legacy project preview but rejects raster edits" {
    const allocator = std.testing.allocator;
    const source = "<svg width='4' height='4'><rect width='4' height='4' style='fill:#f008'/></svg>";
    var legacy = try decode(allocator, "<svg width='4' height='4'><rect width='4' height='4' fill='black'/></svg>");
    defer legacy.deinit();
    try legacy.setVector(legacy.layers.items[0].id, source);
    const project_bytes = try encode(allocator, legacy, "legacy.pzdoc");
    defer allocator.free(project_bytes);
    var restored = try decode(allocator, project_bytes);
    defer restored.deinit();
    const output = try encode(allocator, restored, "legacy.svg");
    defer allocator.free(output);
    try std.testing.expectEqualStrings(source, output);
    try restored.layers.items[0].pixels.set(0, 0, .white);
    try std.testing.expectError(error.ModifiedSvgBase, encode(allocator, restored, "modified.svg"));
    try restored.layers.items[0].pixels.set(0, 0, .black);
    try vector.recolor(&restored, 1, 1, .white);
    try std.testing.expect(restored.layers.items[0].pixels.get(1, 1).eql(.white));
}

test "painting a self-closing SVG keeps trailing comments and only one overlay" {
    const allocator = std.testing.allocator;
    const trailer = "\n<!-- attribution -->\n";
    var document = try decode(allocator, "<svg width='17' height='13' viewBox='0 0 7 5'/>" ++ trailer);
    defer document.deinit();
    try document.activePixels().set(4, 5, .black);
    const first = try encode(allocator, document, "paint.svg");
    defer allocator.free(first);
    try std.testing.expect(std.mem.endsWith(u8, first, "</svg>" ++ trailer));
    var reopened = try decode(allocator, first);
    defer reopened.deinit();
    try std.testing.expect(reopened.activePixels().get(4, 5).eql(.black));
    const second = try encode(allocator, reopened, "paint.svg");
    defer allocator.free(second);
    try std.testing.expectEqualSlices(u8, first, second);
}

test "SVG arcs and fill rules render in viewBox coordinates" {
    const source =
        \\<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 24 24">
        \\  <g transform="translate(2 2)">
        \\    <path fill="#ff0000" d="M1 8 A7 7 0 0115 8 a7 7 0 01-14 0 Z M5 5 H11 V11 H5 Z M18 18"/>
        \\    <path fill="#0000ff" fill-rule="evenodd" d="M12 12 H20 V20 H12 Z M14 14 H18 V18 H14 Z"/>
        \\  </g>
        \\</svg>
    ;
    var document = try decode(std.testing.allocator, source);
    defer document.deinit();
    const pixels = document.layers.items[0].pixels;
    try std.testing.expectEqual(255, pixels.get(20, 8).red);
    try std.testing.expectEqual(255, pixels.get(20, 20).red);
    try std.testing.expectEqual(255, pixels.get(29, 36).blue);
    try std.testing.expectEqual(0, pixels.get(36, 36).alpha);
    try std.testing.expectEqual(0, pixels.get(1, 1).alpha);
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
