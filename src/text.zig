const std = @import("std");
const Color = @import("color.zig").Color;
const Surface = @import("surface.zig").Surface;

pub const FontFamily = enum { sans_serif, serif, monospace };
pub const Alignment = enum { left, center, right };

pub const Text = struct {
    content: []u8,
    horizontal: i32,
    vertical: i32,
    size: u16,
    color: Color,
    font_family: FontFamily = .sans_serif,
    bold: bool = false,
    italic: bool = false,
    alignment: Alignment = .left,

    pub fn init(allocator: std.mem.Allocator, content: []const u8, horizontal: i32, vertical: i32, size: u16, color: Color) !Text {
        return initStyled(allocator, content, horizontal, vertical, size, color, .{});
    }

    pub fn initStyled(allocator: std.mem.Allocator, content: []const u8, horizontal: i32, vertical: i32, size: u16, color: Color, style: Style) !Text {
        if (content.len > 65536 or !std.unicode.utf8ValidateSlice(content) or size == 0 or size > 4096 or @abs(@as(i64, horizontal)) > 1000000 or @abs(@as(i64, vertical)) > 1000000) return error.InvalidText;
        return .{ .content = try allocator.dupe(u8, content), .horizontal = horizontal, .vertical = vertical, .size = size, .color = color, .font_family = style.font_family, .bold = style.bold, .italic = style.italic, .alignment = style.alignment };
    }

    pub fn clone(self: Text, allocator: std.mem.Allocator) !Text {
        return initStyled(allocator, self.content, self.horizontal, self.vertical, self.size, self.color, .{ .font_family = self.font_family, .bold = self.bold, .italic = self.italic, .alignment = self.alignment });
    }

    pub fn deinit(self: *Text, allocator: std.mem.Allocator) void {
        allocator.free(self.content);
    }

    pub fn render(self: Text, allocator: std.mem.Allocator, width: u32, height: u32) !Surface {
        var result = try Surface.init(allocator, width, height);
        errdefer result.deinit();
        const unit: i32 = @max(1, @divTrunc(@as(i32, self.size), 7));
        var vertical = self.vertical;
        var line_start: usize = 0;
        var cursor: usize = 0;
        while (cursor <= self.content.len) : (cursor += 1) {
            if (cursor != self.content.len and self.content[cursor] != '\n') continue;
            const line = self.content[line_start..cursor];
            const line_width: i32 = @as(i32, @intCast(line.len)) * unit * 6;
            var horizontal = self.horizontal;
            if (self.alignment == .center) horizontal -= @divTrunc(line_width, 2) else if (self.alignment == .right) horizontal -= line_width;
            for (line) |character| {
                if (character < 32 or character > 126) return error.UnsupportedFontCharacter;
                const glyph = glyphs(character);
                for (0..7) |row| for (0..5) |column| {
                    if (glyph[row] & (@as(u5, 16) >> @intCast(column)) == 0) continue;
                    const italic_offset: i32 = if (self.italic) @intCast((6 - row) / 3) else 0;
                    var offset_vertical: i32 = 0;
                    while (offset_vertical < unit) : (offset_vertical += 1) {
                        var offset_horizontal: i32 = 0;
                        while (offset_horizontal < unit) : (offset_horizontal += 1) {
                            const x = horizontal + @as(i32, @intCast(column)) * unit + offset_horizontal + italic_offset;
                            const y = vertical + @as(i32, @intCast(row)) * unit + offset_vertical;
                            try result.set(x, y, self.color);
                            if (self.bold) try result.set(x + unit, y, self.color);
                        }
                    }
                };
                horizontal += unit * 6;
            }
            vertical += unit * 9;
            line_start = cursor + 1;
        }
        return result;
    }
};

pub const Style = struct {
    font_family: FontFamily = .sans_serif,
    bold: bool = false,
    italic: bool = false,
    alignment: Alignment = .left,
};

fn glyphs(character: u8) [7]u5 {
    return switch (std.ascii.toUpper(character)) {
        'A' => .{ 14, 17, 17, 31, 17, 17, 17 },
        'B' => .{ 30, 17, 17, 30, 17, 17, 30 },
        'C' => .{ 14, 17, 16, 16, 16, 17, 14 },
        'D' => .{ 30, 17, 17, 17, 17, 17, 30 },
        'E' => .{ 31, 16, 16, 30, 16, 16, 31 },
        'F' => .{ 31, 16, 16, 30, 16, 16, 16 },
        'G' => .{ 14, 17, 16, 23, 17, 17, 15 },
        'H' => .{ 17, 17, 17, 31, 17, 17, 17 },
        'I' => .{ 14, 4, 4, 4, 4, 4, 14 },
        'J' => .{ 7, 2, 2, 2, 18, 18, 12 },
        'K' => .{ 17, 18, 20, 24, 20, 18, 17 },
        'L' => .{ 16, 16, 16, 16, 16, 16, 31 },
        'M' => .{ 17, 27, 21, 21, 17, 17, 17 },
        'N' => .{ 17, 25, 21, 19, 17, 17, 17 },
        'O' => .{ 14, 17, 17, 17, 17, 17, 14 },
        'P' => .{ 30, 17, 17, 30, 16, 16, 16 },
        'Q' => .{ 14, 17, 17, 17, 21, 18, 13 },
        'R' => .{ 30, 17, 17, 30, 20, 18, 17 },
        'S' => .{ 15, 16, 16, 14, 1, 1, 30 },
        'T' => .{ 31, 4, 4, 4, 4, 4, 4 },
        'U' => .{ 17, 17, 17, 17, 17, 17, 14 },
        'V' => .{ 17, 17, 17, 17, 17, 10, 4 },
        'W' => .{ 17, 17, 17, 21, 21, 21, 10 },
        'X' => .{ 17, 17, 10, 4, 10, 17, 17 },
        'Y' => .{ 17, 17, 10, 4, 4, 4, 4 },
        'Z' => .{ 31, 1, 2, 4, 8, 16, 31 },
        '0' => .{ 14, 17, 19, 21, 25, 17, 14 },
        '1' => .{ 4, 12, 4, 4, 4, 4, 14 },
        '2' => .{ 14, 17, 1, 2, 4, 8, 31 },
        '3' => .{ 30, 1, 1, 14, 1, 1, 30 },
        '4' => .{ 2, 6, 10, 18, 31, 2, 2 },
        '5' => .{ 31, 16, 16, 30, 1, 1, 30 },
        '6' => .{ 14, 16, 16, 30, 17, 17, 14 },
        '7' => .{ 31, 1, 2, 4, 8, 8, 8 },
        '8' => .{ 14, 17, 17, 14, 17, 17, 14 },
        '9' => .{ 14, 17, 17, 15, 1, 1, 14 },
        ' ' => .{ 0, 0, 0, 0, 0, 0, 0 },
        '.' => .{ 0, 0, 0, 0, 0, 6, 6 },
        ',' => .{ 0, 0, 0, 0, 6, 6, 4 },
        '!' => .{ 4, 4, 4, 4, 4, 0, 4 },
        '?' => .{ 14, 17, 1, 2, 4, 0, 4 },
        '-' => .{ 0, 0, 0, 31, 0, 0, 0 },
        '+' => .{ 0, 4, 4, 31, 4, 4, 0 },
        ':' => .{ 0, 6, 6, 0, 6, 6, 0 },
        '/' => .{ 1, 1, 2, 4, 8, 16, 16 },
        else => .{ 31, 17, 1, 2, 4, 0, 4 },
    };
}

test "portable editable text rasterization clips and rejects missing font coverage" {
    var text = try Text.init(std.testing.allocator, "A\nB", -1, 0, 7, .white);
    defer text.deinit(std.testing.allocator);
    var image = try text.render(std.testing.allocator, 10, 20);
    defer image.deinit();
    try std.testing.expect(image.get(0, 0).eql(.white));
    var unicode = try Text.init(std.testing.allocator, "绘画", 0, 0, 14, .black);
    defer unicode.deinit(std.testing.allocator);
    try std.testing.expectError(error.UnsupportedFontCharacter, unicode.render(std.testing.allocator, 10, 10));
}

test "portable text aligns every line independently" {
    var text = try Text.initStyled(std.testing.allocator, "A\nA", 20, 0, 7, .white, .{ .alignment = .right });
    defer text.deinit(std.testing.allocator);
    var image = try text.render(std.testing.allocator, 32, 20);
    defer image.deinit();
    for ([_]u32{ 0, 9 }) |top| {
        var leftmost: ?u32 = null;
        for (top..top + 7) |y| for (0..32) |x| {
            if (!image.get(@intCast(x), @intCast(y)).eql(.white)) continue;
            if (leftmost == null or x < leftmost.?) leftmost = @intCast(x);
        };
        try std.testing.expectEqual(@as(?u32, 14), leftmost);
    }
}
