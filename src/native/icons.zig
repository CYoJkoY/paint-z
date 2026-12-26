const std = @import("std");
const ui = @import("ui.zig");

pub const Icon = enum {
    brush,
    eraser,
    line,
    rectangle,
    ellipse,
    fill,
    undo,
    redo,
    colors,
    tools,
    layers,
    add_layer,
    history,
    document,
    new_document,
    open,
    save,
    studio,
    immersive,
    pin,
    unpin,
    close,
    minus,
    plus,
    previous,
    next,
    check,
    warning,
    unsaved,
    pencil,
    tip_round,
    tip_soft,
    tip_flat,
    path_curve,
    path_stable,
    timeline,
    play,
    pause,
    onion,
    duplicate,
    trash,
    duration,
    export_gif,
    export_mp4,
    settings,
    merge_up,
    merge_down,
    split,
    eye,
    eye_off,
    market,
    wand,
    eyedropper,
    deselect,
    tone,
    auto_light,
    save_as,
};
const sprite = @embedFile("icons.svg");
const Point = struct { horizontal: i32, vertical: i32 };
const Segment = struct { start: Point, end: Point };
const path_capacity = 64;
const IconPath = struct { segments: [path_capacity]Segment, count: usize };

fn parseCoordinate(text: []const u8) i32 {
    var value: i32 = 0;
    for (text) |digit| {
        if (digit < '0' or digit > '9') @compileError("Invalid icon coordinate");
        value = value * 10 + @as(i32, digit - '0');
    }
    return value;
}

fn readPoint(tokens: anytype) Point {
    return .{
        .horizontal = parseCoordinate(tokens.next() orelse unreachable),
        .vertical = parseCoordinate(tokens.next() orelse unreachable),
    };
}

fn cubicCoordinate(start: i32, first: i32, second: i32, end: i32, step: i32) i32 {
    const remaining = 8 - step;
    const fixed = start * remaining * remaining * remaining +
        3 * first * step * remaining * remaining +
        3 * second * step * step * remaining + end * step * step * step;
    return @divTrunc(fixed, 8);
}

fn fixedPoint(point: Point) Point {
    return .{ .horizontal = point.horizontal * 64, .vertical = point.vertical * 64 };
}

fn segments(comptime icon: Icon) IconPath {
    @setEvalBranchQuota(100000);
    const marker = "id=\"" ++ @tagName(icon) ++ "\"";
    const id_start = std.mem.find(u8, sprite, marker) orelse @compileError("Missing icon " ++ @tagName(icon));
    const path_marker = " d=\"";
    const path_start = id_start + (std.mem.find(u8, sprite[id_start..], path_marker) orelse unreachable) + path_marker.len;
    const path_end = path_start + (std.mem.findScalar(u8, sprite[path_start..], '"') orelse unreachable);
    var tokens = std.mem.tokenizeScalar(u8, sprite[path_start..path_end], ' ');
    var result: [path_capacity]Segment = undefined;
    var count: usize = 0;
    var origin: Point = undefined;
    var previous: Point = undefined;
    while (tokens.next()) |command| {
        switch (command[0]) {
            'M' => {
                origin = readPoint(&tokens);
                previous = origin;
            },
            'L', 'Z' => {
                const next = if (command[0] == 'Z') origin else readPoint(&tokens);
                result[count] = .{ .start = fixedPoint(previous), .end = fixedPoint(next) };
                count += 1;
                previous = next;
            },
            'C' => {
                const first = readPoint(&tokens);
                const second = readPoint(&tokens);
                const end = readPoint(&tokens);
                var start = fixedPoint(previous);
                for (1..9) |index| {
                    const step: i32 = @intCast(index);
                    const next: Point = .{
                        .horizontal = cubicCoordinate(previous.horizontal, first.horizontal, second.horizontal, end.horizontal, step),
                        .vertical = cubicCoordinate(previous.vertical, first.vertical, second.vertical, end.vertical, step),
                    };
                    result[count] = .{ .start = start, .end = next };
                    count += 1;
                    start = next;
                }
                previous = end;
            },
            else => @compileError("Unsupported icon path command"),
        }
    }
    return .{ .segments = result, .count = count };
}

const Stroke = struct {
    start_x: f32,
    start_y: f32,
    dx: f32,
    dy: f32,
    inverse_length_squared: f32,

    fn distanceSquared(self: Stroke, x_coord: f32, y_coord: f32) f32 {
        const relative_x = x_coord - self.start_x;
        const relative_y = y_coord - self.start_y;
        const fraction = std.math.clamp((relative_x * self.dx + relative_y * self.dy) * self.inverse_length_squared, 0, 1);
        const offset_x = relative_x - fraction * self.dx;
        const offset_y = relative_y - fraction * self.dy;
        return offset_x * offset_x + offset_y * offset_y;
    }
};

const IconPaint = struct {
    strokes: []const Stroke,
    rgb: u32,
    radius: f32,

    pub fn sample(self: IconPaint, horizontal: f32, vertical: f32) ui.Paint {
        const limit = self.radius + 0.5;
        var distance = limit * limit;
        for (self.strokes) |stroke| {
            if (horizontal < stroke.start_x + @min(0, stroke.dx) - limit or horizontal > stroke.start_x + @max(0, stroke.dx) + limit or
                vertical < stroke.start_y + @min(0, stroke.dy) - limit or vertical > stroke.start_y + @max(0, stroke.dy) + limit) continue;
            distance = @min(distance, stroke.distanceSquared(horizontal, vertical));
        }
        return .{ .rgb = self.rgb, .alpha = ui.coverage(@sqrt(distance) - self.radius) };
    }
};

pub fn draw(canvas: anytype, icon: Icon, left: i32, top: i32, size: i32, color: u32) void {
    const path = switch (icon) {
        inline else => |value| comptime segments(value),
    };
    const scale = ui.number(size) / (24 * 64);
    var strokes: [path_capacity]Stroke = undefined;
    for (path.segments[0..path.count], strokes[0..path.count]) |segment, *stroke| {
        const dx = ui.number(segment.end.horizontal - segment.start.horizontal) * scale;
        const dy = ui.number(segment.end.vertical - segment.start.vertical) * scale;
        const length = dx * dx + dy * dy;
        stroke.* = .{ .start_x = ui.number(left) + ui.number(segment.start.horizontal) * scale, .start_y = ui.number(top) + ui.number(segment.start.vertical) * scale, .dx = dx, .dy = dy, .inverse_length_squared = if (length > 0) 1 / length else 0 };
    }
    canvas.raster(ui.Rect{ .left = left, .top = top, .width = size, .height = size }, IconPaint{ .strokes = strokes[0..path.count], .rgb = color, .radius = @max(0.55, ui.number(size) * (0.75 / 24.0)) });
}

test "SVG cubic paths arrive at their endpoint within the icon grid" {
    const ellipse = comptime segments(.ellipse);
    try std.testing.expectEqual(@as(usize, 33), ellipse.count);
    try std.testing.expectEqual(ellipse.segments[0].start, ellipse.segments[ellipse.count - 2].end);
}

test "every interface icon has drawable geometry inside its SVG grid" {
    inline for (comptime std.meta.tags(Icon)) |icon| {
        const path = comptime segments(icon);
        try std.testing.expect(path.count > 0);
        var drawable = false;
        for (path.segments[0..path.count]) |segment| {
            for ([_]Point{ segment.start, segment.end }) |point| {
                try std.testing.expect(point.horizontal >= 0 and point.horizontal <= 24 * 64);
                try std.testing.expect(point.vertical >= 0 and point.vertical <= 24 * 64);
            }
            drawable = drawable or !std.meta.eql(segment.start, segment.end);
        }
        try std.testing.expect(drawable);
    }
}
