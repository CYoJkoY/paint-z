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
    user_width: f64 = 0,
    user_height: f64 = 0,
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
        view.user_width = width;
        view.user_height = height;
        if (root.get("style")) |text| view.overlay_supported = geometry.InlineStyle.parse(text).overlay_safe;
        for ([_][]const u8{ "transform", "filter", "mask", "clip-path", "display", "visibility", "opacity" }) |key| {
            if (root.get(key) != null) view.overlay_supported = false;
        }
        if (root.get("viewBox") != null) {
            view.user_width = box[2];
            view.user_height = box[3];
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
        if (std.ascii.eqlIgnoreCase(key, "style") or std.ascii.eqlIgnoreCase(key, "fill") or std.ascii.eqlIgnoreCase(key, "stroke") or std.ascii.eqlIgnoreCase(key, "color")) {
            if (std.mem.indexOfAny(u8, attribute.value, "\\@\"'") != null or std.mem.indexOf(u8, attribute.value, "/*") != null or std.ascii.findIgnoreCase(attribute.value, "expression(") != null) return error.UnsafeSvg;
        }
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

const Frame = struct {
    name: []const u8,
    style: geometry.Style,
    backdrop: *Surface,
    isolated: ?Surface = null,

    fn start(self: *Frame, tag: xml.Tag, style: geometry.Style, backdrop: *Surface, budget: *usize) !void {
        self.* = .{ .name = tag.name, .style = style, .backdrop = backdrop };
        if (!style.needsIsolation(tag)) return;
        try geometry.spend(budget, backdrop.tiles.len);
        self.isolated = try Surface.init(backdrop.allocator, backdrop.width, backdrop.height);
    }

    fn pixels(self: *Frame) *Surface {
        return if (self.isolated) |*surface| surface else self.backdrop;
    }

    fn finish(self: *Frame, budget: *usize) !void {
        const surface = self.isolated orelse return;
        const opacity: u8 = @intFromFloat(@round(self.style.opacity * 255));
        for (surface.tiles, 0..) |tile, index| {
            const source = tile orelse continue;
            try geometry.spend(budget, source.pixels.len);
            const destination = try self.backdrop.writableTile(index);
            for (destination, &source.pixels) |*pixel, color| {
                if (color.alpha != 0) pixel.* = @import("blend.zig").composite(pixel.*, color, .normal, opacity);
            }
        }
        self.isolated.?.deinit();
        self.isolated = null;
    }
};

fn parse(allocator: Allocator, bytes: []const u8, hit: ?*geometry.Hit) !Parsed {
    return parseLimited(allocator, bytes, hit, 32768, .current);
}

const Preview = enum { current, flat, legacy };

fn parseLimited(allocator: Allocator, bytes: []const u8, hit: ?*geometry.Hit, max_side: u32, preview: Preview) !Parsed {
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
    var stack: [97]Frame = undefined;
    var depth: usize = 0;
    defer for (stack[0..depth]) |*frame| {
        if (frame.isolated) |*surface| surface.deinit();
    };
    const gradients: geometry.Gradients = if (preview == .current and std.mem.indexOf(u8, text, "Gradient") != null)
        try geometry.collectGradients(parser, .{ .horizontal = view.user_width, .vertical = view.user_height })
    else
        .empty;
    const initial = geometry.Style{
        .matrix = .{ .xx = view.sx, .yy = view.sy, .tx = -view.left * view.sx, .ty = -view.top * view.sy },
        .legacy = preview == .legacy,
        .gradients = if (gradients.count() > 0) &gradients else null,
    };
    var overlay: ?struct { start: usize, end: usize } = null;
    var budget: usize = 200_000_000;
    var count: usize = 0;
    if (root.empty) {
        view.end = base + parser.offset - 2;
    } else {
        try stack[0].start(root, try initial.child(root), &document.layers.items[0].pixels, &budget);
        depth = 1;
    }
    while (depth > 0) {
        count += 1;
        if (count > 100000) return error.SvgTooComplex;
        parser.offset = std.mem.indexOfScalarPos(u8, text, parser.offset, '<') orelse return error.InvalidSvg;
        const tag = try parser.next() orelse return error.InvalidSvg;
        const name_offset = @intFromPtr(tag.name.ptr) - @intFromPtr(bytes.ptr);
        if (tag.closing) {
            if (!std.mem.eql(u8, tag.name, stack[depth - 1].name)) return error.InvalidSvg;
            try stack[depth - 1].finish(&budget);
            depth -= 1;
            if (depth == 0) view.end = name_offset - 2;
            continue;
        }
        try validate(tag);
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
            if (depth == stack.len - 1 and !tag.empty) return error.SvgTooComplex;
            const parent = &stack[depth - 1];
            const frame = &stack[depth];
            var style = try parent.style.child(tag);
            try frame.start(tag, style, parent.pixels(), &budget);
            depth += 1;
            if (frame.isolated != null) style.opacity = 1;
            if (tag.is("image", false)) {
                if (tag.get("href") orelse tag.get("xlink:href")) |value| if (std.mem.startsWith(u8, value, image_prefix) and !style.hidden and !style.invisible) {
                    var image = try readImage(allocator, value);
                    defer image.deinit();
                    try geometry.drawImage(frame.pixels(), tag, style, image, &budget);
                };
            } else {
                const offset = name_offset + tag.name.len;
                try geometry.draw(frame.pixels(), tag, style, hit, offset, &budget);
                if (hit) |target| if (target.offset == offset) try locateFill(bytes, tag, target);
            }
            if (tag.empty) {
                try frame.finish(&budget);
                depth -= 1;
            }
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
    return (try parseLimited(allocator, bytes, null, max_side, .current)).document;
}

fn checkBase(document: Document, parsed: Document) !void {
    const base = document.layers.items[0];
    if (base.id != document.vector.?.layer_id or !base.visible or base.mode != .normal or base.parent != null or base.group or base.opacity != 255 or base.offset_x != 0 or base.offset_y != 0 or base.frame != document.activeFrame() or document.width != parsed.width or document.height != parsed.height) return error.ModifiedSvgBase;
    if (samePreview(base.pixels, parsed.layers.items[0].pixels)) return;
    const source = document.vector.?.bytes;
    for ([_]Preview{ .flat, .legacy }) |preview| {
        if (preview == .flat and std.mem.indexOf(u8, source, "Gradient") == null) continue;
        var old = parseLimited(document.allocator, source, null, 32768, preview) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => continue,
        };
        defer old.document.deinit();
        if (samePreview(base.pixels, old.document.layers.items[0].pixels)) return;
    }
    return error.ModifiedSvgBase;
}

fn samePreview(base: Surface, original: Surface) bool {
    for (base.tiles, original.tiles, 0..) |current, previous, index| {
        if (current == previous) continue;
        const side = @import("surface.zig").tile_side;
        const left = index % original.columns * side;
        const top = index / original.columns * side;
        for (top..@min(top + side, original.height)) |row| for (left..@min(left + side, original.width)) |column| {
            if (!base.get(@intCast(column), @intCast(row)).eql(original.get(@intCast(column), @intCast(row)))) return false;
        };
    }
    return true;
}

fn sourcePosition(bytes: []const u8, start: usize, decoded: []const u8) !usize {
    var position = start;
    var index: usize = 0;
    while (index < decoded.len) {
        if (bytes[position] == '&') {
            position = (std.mem.indexOfScalarPos(u8, bytes, position, ';') orelse return error.InvalidSvg) + 1;
            index += try std.unicode.utf8ByteSequenceLength(decoded[index]);
        } else {
            if (bytes[position] == '\r' and bytes[position + 1] == '\n') position += 1;
            position += 1;
            index += 1;
        }
    }
    return position;
}

fn locateFill(bytes: []const u8, tag: xml.Tag, hit: *geometry.Hit) !void {
    hit.end = null;
    const declarations = geometry.InlineStyle.parse(tag.get("style") orelse "");
    const inline_fill = declarations.values.get(.fill);
    const key = if (inline_fill != null) "style" else "fill";
    for (tag.attributes[0..tag.count]) |attribute| {
        if (!std.mem.eql(u8, attribute.name, key)) continue;
        const name_end = @intFromPtr(attribute.name.ptr) - @intFromPtr(bytes.ptr) + attribute.name.len;
        const quote = std.mem.indexOfAnyPos(u8, bytes, name_end, "\"'") orelse return error.InvalidSvg;
        const value = inline_fill orelse std.mem.trim(u8, attribute.value, " \t\r\n");
        const prefix = @intFromPtr(value.ptr) - @intFromPtr(attribute.value.ptr);
        hit.offset = try sourcePosition(bytes, quote + 1, attribute.value[0..prefix]);
        hit.end = try sourcePosition(bytes, hit.offset.?, value);
        break;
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
    var rgb: [9]u8 = undefined;
    const code = try std.fmt.bufPrint(&rgb, "#{X:0>2}{X:0>2}{X:0>2}{X:0>2}", .{ color.red, color.green, color.blue, color.alpha });
    const replacement = try std.mem.concat(allocator, u8, &.{ source.bytes[0..offset], if (hit.end == null) " fill=\"" else "", if (color.alpha == 255) code[0..7] else code, if (hit.end == null) "\"" else "", source.bytes[hit.end orelse offset ..] });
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
