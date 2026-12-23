const std = @import("std");

pub const Icon = enum { brush, eraser, line, rectangle, ellipse, fill, undo, colors };
const sprite = @embedFile("wheel.svg");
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

fn segments(comptime icon: Icon) IconPath {
    @setEvalBranchQuota(12000);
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
                result[count] = .{ .start = previous, .end = next };
                count += 1;
                previous = next;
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
    for (path.segments[0..path.count]) |segment| canvas.line(
        left + @divTrunc(segment.start.horizontal * size + 12, 24),
        top + @divTrunc(segment.start.vertical * size + 12, 24),
        left + @divTrunc(segment.end.horizontal * size + 12, 24),
        top + @divTrunc(segment.end.vertical * size + 12, 24),
        color,
    );
}
