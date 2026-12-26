const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("document.zig").Document;
const Surface = @import("surface.zig").Surface;
const Color = @import("color.zig").Color;
const xml = @import("ora_xml.zig");
const geometry = @import("svg_geometry.zig");
const codec = @import("codec.zig");
const max_size = 32 * 1024 * 1024;
const image_prefix = "data:image/png;base64,";
const marker = "data-paint-z-overlay";

pub fn trimmed(bytes: []const u8) []const u8 {
    return std.mem.trimStart(u8, if (std.mem.startsWith(u8, bytes, "\xef\xbb\xbf")) bytes[3..] else bytes, " \n\t\r");
}

const View = struct {
    width: u32,
    height: u32,
    left: f64 = 0,
    top: f64 = 0,
    sx: f64 = 1,
    sy: f64 = 1,
    end: usize = 0,
    empty: bool,
    overlay_supported: bool = true,

    fn init(root: xml.Tag) !View {
        var box = [_]f64{ 0, 0, 300, 150 };
        if (root.get("viewBox")) |text| {
            var values = geometry.Numbers{ .rest = text };
            for (&box) |*value| value.* = try values.read();
            if (box[2] <= 0.00001 or box[3] <= 0.00001) return error.InvalidViewBox;
        }
        const width = geometry.number(root, "width", box[2]);
        const height = geometry.number(root, "height", box[3]);
        if (!(width > 0 and width <= 32768 and height > 0 and height <= 32768)) return error.InvalidViewBox;
        var view = View{ .width = @intFromFloat(@ceil(width)), .height = @intFromFloat(@ceil(height)), .empty = root.empty };
        for ([_][]const u8{ "transform", "style", "filter", "mask", "clip-path", "display", "visibility", "opacity" }) |key| {
            if (root.get(key) != null) view.overlay_supported = false;
        }
        if (root.get("viewBox") != null) {
            view.sx = width / box[2];
            view.sy = height / box[3];
            const aspect = root.get("preserveAspectRatio") orelse "xMidYMid meet";
            if (!std.mem.eql(u8, aspect, "none")) {
                view.sx = if (std.mem.endsWith(u8, aspect, "slice")) @max(view.sx, view.sy) else @min(view.sx, view.sy);
                view.sy = view.sx;
            }
            const ax: f64 = if (std.mem.indexOf(u8, aspect, "xMin") != null) 0 else if (std.mem.indexOf(u8, aspect, "xMax") != null) 1 else 0.5;
            const ay: f64 = if (std.mem.indexOf(u8, aspect, "YMin") != null) 0 else if (std.mem.indexOf(u8, aspect, "YMax") != null) 1 else 0.5;
            view.left = box[0] - (width / view.sx - box[2]) * ax;
            view.top = box[1] - (height / view.sy - box[3]) * ay;
        }
        return view;
    }
};

fn validate(tag: xml.Tag) !void {
    const local = if (std.mem.lastIndexOfScalar(u8, tag.name, ':')) |index| tag.name[index + 1 ..] else tag.name;
    for ([_][]const u8{ "script", "foreignObject", "animate", "animateTransform", "animateMotion", "set", "iframe", "style", "discard" }) |name| {
        if (std.ascii.eqlIgnoreCase(local, name)) return error.UnsafeSvg;
    }
    for (tag.attributes[0..tag.count]) |attribute| {
        const key = if (std.mem.lastIndexOfScalar(u8, attribute.name, ':')) |index| attribute.name[index + 1 ..] else attribute.name;
        if (std.ascii.startsWithIgnoreCase(key, "on") or std.ascii.eqlIgnoreCase(attribute.name, "xml:base")) return error.UnsafeSvg;
        if (std.ascii.eqlIgnoreCase(key, "src")) return error.UnsafeSvg;
        if (std.ascii.eqlIgnoreCase(key, "href") and !std.mem.startsWith(u8, attribute.value, "#") and !(std.mem.eql(u8, local, "image") and std.mem.startsWith(u8, attribute.value, image_prefix))) return error.UnsafeSvg;
        if (std.ascii.eqlIgnoreCase(key, "style") and (std.mem.indexOfAny(u8, attribute.value, "\\@\"'") != null or std.mem.indexOf(u8, attribute.value, "/*") != null)) return error.UnsafeSvg;
        var rest = attribute.value;
        while (std.ascii.findIgnoreCase(rest, "url(")) |position| {
            rest = rest[position + 4 ..];
            if (!std.mem.startsWith(u8, rest, "#")) return error.UnsafeSvg;
        }
    }
}

fn readImage(allocator: Allocator, value: []const u8) !Surface {
    const encoded = value[image_prefix.len..];
    const decoder = std.base64.standard.Decoder;
    const png = try allocator.alloc(u8, try decoder.calcSizeForSlice(encoded));
    defer allocator.free(png);
    try decoder.decode(png, encoded);
    return codec.decodePng(allocator, png);
}

const Parsed = struct {
    view: View,
    document: Document,
};

fn parse(allocator: Allocator, bytes: []const u8, hit: ?*geometry.Hit) !Parsed {
    return parseLimited(allocator, bytes, hit, 32768);
}

fn parseLimited(allocator: Allocator, bytes: []const u8, hit: ?*geometry.Hit, max_side: u32) !Parsed {
    if (bytes.len > max_size) return error.FileTooLarge;
    try xml.validate(bytes);
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const text = trimmed(bytes);
    const base = bytes.len - text.len;
    var parser = xml.Parser{ .allocator = arena.allocator(), .bytes = text };
    const root = try parser.next() orelse return error.UnsupportedXml;
    if (!root.is("svg", false)) return error.UnsupportedXml;
    try validate(root);
    var view = try View.init(root);
    if (view.width > max_side or view.height > max_side) return error.ImageTooLarge;
    var document = try Document.init(allocator, view.width, view.height);
    errdefer document.deinit();
    try document.renameLayer(0, "SVG");
    document.layers.items[0].locked = true;
    try document.addLayer("Paint");
    var stack: [96]struct { name: []const u8, style: geometry.Style } = undefined;
    var depth: usize = if (root.empty) 0 else 1;
    const initial = geometry.Style{ .matrix = .{ .xx = view.sx, .yy = view.sy, .tx = -view.left * view.sx, .ty = -view.top * view.sy } };
    stack[0] = .{ .name = root.name, .style = try initial.child(root) };
    var overlay: ?struct { start: usize, end: usize } = null;
    var budget: usize = 200_000_000;
    var count: usize = 0;
    if (root.empty) view.end = base + parser.offset - 2;
    while (depth > 0) {
        count += 1;
        if (count > 100000) return error.SvgTooComplex;
        parser.offset = std.mem.indexOfScalarPos(u8, text, parser.offset, '<') orelse return error.InvalidSvg;
        const tag = try parser.next() orelse return error.InvalidSvg;
        const name_offset = @intFromPtr(tag.name.ptr) - @intFromPtr(bytes.ptr);
        if (tag.closing) {
            depth -= 1;
            if (!std.mem.eql(u8, tag.name, stack[depth].name)) return error.InvalidSvg;
            if (depth == 0) view.end = name_offset - 2;
            continue;
        }
        try validate(tag);
        const style = try stack[depth - 1].style.child(tag);
        if (tag.is("image", false) and std.mem.eql(u8, tag.get(marker) orelse "", "1")) {
            if (depth != 1 or !tag.empty or overlay != null or !view.overlay_supported) return error.InvalidOverlay;
            if (tag.count != 7 or !std.mem.eql(u8, tag.get("preserveAspectRatio") orelse "", "none") or
                geometry.number(tag, "x", std.math.nan(f64)) != view.left or geometry.number(tag, "y", std.math.nan(f64)) != view.top or
                geometry.number(tag, "width", 0) != @as(f64, @floatFromInt(view.width)) / view.sx or
                geometry.number(tag, "height", 0) != @as(f64, @floatFromInt(view.height)) / view.sy) return error.InvalidOverlay;
            const value = tag.get("href") orelse return error.InvalidOverlay;
            if (!std.mem.startsWith(u8, value, image_prefix)) return error.InvalidOverlay;
            var surface = try readImage(allocator, value);
            if (surface.width != view.width or surface.height != view.height) {
                surface.deinit();
                return error.InvalidOverlay;
            }
            document.activePixels().deinit();
            document.activePixels().* = surface;
            overlay = .{ .start = name_offset - 1, .end = base + parser.offset };
        } else {
            if (overlay != null) return error.InvalidOverlay;
            if (tag.is("image", false)) {
                if (tag.get("href") orelse tag.get("xlink:href")) |value| if (std.mem.startsWith(u8, value, image_prefix) and !style.hidden) {
                    var image = try readImage(allocator, value);
                    defer image.deinit();
                    try geometry.drawImage(&document.layers.items[0].pixels, tag, style, image, &budget);
                };
            } else try geometry.draw(&document.layers.items[0].pixels, tag, style, hit, name_offset + tag.name.len, &budget);
        }
        if (!tag.empty) {
            if (depth == stack.len) return error.SvgTooComplex;
            stack[depth] = .{ .name = tag.name, .style = style };
            depth += 1;
        }
    }
    if (try parser.next() != null) return error.InvalidSvg;
    const source = if (overlay) |span| try std.mem.concat(arena.allocator(), u8, &.{ bytes[0..span.start], bytes[span.end..] }) else bytes;
    try document.setVector(document.layers.items[0].id, source);
    return .{ .view = view, .document = document };
}

pub fn decode(allocator: Allocator, bytes: []const u8) !Document {
    return (try parse(allocator, bytes, null)).document;
}

pub fn decodeLimited(allocator: Allocator, bytes: []const u8, max_side: u32) !Document {
    return (try parseLimited(allocator, bytes, null, max_side)).document;
}

fn checkBase(document: Document, parsed: Document) !void {
    const base = document.layers.items[0];
    if (base.id != document.vector.?.layer_id or !base.visible or base.mode != .normal or base.parent != null or base.group or base.opacity != 255 or base.offset_x != 0 or base.offset_y != 0 or base.frame != document.activeFrame() or document.width != parsed.width or document.height != parsed.height) return error.ModifiedSvgBase;
    const original = parsed.layers.items[0].pixels;
    for (base.pixels.tiles, original.tiles, 0..) |current, previous, index| {
        if (current == previous) continue;
        const side = @import("surface.zig").tile_side;
        const left = index % original.columns * side;
        const top = index / original.columns * side;
        for (top..@min(top + side, original.height)) |row| for (left..@min(left + side, original.width)) |column| {
            if (!base.pixels.get(@intCast(column), @intCast(row)).eql(original.get(@intCast(column), @intCast(row)))) return error.ModifiedSvgBase;
        };
    }
}

pub fn recolor(document: *Document, horizontal: i32, vertical: i32, color: Color) !void {
    const source = document.vector orelse return error.NoVector;
    const allocator = document.allocator;
    var hit = geometry.Hit{ .horizontal = horizontal, .vertical = vertical };
    var check = try parse(allocator, source.bytes, &hit);
    defer check.document.deinit();
    try checkBase(document.*, check.document);
    const offset = hit.offset orelse return error.NoSvgShape;
    const tail = source.bytes[offset..];
    var position: usize = 0;
    var start: usize = 0;
    var end: usize = 0;
    while (position < tail.len) {
        while (std.ascii.isWhitespace(tail[position])) position += 1;
        if (tail[position] == '>' or tail[position] == '/') break;
        const equal = std.mem.indexOfScalarPos(u8, tail, position, '=') orelse return error.InvalidSvg;
        const key = std.mem.trimEnd(u8, tail[position..equal], " \r\t\n");
        if (std.mem.eql(u8, key, "style")) return error.StyledSvgShape;
        position = equal + 1;
        while (std.ascii.isWhitespace(tail[position])) position += 1;
        const close = std.mem.indexOfScalarPos(u8, tail, position + 1, tail[position]) orelse return error.InvalidSvg;
        if (std.mem.eql(u8, key, "fill")) {
            start = position + 1;
            end = close;
        }
        position = close + 1;
    }
    var rgb: [9]u8 = undefined;
    const code = try std.fmt.bufPrint(&rgb, "#{X:0>2}{X:0>2}{X:0>2}{X:0>2}", .{ color.red, color.green, color.blue, color.alpha });
    const replacement = try std.mem.concat(allocator, u8, &.{ source.bytes[0 .. offset + start], if (end == 0) " fill=\"" else "", if (color.alpha == 255) code[0..7] else code, if (end == 0) "\"" else "", tail[end..] });
    defer allocator.free(replacement);
    var updated = try decode(allocator, replacement);
    defer updated.deinit();
    try document.setVector(source.layer_id, replacement);
    std.mem.swap(Surface, &document.layers.items[0].pixels, &updated.layers.items[0].pixels);
}

pub fn encode(allocator: Allocator, document: Document) ![]u8 {
    var output = std.Io.Writer.Allocating.init(allocator);
    defer output.deinit();
    const writer = &output.writer;
    var view = View{ .width = document.width, .height = document.height, .empty = false };
    var suffix: []const u8 = "";
    var pixels = if (document.vector) |source| block: {
        var parsed = try parse(allocator, source.bytes, null);
        defer parsed.document.deinit();
        try checkBase(document, parsed.document);
        if (!parsed.document.activePixels().isUniform(.transparent)) return error.InvalidOverlay;
        var copy = try document.clone();
        defer copy.deinit();
        copy.layers.items[0].visible = false;
        for (copy.layers.items[1..]) |layer| if (layer.visible and layer.parent == null and (layer.mode != .normal or layer.clipping)) return error.UnsupportedSvgBlend;
        view = parsed.view;
        var overlay = try copy.composite();
        errdefer overlay.deinit();
        if (overlay.isUniform(.transparent)) {
            overlay.deinit();
            return allocator.dupe(u8, source.bytes);
        }
        if (!view.overlay_supported) return error.UnsupportedSvgOverlay;
        try writer.writeAll(source.bytes[0..view.end]);
        if (view.empty) {
            try writer.writeByte('>');
            suffix = source.bytes[view.end + 2 ..];
        } else suffix = source.bytes[view.end..];
        break :block overlay;
    } else block: {
        try writer.print("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d}\" height=\"{d}\">", .{ document.width, document.height });
        break :block try document.composite();
    };
    defer pixels.deinit();
    const png = try codec.encodePng(allocator, pixels);
    defer allocator.free(png);
    try writer.print("<image " ++ marker ++ "=\"1\" x=\"{d}\" y=\"{d}\" width=\"{d}\" height=\"{d}\" preserveAspectRatio=\"none\" href=\"" ++ image_prefix, .{ view.left, view.top, @as(f64, @floatFromInt(view.width)) / view.sx, @as(f64, @floatFromInt(view.height)) / view.sy });
    try std.base64.standard.Encoder.encodeWriter(writer, png);
    try writer.writeAll("\"/>");
    if (view.empty or document.vector == null) try writer.writeAll("</svg>");
    try writer.writeAll(suffix);
    if (output.written().len > max_size) return error.FileTooLarge;
    return output.toOwnedSlice();
}
