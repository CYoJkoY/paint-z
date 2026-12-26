const std = @import("std");
const Tag = @import("ora_xml.zig").Tag;
const Color = @import("color.zig").Color;
const Surface = @import("surface.zig").Surface;
const tools = @import("tools.zig");
const Point = tools.Point;
const eql = std.mem.eql;

pub const Numbers = struct {
    rest: []const u8,

    fn skip(self: *Numbers) bool {
        self.rest = std.mem.trimStart(u8, self.rest, " ,\t\r\n");
        return self.rest.len > 0;
    }

    pub fn read(self: *Numbers) !f64 {
        if (!self.skip()) return error.InvalidSvgNumber;
        var end: usize = 0;
        var decimal = false;
        while (end < self.rest.len) : (end += 1) {
            const byte = self.rest[end];
            if (std.ascii.isDigit(byte)) continue;
            if ((byte == '-' or byte == '+') and (end == 0 or std.ascii.toLower(self.rest[end - 1]) == 'e')) continue;
            if (byte == '.' and !decimal) {
                decimal = true;
                continue;
            }
            if (std.ascii.toLower(byte) == 'e' and end != 0) continue;
            break;
        }
        const value = try std.fmt.parseFloat(f64, self.rest[0..end]);
        if (!(@abs(value) <= 1e7)) return error.InvalidSvgNumber;
        self.rest = self.rest[end..];
        return value;
    }

    fn point(self: *Numbers, origin: Point) !Point {
        return pt(origin.horizontal + try self.read(), origin.vertical + try self.read());
    }

    fn flag(self: *Numbers) !bool {
        if (!self.skip() or (self.rest[0] != '0' and self.rest[0] != '1')) return error.InvalidSvgPath;
        const value = self.rest[0] == '1';
        self.rest = self.rest[1..];
        return value;
    }
};

pub fn number(tag: Tag, key: []const u8, fallback: f64) f64 {
    var values = Numbers{ .rest = tag.get(key) orelse return fallback };
    const value = values.read() catch return fallback;
    return if (eql(u8, values.rest, "%")) value * fallback / 100 else value;
}

fn pt(horizontal: f64, vertical: f64) Point {
    return .{ .horizontal = horizontal, .vertical = vertical };
}

const Matrix = struct {
    xx: f64 = 1,
    xy: f64 = 0,
    yx: f64 = 0,
    yy: f64 = 1,
    tx: f64 = 0,
    ty: f64 = 0,

    fn apply(self: Matrix, point: Point) Point {
        return pt(self.xx * point.horizontal + self.xy * point.vertical + self.tx, self.yx * point.horizontal + self.yy * point.vertical + self.ty);
    }

    fn inverse(self: Matrix) ?Matrix {
        const determinant = self.xx * self.yy - self.xy * self.yx;
        if (!std.math.isFinite(determinant) or determinant == 0) return null;
        var result: Matrix = .{ .xx = self.yy / determinant, .xy = -self.xy / determinant, .yx = -self.yx / determinant, .yy = self.xx / determinant };
        const translation = result.apply(pt(-self.tx, -self.ty));
        result.tx = translation.horizontal;
        result.ty = translation.vertical;
        return result;
    }

    fn append(self: *Matrix, other: Matrix) void {
        const origin = self.apply(pt(other.tx, other.ty));
        self.* = .{
            .xx = self.xx * other.xx + self.xy * other.yx,
            .xy = self.xx * other.xy + self.xy * other.yy,
            .yx = self.yx * other.xx + self.yy * other.yx,
            .yy = self.yx * other.xy + self.yy * other.yy,
            .tx = origin.horizontal,
            .ty = origin.vertical,
        };
    }

    fn transform(self: *Matrix, text: []const u8) !void {
        var remaining = text;
        while (std.mem.indexOfScalar(u8, remaining, '(')) |start| {
            const name = std.mem.trim(u8, remaining[0..start], " ,\t\n");
            remaining = remaining[start + 1 ..];
            const end = std.mem.indexOfScalar(u8, remaining, ')') orelse return error.InvalidTransform;
            var values = Numbers{ .rest = remaining[0..end] };
            remaining = remaining[end + 1 ..];
            const first = try values.read();
            if (eql(u8, name, "translate")) {
                self.append(.{ .tx = first, .ty = if (values.skip()) try values.read() else 0 });
            } else if (eql(u8, name, "scale")) {
                self.append(.{ .xx = first, .yy = if (values.skip()) try values.read() else first });
            } else if (eql(u8, name, "matrix")) {
                self.append(.{ .xx = first, .yx = try values.read(), .xy = try values.read(), .yy = try values.read(), .tx = try values.read(), .ty = try values.read() });
            } else if (eql(u8, name, "rotate")) {
                const angle = first * std.math.pi / 180;
                const center = if (values.skip()) try values.point(pt(0, 0)) else pt(0, 0);
                self.append(.{ .tx = center.horizontal, .ty = center.vertical });
                self.append(.{ .xx = @cos(angle), .xy = -@sin(angle), .yx = @sin(angle), .yy = @cos(angle) });
                self.append(.{ .tx = -center.horizontal, .ty = -center.vertical });
            } else if (eql(u8, name, "skewX") or eql(u8, name, "skewY")) {
                const shear = @tan(first * std.math.pi / 180);
                self.append(if (eql(u8, name, "skewX")) .{ .xy = shear } else .{ .yx = shear });
            }
        }
    }
};

const whitespace = " \t\r\n";
const matches = std.ascii.eqlIgnoreCase;

fn component(text: []const u8, scale: f64) ?f64 {
    if (text.len == 0 or text[0] == ',') return null;
    var values = Numbers{ .rest = text };
    const value = values.read() catch return null;
    const divisor: f64 = if (eql(u8, values.rest, "%")) 100 else if (values.rest.len == 0) scale else return null;
    return std.math.clamp(value / divisor, 0, 1);
}

fn byteValue(value: f64) u8 {
    return @intFromFloat(@round(value * 255));
}

fn functionalColor(text: []const u8, start: usize) ?Color {
    if (text[text.len - 1] != ')') return null;
    const name = text[0..start];
    const hsl = matches(name, "hsl") or matches(name, "hsla");
    if (!hsl and !matches(name, "rgb") and !matches(name, "rgba")) return null;
    const args = text[start + 1 .. text.len - 1];
    var channels: [3][]const u8 = undefined;
    var alpha: f64 = 1;
    if (std.mem.indexOfScalar(u8, args, ',') != null) {
        var tokens = std.mem.splitScalar(u8, args, ',');
        for (&channels) |*channel| channel.* = std.mem.trim(u8, tokens.next() orelse return null, whitespace);
        if (tokens.next()) |last| alpha = component(std.mem.trim(u8, last, whitespace), 1) orelse return null;
        if (tokens.next() != null) return null;
    } else {
        const split = std.mem.indexOfScalar(u8, args, '/') orelse args.len;
        var tokens = std.mem.tokenizeAny(u8, args[0..split], whitespace);
        for (&channels) |*channel| channel.* = tokens.next() orelse return null;
        if (tokens.next() != null) return null;
        if (split < args.len) alpha = component(std.mem.trim(u8, args[split + 1 ..], whitespace), 1) orelse return null;
    }
    var rgb: [3]u8 = undefined;
    if (hsl) {
        var angle = Numbers{ .rest = channels[0] };
        const hue = angle.read() catch return null;
        const turn: f64 = if (angle.rest.len == 0 or matches(angle.rest, "deg")) 360 else if (matches(angle.rest, "turn")) 1 else if (matches(angle.rest, "rad")) 2 * std.math.pi else if (matches(angle.rest, "grad")) 400 else return null;
        const saturation = component(channels[1], 100) orelse return null;
        const lightness = component(channels[2], 100) orelse return null;
        const amplitude = saturation * @min(lightness, 1 - lightness);
        for (&rgb, [_]f64{ 0, 8, 4 }) |*channel, offset| {
            const phase = @mod(hue / turn * 12 + offset, 12);
            channel.* = byteValue(lightness - amplitude * std.math.clamp(@min(phase - 3, 9 - phase), -1, 1));
        }
    } else {
        for (&rgb, channels) |*channel, value| channel.* = byteValue(component(value, 255) orelse return null);
    }
    return Color.rgba(rgb[0], rgb[1], rgb[2], byteValue(alpha));
}

fn paint(text: []const u8) ?Color {
    if (text.len == 0) return null;
    if (text[0] == '#') {
        for (text[1..]) |digit| if (!std.ascii.isHex(digit)) return null;
        if (text.len == 4 or text.len == 5) {
            var digits: [8]u8 = undefined;
            for (text[1..], 0..) |digit, index| @memset(digits[2 * index ..][0..2], digit);
            return Color.parse(digits[0 .. 2 * (text.len - 1)]) catch null;
        }
        return Color.parse(text) catch null;
    }
    if (std.ascii.startsWithIgnoreCase(text, "url(#")) {
        const end = std.mem.indexOfScalar(u8, text, ')') orelse return null;
        const fallback = std.mem.trim(u8, text[end + 1 ..], whitespace);
        if (fallback.len == 0 or std.ascii.startsWithIgnoreCase(fallback, "url(")) return .black;
        return paint(fallback);
    }
    if (std.mem.indexOfScalar(u8, text, '(')) |start| return functionalColor(text, start);
    if (matches(text, "none") or matches(text, "transparent")) return .transparent;
    const names = [_]struct { []const u8, []const u8 }{
        .{ "black", "000000" },   .{ "white", "ffffff" },  .{ "grey", "808080" },          .{ "gray", "808080" },
        .{ "red", "ff0000" },     .{ "green", "008000" },  .{ "blue", "0000ff" },          .{ "yellow", "ffff00" },
        .{ "orange", "ffa500" },  .{ "purple", "800080" }, .{ "pink", "ffc0cb" },          .{ "cyan", "00ffff" },
        .{ "magenta", "ff00ff" }, .{ "lime", "00ff00" },   .{ "silver", "c0c0c0" },        .{ "maroon", "800000" },
        .{ "olive", "808000" },   .{ "navy", "000080" },   .{ "teal", "008080" },          .{ "aqua", "00ffff" },
        .{ "fuchsia", "ff00ff" }, .{ "gold", "ffd700" },   .{ "rebeccapurple", "663399" }, .{ "steelblue", "4682b4" },
    };
    for (names) |entry| if (matches(text, entry[0])) return Color.parse(entry[1]) catch unreachable;
    return Color.parse(text) catch null;
}

const Property = enum { color, fill, stroke, @"fill-rule", @"stroke-width", opacity, @"fill-opacity", @"stroke-opacity", display, visibility, @"stop-color", @"stop-opacity" };

fn nextDeclaration(rest: *[]const u8) ?[]const u8 {
    if (rest.len == 0) return null;
    var depth: usize = 0;
    const text = rest.*;
    for (text, 0..) |byte, index| switch (byte) {
        '(' => depth += 1,
        ')' => depth -|= 1,
        ';' => if (depth == 0) {
            rest.* = text[index + 1 ..];
            return text[0..index];
        },
        else => {},
    };
    rest.* = "";
    return text;
}

pub const InlineStyle = struct {
    values: std.EnumArray(Property, ?[]const u8) = .initFill(null),
    overlay_safe: bool = true,

    pub fn parse(text: []const u8) InlineStyle {
        var result: InlineStyle = .{};
        var important: std.EnumSet(Property) = .empty;
        var rest = text;
        while (nextDeclaration(&rest)) |declaration| {
            const split = std.mem.indexOfScalar(u8, declaration, ':') orelse continue;
            const key = std.mem.trim(u8, declaration[0..split], whitespace);
            const property = for (std.enums.values(Property)) |candidate| {
                if (matches(key, @tagName(candidate))) break candidate;
            } else {
                result.overlay_safe = false;
                continue;
            };
            if (property == .opacity or property == .display or property == .visibility) result.overlay_safe = false;
            var value = std.mem.trim(u8, declaration[split + 1 ..], whitespace);
            const priority = if (std.mem.lastIndexOfScalar(u8, value, '!')) |mark|
                if (matches(std.mem.trimStart(u8, value[mark + 1 ..], whitespace), "important")) mark else null
            else
                null;
            if (priority) |mark| {
                value = std.mem.trimEnd(u8, value[0..mark], whitespace);
            } else if (important.contains(property)) continue;
            if (value.len == 0) continue;
            switch (property) {
                .opacity, .@"fill-opacity", .@"stroke-opacity" => {
                    if (component(value, 1) == null and !matches(value, "inherit") and !matches(value, "initial") and !matches(value, "unset")) continue;
                },
                .color, .fill, .stroke => if (value[0] == '#' and paint(value) == null) continue,
                else => {},
            }
            if (priority != null) important.insert(property);
            result.values.set(property, value);
        }
        return result;
    }

    fn get(self: *const InlineStyle, tag: *const Tag, property: Property) ?[]const u8 {
        if (self.values.get(property)) |value| return value;
        return std.mem.trim(u8, tag.get(@tagName(property)) orelse return null, whitespace);
    }
};

fn inheritedPaint(text: []const u8, inherited: ?Color, initial: Color) ?Color {
    if (matches(text, "currentColor")) return null;
    if (matches(text, "initial")) return initial;
    return paint(text) orelse inherited;
}

fn paintOpacity(text: []const u8, inherited: f64) f64 {
    return if (matches(text, "initial")) 1 else component(text, 1) orelse inherited;
}

const Stop = struct { offset: f64, color: Color };
pub const Gradients = std.StringHashMapUnmanaged(Gradient);

const Gradient = struct {
    stops: std.ArrayList(Stop) = .empty,
    object_box: bool,
    transform: Matrix = .{},
    origin: Point,
    direction: Point,
    radial: bool,
    spread: enum { pad, repeat, reflect } = .pad,

    fn length(tag: Tag, key: []const u8, extent: f64, fraction: f64) f64 {
        const text = tag.get(key) orelse return extent * fraction;
        var numbers = Numbers{ .rest = text };
        const value = numbers.read() catch return extent * fraction;
        return if (eql(u8, numbers.rest, "%")) value * extent / 100 else value;
    }

    fn init(tag: Tag, viewport: Point) !Gradient {
        const object_box = !eql(u8, tag.get("gradientUnits") orelse "", "userSpaceOnUse");
        const width = if (object_box) 1 else viewport.horizontal;
        const height = if (object_box) 1 else viewport.vertical;
        const radial = tag.is("radialGradient", false);
        const origin = if (radial) pt(length(tag, "cx", width, 0.5), length(tag, "cy", height, 0.5)) else pt(length(tag, "x1", width, 0), length(tag, "y1", height, 0));
        var result = Gradient{
            .object_box = object_box,
            .radial = radial,
            .origin = origin,
            .direction = if (radial) pt(@max(0, length(tag, "r", @sqrt((width * width + height * height) / 2), 0.5)), 0) else pt(length(tag, "x2", width, 1) - origin.horizontal, length(tag, "y2", height, 0) - origin.vertical),
        };
        if (tag.get("gradientTransform")) |text| try result.transform.transform(text);
        const spread = tag.get("spreadMethod") orelse "";
        if (eql(u8, spread, "reflect")) result.spread = .reflect;
        if (eql(u8, spread, "repeat")) result.spread = .repeat;
        return result;
    }

    fn add(self: *Gradient, allocator: std.mem.Allocator, tag: Tag) !void {
        const declarations = InlineStyle.parse(tag.get("style") orelse "");
        const text = declarations.get(&tag, .@"stop-color") orelse "black";
        var color = paint(if (matches(text, "currentColor")) declarations.get(&tag, .color) orelse "black" else text) orelse Color.black;
        const opacity = component(declarations.get(&tag, .@"stop-opacity") orelse "1", 1) orelse 1;
        color.alpha = @intFromFloat(@round(@as(f64, @floatFromInt(color.alpha)) * opacity));
        const previous = if (self.stops.getLastOrNull()) |last| last.offset else 0;
        try self.stops.append(allocator, .{ .offset = @max(previous, component(tag.get("offset") orelse "0", 1) orelse 0), .color = color });
    }

    fn sampler(self: *const Gradient, matrix: Matrix, points: []const Point) ?Sampler {
        if (self.stops.items.len == 0) return null;
        var mapping = matrix;
        if (self.object_box) {
            var low = points[0];
            var high = low;
            for (points[1..]) |point| {
                low = pt(@min(low.horizontal, point.horizontal), @min(low.vertical, point.vertical));
                high = pt(@max(high.horizontal, point.horizontal), @max(high.vertical, point.vertical));
            }
            mapping.append(.{ .tx = low.horizontal, .ty = low.vertical, .xx = high.horizontal - low.horizontal, .yy = high.vertical - low.vertical });
        }
        mapping.append(self.transform);
        return .{ .gradient = self, .inverse = mapping.inverse() orelse return null };
    }

    fn mix(first: u8, last: u8, ratio: f64) u8 {
        return @intFromFloat(@round(@as(f64, @floatFromInt(first)) * (1 - ratio) + @as(f64, @floatFromInt(last)) * ratio));
    }

    fn sample(self: *const Gradient, point: Point) Color {
        const horizontal = point.horizontal - self.origin.horizontal;
        const vertical = point.vertical - self.origin.vertical;
        const axis = self.direction;
        const stops = self.stops.items;
        const squared = axis.horizontal * axis.horizontal + axis.vertical * axis.vertical;
        if (squared == 0) return stops[stops.len - 1].color;
        const raw = if (self.radial) @sqrt(horizontal * horizontal + vertical * vertical) / axis.horizontal else (horizontal * axis.horizontal + vertical * axis.vertical) / squared;
        if (!std.math.isFinite(raw)) return stops[stops.len - 1].color;
        const ratio = switch (self.spread) {
            .pad => raw,
            .repeat => raw - @floor(raw),
            .reflect => 1 - @abs(@mod(raw, 2) - 1),
        };
        var low: usize = 0;
        var high = stops.len;
        while (low < high) {
            const middle = (low + high) / 2;
            if (stops[middle].offset <= ratio) low = middle + 1 else high = middle;
        }
        if (low == 0) return stops[0].color;
        const first = stops[low - 1];
        if (low == stops.len) return first.color;
        const last = stops[low];
        const fraction = (ratio - first.offset) / (last.offset - first.offset);
        return .rgba(mix(first.color.red, last.color.red, fraction), mix(first.color.green, last.color.green, fraction), mix(first.color.blue, last.color.blue, fraction), mix(first.color.alpha, last.color.alpha, fraction));
    }
};

const Sampler = struct { gradient: *const Gradient, inverse: Matrix };

pub fn collectGradients(parser_start: @import("ora_xml.zig").Parser, viewport: Point) !Gradients {
    var parser = parser_start;
    var gradients: Gradients = .empty;
    var active: ?*Gradient = null;
    var count: usize = 0;
    while (std.mem.indexOfScalarPos(u8, parser.bytes, parser.offset, '<')) |start| {
        count += 1;
        if (count > 100000) return error.SvgTooComplex;
        parser.offset = start;
        const tag = try parser.next() orelse break;
        if (eql(u8, tag.name, "linearGradient") or eql(u8, tag.name, "radialGradient")) {
            active = null;
            if (tag.closing or tag.empty) continue;
            const id = tag.get("id") orelse continue;
            const gradient = Gradient.init(tag, viewport) catch continue;
            const entry = try gradients.getOrPut(parser.allocator, id);
            if (entry.found_existing) continue;
            entry.value_ptr.* = gradient;
            active = entry.value_ptr;
        } else if (tag.is("stop", false)) {
            if (active) |gradient| try gradient.add(parser.allocator, tag);
        }
    }
    return gradients;
}

pub const Style = struct {
    matrix: Matrix = .{},
    hidden: bool = false,
    invisible: bool = false,
    color: Color = .black,
    fill: ?Color = .black,
    gradients: ?*const Gradients = null,
    gradient: ?*const Gradient = null,
    stroke: ?Color = .transparent,
    width: f64 = 1,
    opacity: f64 = 1,
    fill_opacity: f64 = 1,
    stroke_opacity: f64 = 1,
    even_odd: bool = false,
    legacy: bool = false,

    fn scaledPaint(self: Style, value: ?Color, opacity: f64) Color {
        var color = value orelse self.color;
        color.alpha = @intFromFloat(@round(@as(f64, @floatFromInt(color.alpha)) * opacity * self.opacity));
        return color;
    }

    pub fn needsIsolation(self: Style, tag: Tag) bool {
        if (self.legacy or self.hidden or self.opacity >= 1) return false;
        if (!tag.empty) return true;
        if (tag.is("image", false)) return false;
        return (self.gradient != null or (self.fill orelse self.color).alpha != 0) and self.fill_opacity > 0 and
            (self.stroke orelse self.color).alpha != 0 and self.stroke_opacity > 0 and self.width > 0;
    }

    pub fn child(parent: Style, tag: Tag) !Style {
        var result = parent;
        for ([_][]const u8{ "defs", "clipPath", "mask", "symbol", "pattern", "marker", "metadata" }) |name| if (tag.is(name, false)) {
            result.hidden = true;
        };
        if (tag.get("transform")) |text| try result.matrix.transform(text);
        if (parent.legacy) {
            result.applyLegacyPaint(tag);
            return result;
        }
        const declarations = InlineStyle.parse(tag.get("style") orelse "");
        if (declarations.get(&tag, .color)) |value| result.color = inheritedPaint(value, parent.color, .black) orelse parent.color;
        if (declarations.get(&tag, .fill)) |value| {
            result.fill = inheritedPaint(value, parent.fill, .black);
            if (!matches(value, "inherit") and !matches(value, "unset")) result.gradient = null;
            if (parent.gradients) |gradients| {
                if (std.ascii.startsWithIgnoreCase(value, "url(#")) {
                    if (std.mem.indexOfScalar(u8, value, ')')) |end| result.gradient = gradients.getPtr(value[5..end]);
                }
            }
        }
        if (declarations.get(&tag, .stroke)) |value| result.stroke = inheritedPaint(value, parent.stroke, .transparent);
        if (declarations.get(&tag, .@"fill-rule")) |value| {
            if (matches(value, "evenodd")) result.even_odd = true;
            if (matches(value, "nonzero") or matches(value, "initial")) result.even_odd = false;
        }
        if (declarations.get(&tag, .@"stroke-width")) |value| {
            var numbers = Numbers{ .rest = value };
            const width = numbers.read() catch parent.width;
            if (numbers.rest.len == 0 or matches(numbers.rest, "px")) result.width = width;
            if (eql(u8, numbers.rest, "%")) result.width = width * parent.width / 100;
            if (matches(value, "initial")) result.width = 1;
        }
        result.opacity = 1;
        if (declarations.get(&tag, .opacity)) |value| result.opacity = if (matches(value, "inherit")) parent.opacity else component(value, 1) orelse 1;
        if (declarations.get(&tag, .@"fill-opacity")) |value| result.fill_opacity = paintOpacity(value, parent.fill_opacity);
        if (declarations.get(&tag, .@"stroke-opacity")) |value| result.stroke_opacity = paintOpacity(value, parent.stroke_opacity);
        if (result.opacity == 0 or matches(declarations.get(&tag, .display) orelse "", "none")) result.hidden = true;
        if (declarations.get(&tag, .visibility)) |value| {
            if (matches(value, "visible") or matches(value, "initial")) result.invisible = false;
            if (matches(value, "hidden") or matches(value, "collapse")) result.invisible = true;
        }
        return result;
    }

    fn applyLegacyPaint(self: *Style, tag: Tag) void {
        if (tag.get("fill")) |value| self.fill = legacyPaint(value);
        if (tag.get("stroke")) |value| self.stroke = legacyPaint(value);
        if (tag.get("fill-rule")) |value| self.even_odd = eql(u8, value, "evenodd");
        self.width = number(tag, "stroke-width", self.width);
        self.opacity *= std.math.clamp(number(tag, "opacity", 1), 0, 1);
        self.fill_opacity = std.math.clamp(number(tag, "fill-opacity", self.fill_opacity), 0, 1);
        if (eql(u8, tag.get("display") orelse "", "none") or eql(u8, tag.get("visibility") orelse "", "hidden")) self.hidden = true;
        var declarations = std.mem.tokenizeScalar(u8, tag.get("style") orelse "", ';');
        while (declarations.next()) |declaration| {
            const split = std.mem.indexOfScalar(u8, declaration, ':') orelse continue;
            const key = std.mem.trim(u8, declaration[0..split], " \t");
            const value = std.mem.trim(u8, declaration[split + 1 ..], " \t");
            if (eql(u8, key, "fill")) self.fill = legacyPaint(value);
            if (eql(u8, key, "stroke")) self.stroke = legacyPaint(value);
            if (eql(u8, key, "fill-rule")) self.even_odd = eql(u8, value, "evenodd");
            if (eql(u8, key, "display") and eql(u8, value, "none")) self.hidden = true;
        }
    }
};

fn legacyPaint(text: []const u8) Color {
    if (text.len == 4 and text[0] == '#') return Color.parse(&.{ text[1], text[1], text[2], text[2], text[3], text[3] }) catch .black;
    for ([_][]const u8{ "none", "transparent", "white", "red", "green", "blue", "yellow", "gray", "orange", "purple", "pink", "cyan", "magenta" }) |name| {
        if (matches(text, name)) return paint(text) orelse unreachable;
    }
    return Color.parse(text) catch .black;
}

fn interpolate(first: Point, last: Point, amount: f64) Point {
    return pt(first.horizontal + (last.horizontal - first.horizontal) * amount, first.vertical + (last.vertical - first.vertical) * amount);
}

const Path = struct {
    points: std.ArrayList(Point) = .empty,
    starts: std.ArrayList(usize) = .empty,
    allocator: std.mem.Allocator,

    fn add(self: *Path, point: Point) !void {
        if (self.points.items.len >= 65536) return error.SvgTooComplex;
        try self.points.append(self.allocator, point);
    }

    fn arc(self: *Path, from: Point, to: Point, radii: Point, angle: f64, large: bool, sweep: bool) !void {
        var rx = @abs(radii.horizontal);
        var ry = @abs(radii.vertical);
        if (rx < 1e-9 or ry < 1e-9 or (from.horizontal == to.horizontal and from.vertical == to.vertical)) return;
        const cosine = @cos(angle);
        const sine = @sin(angle);
        const dx = (from.horizontal - to.horizontal) / 2;
        const dy = (from.vertical - to.vertical) / 2;
        const rotated_x = cosine * dx + sine * dy;
        const rotated_y = -sine * dx + cosine * dy;
        const scale = @max(1, @sqrt((rotated_x / rx) * (rotated_x / rx) + (rotated_y / ry) * (rotated_y / ry)));
        rx *= scale;
        ry *= scale;
        const horizontal = rotated_x / rx;
        const vertical = rotated_y / ry;
        const radius = horizontal * horizontal + vertical * vertical;
        if (!(radius > 0)) return;
        const sign: f64 = if (large == sweep) -1 else 1;
        const factor = sign * @sqrt(@max(0, 1 / radius - 1));
        const center_x = factor * vertical;
        const center_y = -factor * horizontal;
        const start = std.math.atan2(vertical - center_y, horizontal - center_x);
        var sweep_angle = std.math.atan2(-vertical - center_y, -horizontal - center_x) - start;
        if (sweep and sweep_angle < 0) sweep_angle += 2 * std.math.pi;
        if (!sweep and sweep_angle > 0) sweep_angle -= 2 * std.math.pi;
        const steps: usize = @max(1, @as(usize, @intFromFloat(@ceil(@abs(sweep_angle) * 16))));
        for (1..steps) |step| {
            const theta = start + sweep_angle * @as(f64, @floatFromInt(step)) / @as(f64, @floatFromInt(steps));
            const local_x = rx * (center_x + @cos(theta));
            const local_y = ry * (center_y + @sin(theta));
            try self.add(pt((from.horizontal + to.horizontal) / 2 + cosine * local_x - sine * local_y, (from.vertical + to.vertical) / 2 + sine * local_x + cosine * local_y));
        }
    }

    fn parse(self: *Path, data: []const u8) !void {
        var input = Numbers{ .rest = data };
        var command: u8 = 0;
        var current = pt(0, 0);
        var control = current;
        var previous: u8 = 0;
        while (input.skip()) {
            if (std.ascii.isAlphabetic(input.rest[0])) {
                command = input.rest[0];
                input.rest = input.rest[1..];
            }
            const origin = if (std.ascii.isLower(command)) current else pt(0, 0);
            const operation = std.ascii.toUpper(command);
            if (self.starts.items.len == 0 and operation != 'M') return error.InvalidSvgPath;
            switch (operation) {
                'M', 'L' => {
                    if (operation == 'M') {
                        try self.starts.append(self.allocator, self.points.items.len);
                        command = if (command == 'm') 'l' else 'L';
                    }
                    current = try input.point(origin);
                },
                'H' => current.horizontal = origin.horizontal + try input.read(),
                'V' => current.vertical = origin.vertical + try input.read(),
                'C', 'Q', 'S', 'T' => {
                    const cubic = operation == 'C' or operation == 'S';
                    const reflect = if (cubic) previous == 'C' or previous == 'S' else previous == 'Q' or previous == 'T';
                    const first = if (operation == 'C' or operation == 'Q') try input.point(origin) else if (reflect) interpolate(control, current, 2) else current;
                    control = if (cubic) try input.point(origin) else first;
                    const end = try input.point(origin);
                    for (1..20) |step| {
                        const amount = @as(f64, @floatFromInt(step)) / 20;
                        const left = interpolate(current, first, amount);
                        const right = interpolate(control, end, amount);
                        const middle = interpolate(first, control, amount);
                        try self.add(if (cubic) interpolate(interpolate(left, middle, amount), interpolate(middle, right, amount), amount) else interpolate(left, right, amount));
                    }
                    current = end;
                },
                'A' => {
                    const radii = try input.point(pt(0, 0));
                    const angle = try input.read() * std.math.pi / 180;
                    const large = try input.flag();
                    const sweep = try input.flag();
                    const end = try input.point(origin);
                    try self.arc(current, end, radii, angle, large, sweep);
                    current = end;
                },
                'Z' => {
                    if (self.starts.items.len == 0) return error.InvalidSvgPath;
                    current = self.points.items[self.starts.items[self.starts.items.len - 1]];
                    command = 0;
                },
                else => return error.InvalidSvgPath,
            }
            try self.add(current);
            previous = operation;
        }
    }

    fn shape(self: *Path, tag: Tag) !void {
        if (tag.is("path", false)) return self.parse(tag.get("d") orelse "");
        try self.starts.append(self.allocator, 0);
        if (tag.is("rect", false)) {
            const left = number(tag, "x", 0);
            const top = number(tag, "y", 0);
            const right = left + number(tag, "width", 0);
            const bottom = top + number(tag, "height", 0);
            for ([_]Point{ pt(left, top), pt(right, top), pt(right, bottom), pt(left, bottom), pt(left, top) }) |point| try self.add(point);
        } else if (tag.is("circle", false) or tag.is("ellipse", false)) {
            const horizontal = number(tag, "cx", 0);
            const vertical = number(tag, "cy", 0);
            const radius = number(tag, "r", 0);
            const rx = number(tag, "rx", radius);
            const ry = number(tag, "ry", radius);
            for (0..97) |step| {
                const angle = @as(f64, @floatFromInt(step)) * std.math.pi / 48;
                try self.add(pt(horizontal + rx * @cos(angle), vertical + ry * @sin(angle)));
            }
        } else if (tag.is("line", false)) {
            try self.add(pt(number(tag, "x1", 0), number(tag, "y1", 0)));
            try self.add(pt(number(tag, "x2", 0), number(tag, "y2", 0)));
        } else if (tag.is("polygon", false) or tag.is("polyline", false)) {
            var input = Numbers{ .rest = tag.get("points") orelse "" };
            while (input.skip()) try self.add(try input.point(pt(0, 0)));
            if (tag.is("polygon", false) and self.points.items.len > 0) try self.add(self.points.items[0]);
        }
    }
};

pub const Hit = struct { horizontal: i32, vertical: i32, offset: ?usize = null, end: ?usize = null };

pub fn spend(budget: *usize, cost: usize) !void {
    if (cost > budget.*) return error.SvgTooComplex;
    budget.* -= cost;
}

pub fn drawImage(pixels: *Surface, tag: Tag, style: Style, image: Surface, budget: *usize) !void {
    if (style.hidden or style.invisible or style.opacity == 0) return;
    const inverse = style.matrix.inverse() orelse return;
    var horizontal = number(tag, "x", 0);
    var vertical = number(tag, "y", 0);
    const image_width: f64 = @floatFromInt(image.width);
    const image_height: f64 = @floatFromInt(image.height);
    var width = number(tag, "width", image_width);
    var height = number(tag, "height", image_height);
    if (width <= 0 or height <= 0) return;
    const aspect = tag.get("preserveAspectRatio") orelse "xMidYMid meet";
    if (!eql(u8, aspect, "none")) {
        const scale = @min(width / image_width, height / image_height);
        horizontal += (width - image_width * scale) / 2;
        vertical += (height - image_height * scale) / 2;
        width = image_width * scale;
        height = image_height * scale;
    }
    const corners = [_]Point{ pt(horizontal, vertical), pt(horizontal + width, vertical), pt(horizontal, vertical + height), pt(horizontal + width, vertical + height) };
    const maximum_x: f64 = @floatFromInt(pixels.width);
    const maximum_y: f64 = @floatFromInt(pixels.height);
    var left = maximum_x;
    var top = maximum_y;
    var right: f64 = 0;
    var bottom: f64 = 0;
    for (corners) |corner| {
        const point = style.matrix.apply(corner);
        if (!std.math.isFinite(point.horizontal) or !std.math.isFinite(point.vertical)) return error.InvalidTransform;
        left = @min(left, point.horizontal);
        top = @min(top, point.vertical);
        right = @max(right, point.horizontal);
        bottom = @max(bottom, point.vertical);
    }
    const opacity: u8 = @intFromFloat(@round(style.opacity * 255));
    const first_x: usize = @intFromFloat(@floor(@max(0, left)));
    const first_y: usize = @intFromFloat(@floor(@max(0, top)));
    const end_x: usize = @intFromFloat(@ceil(@min(maximum_x, right)));
    const end_y: usize = @intFromFloat(@ceil(@min(maximum_y, bottom)));
    try spend(budget, (end_x - first_x) * (end_y - first_y));
    for (first_y..end_y) |row| for (first_x..end_x) |column| {
        const local = inverse.apply(pt(@as(f64, @floatFromInt(column)) + 0.5, @as(f64, @floatFromInt(row)) + 0.5));
        const source_x = (local.horizontal - horizontal) * image_width / width;
        const source_y = (local.vertical - vertical) * image_height / height;
        if (!(source_x >= 0 and source_x < image_width and source_y >= 0 and source_y < image_height)) continue;
        const x: i32 = @intCast(column);
        const y: i32 = @intCast(row);
        const source = image.get(@intFromFloat(source_x), @intFromFloat(source_y));
        try pixels.set(x, y, @import("blend.zig").composite(pixels.get(x, y), source, .normal, opacity));
    };
}

pub fn draw(pixels: *Surface, tag: Tag, style: Style, hit: ?*Hit, offset: usize, budget: *usize) !void {
    if (style.hidden or style.invisible or style.opacity == 0) return;
    var arena = std.heap.ArenaAllocator.init(pixels.allocator);
    defer arena.deinit();
    var path = Path{ .allocator = arena.allocator() };
    try path.shape(tag);
    const points = path.points.items;
    if (points.len < 2 or path.starts.items.len == 0) return;
    const sampler = if (style.gradient) |gradient| gradient.sampler(style.matrix, points) else null;
    var top: f64 = @floatFromInt(pixels.height);
    var bottom: f64 = 0;
    for (points) |*point| {
        point.* = style.matrix.apply(point.*);
        if (!(@abs(point.horizontal) < 1e6 and @abs(point.vertical) < 1e6)) return error.InvalidTransform;
        top = @min(top, point.vertical);
        bottom = @max(bottom, point.vertical);
    }
    try path.starts.append(path.allocator, points.len);
    const starts = path.starts.items;
    const fill = if (style.legacy) style.fill.? else style.scaledPaint(style.fill, style.fill_opacity);
    if ((sampler != null or fill.alpha > 0) and style.fill_opacity > 0 and points.len >= 3) {
        const opacity = if (style.legacy) byteValue(style.opacity * style.fill_opacity) else 255;
        const Crossing = struct { x: f64, direction: i32 };
        const crosses = try path.allocator.alloc(Crossing, points.len);
        var row: i32 = @intFromFloat(@max(0, @floor(top)));
        const limit: i32 = @intFromFloat(@min(@as(f64, @floatFromInt(pixels.height)), @ceil(bottom)));
        while (row < limit) : (row += 1) {
            try spend(budget, points.len);
            const scan = @as(f64, @floatFromInt(row)) + 0.5;
            var count: usize = 0;
            for (starts[0 .. starts.len - 1], starts[1..]) |first, end| {
                if (first == end) continue;
                var previous = points[end - 1];
                for (points[first..end]) |point| {
                    if ((point.vertical > scan) != (previous.vertical > scan)) {
                        crosses[count] = .{ .x = interpolate(previous, point, (scan - previous.vertical) / (point.vertical - previous.vertical)).horizontal, .direction = if (point.vertical > previous.vertical) 1 else -1 };
                        count += 1;
                    }
                    previous = point;
                }
            }
            std.mem.sort(Crossing, crosses[0..count], {}, struct {
                fn lessThan(_: void, first: Crossing, last: Crossing) bool {
                    return first.x < last.x;
                }
            }.lessThan);
            var winding: i32 = 0;
            for (0..count -| 1) |index| {
                winding += crosses[index].direction;
                if (if (style.even_odd) @rem(winding, 2) == 0 else winding == 0) continue;
                var column: i32 = @intFromFloat(@max(0, @ceil(crosses[index].x - 0.5)));
                const right: i32 = @min(@as(i32, @intCast(pixels.width)), @as(i32, @intFromFloat(@ceil(crosses[index + 1].x - 0.5))));
                if (column >= right) continue;
                try spend(budget, @intCast(right - column));
                if (hit) |target| {
                    if (row == target.vertical and column <= target.horizontal and target.horizontal < right) target.offset = offset;
                }
                while (column < right) : (column += 1) {
                    const ink = if (sampler) |source| style.scaledPaint(source.gradient.sample(source.inverse.apply(pt(@as(f64, @floatFromInt(column)) + 0.5, scan))), style.fill_opacity) else fill;
                    try pixels.set(column, row, @import("blend.zig").composite(pixels.get(column, row), ink, .normal, opacity));
                }
            }
        }
    }
    const stroke = if (style.legacy) style.stroke.? else style.scaledPaint(style.stroke, style.stroke_opacity);
    if (stroke.alpha != 0 and style.width > 0) {
        const diameter = style.width * @sqrt(style.matrix.xx * style.matrix.xx + style.matrix.yx * style.matrix.yx);
        if (!(diameter > 0 and diameter <= 32768)) return error.InvalidTransform;
        for (starts[0 .. starts.len - 1], starts[1..]) |first, end| {
            if (end - first < 2) continue;
            for (points[first .. end - 1], points[first + 1 .. end]) |left, right| {
                const cost = (diameter + 2 + @abs(left.horizontal - right.horizontal)) * (diameter + 2 + @abs(left.vertical - right.vertical));
                if (cost > 2e8) return error.SvgTooComplex;
                try spend(budget, @intFromFloat(cost));
            }
            try tools.stroke(pixels, points[first..end], .{ .color = stroke, .diameter = diameter, .opacity = if (style.legacy) byteValue(style.opacity) else 255 });
        }
    }
}
