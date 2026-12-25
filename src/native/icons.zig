const std = @import("std");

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
};
const sprite = @embedFile("icons.svg");
const Point = struct { horizontal: i32, vertical: i32 };
const Segment = struct { start: Point, end: Point };
const IconPath = struct { segments: [64]Segment, count: usize };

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
    @setEvalBranchQuota(50000);
    const marker = "id=\"" ++ @tagName(icon) ++ "\"";
    const id_start = std.mem.find(u8, sprite, marker) orelse @compileError("Missing icon " ++ @tagName(icon));
    const path_marker = " d=\"";
    const path_start = id_start + (std.mem.find(u8, sprite[id_start..], path_marker) orelse unreachable) + path_marker.len;
    const path_end = path_start + (std.mem.findScalar(u8, sprite[path_start..], '"') orelse unreachable);
    var tokens = std.mem.tokenizeScalar(u8, sprite[path_start..path_end], ' ');
    var result: [64]Segment = undefined;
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

pub fn draw(canvas: anytype, icon: Icon, left: i32, top: i32, size: i32, color: u32) void {
    const path = switch (icon) {
        inline else => |value| comptime segments(value),
    };
    const units = 24 * 64;
    for (path.segments[0..path.count]) |segment| {
        const start_x = @divTrunc(segment.start.horizontal * size + units / 2, units);
        const start_y = @divTrunc(segment.start.vertical * size + units / 2, units);
        const end_x = @divTrunc(segment.end.horizontal * size + units / 2, units);
        const end_y = @divTrunc(segment.end.vertical * size + units / 2, units);
        if (start_x != end_x or start_y != end_y) canvas.line(left + start_x, top + start_y, left + end_x, top + end_y, color);
    }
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
