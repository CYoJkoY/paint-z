const std = @import("std");

pub const min_window_width = 240;
pub const min_window_height = 400;

pub const Rect = struct {
    left: i32 = 0,
    top: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,

    pub fn right(self: Rect) i32 {
        return self.left + self.width;
    }

    pub fn bottom(self: Rect) i32 {
        return self.top + self.height;
    }

    pub fn contains(self: Rect, horizontal: i32, vertical: i32) bool {
        return horizontal >= self.left and horizontal < self.right() and vertical >= self.top and vertical < self.bottom();
    }

    pub fn overlaps(self: Rect, other: Rect) bool {
        return self.left < other.right() and other.left < self.right() and self.top < other.bottom() and other.top < self.bottom();
    }

    pub fn intersection(self: Rect, other: Rect) Rect {
        const left = @max(self.left, other.left);
        const top = @max(self.top, other.top);
        return .{ .left = left, .top = top, .width = @max(0, @min(self.right(), other.right()) - left), .height = @max(0, @min(self.bottom(), other.bottom()) - top) };
    }

    pub fn inset(self: Rect, padding: i32) Rect {
        return .{ .left = self.left + padding, .top = self.top + padding, .width = @max(0, self.width - 2 * padding), .height = @max(0, self.height - 2 * padding) };
    }

    pub fn shift(self: Rect, horizontal: i32, vertical: i32) Rect {
        return .{ .left = self.left + horizontal, .top = self.top + vertical, .width = self.width, .height = self.height };
    }
};

pub const color = struct {
    pub const backdrop: u32 = 0x1b1e1d;
    pub const rail: u32 = 0x222624;
    pub const surface: u32 = 0x292f2c;
    pub const hover: u32 = 0x363e39;
    pub const outline: u32 = 0x49534d;
    pub const divider: u32 = 0x373f3a;
    pub const shadow: u32 = 0x131615;
    pub const text: u32 = 0xf1f2eb;
    pub const muted: u32 = 0xb6c0b7;
    pub const accent: u32 = 0xd6e9a6;
    pub const warning: u32 = 0xffbe9c;
    pub const active: u32 = 0x414e34;
    pub const active_outline: u32 = 0x819761;
};

pub fn number(value: i32) f32 {
    return @floatFromInt(value);
}

pub fn coverage(distance: f32) f32 {
    return std.math.clamp(0.5 - distance, 0, 1);
}

pub fn mix(background: u32, foreground: u32, amount: f32) u32 {
    if (amount <= 0) return background;
    if (amount >= 1) return foreground;
    const weight: u32 = @intFromFloat(@round(amount * 256));
    const red_blue = ((background & 0xff00ff) * (256 - weight) + (foreground & 0xff00ff) * weight + 0x800080) >> 8;
    const green = ((background & 0x00ff00) * (256 - weight) + (foreground & 0x00ff00) * weight + 0x008000) >> 8;
    return (red_blue & 0xff00ff) | (green & 0x00ff00);
}

pub const Paint = struct {
    rgb: u32,
    alpha: f32 = 1,
};

pub fn raster(pixels: anytype, bounds: Rect, painter: anytype) void {
    var vertical = bounds.top;
    while (vertical < bounds.bottom()) : (vertical += 1) {
        var horizontal = bounds.left;
        while (horizontal < bounds.right()) : (horizontal += 1) {
            const sample = painter.sample(number(horizontal) + 0.5, number(vertical) + 0.5);
            if (sample.alpha <= 0) continue;
            const rgb = if (sample.alpha >= 1) sample.rgb else mix(pixels.get(horizontal, vertical), sample.rgb, sample.alpha);
            pixels.put(horizontal, vertical, rgb);
        }
    }
}

const Rounded = struct {
    bounds: Rect,
    radius: f32,
    surface: u32,
    outline: u32,

    fn sample(self: Rounded, horizontal: f32, vertical: f32) Paint {
        const dx = @abs(horizontal - number(self.bounds.left) - number(self.bounds.width) / 2) - (number(self.bounds.width) / 2 - self.radius);
        const dy = @abs(vertical - number(self.bounds.top) - number(self.bounds.height) / 2) - (number(self.bounds.height) / 2 - self.radius);
        const outside_x = @max(dx, 0);
        const outside_y = @max(dy, 0);
        const distance = @sqrt(outside_x * outside_x + outside_y * outside_y) + @min(@max(dx, dy), 0) - self.radius;
        return .{ .rgb = mix(self.outline, self.surface, coverage(distance + 1)), .alpha = coverage(distance) };
    }
};

pub fn rounded(canvas: anytype, bounds: Rect, radius: i32, rgb: u32) void {
    if (bounds.width <= 0 or bounds.height <= 0) return;
    const corner = @max(0, @min(radius, @divTrunc(@min(bounds.width, bounds.height), 2)));
    const paint: Rounded = .{ .bounds = bounds, .radius = number(corner), .surface = rgb, .outline = rgb };
    canvas.fill(bounds.left, bounds.top + corner, bounds.width, bounds.height - 2 * corner, rgb);
    if (corner == 0) return;
    canvas.fill(bounds.left + corner, bounds.top, bounds.width - 2 * corner, corner, rgb);
    canvas.fill(bounds.left + corner, bounds.bottom() - corner, bounds.width - 2 * corner, corner, rgb);
    for ([_]i32{ bounds.top, bounds.bottom() - corner }) |top| {
        for ([_]i32{ bounds.left, bounds.right() - corner }) |left| {
            canvas.raster(Rect{ .left = left, .top = top, .width = corner, .height = corner }, paint);
        }
    }
}

pub fn card(canvas: anytype, bounds: Rect, radius: i32, surface: u32, outline: u32) void {
    if (bounds.width <= 0 or bounds.height <= 0) return;
    canvas.raster(bounds, Rounded{ .bounds = bounds, .radius = number(@max(0, @min(radius, @divTrunc(@min(bounds.width, bounds.height), 2)))), .surface = surface, .outline = outline });
}

pub fn fitted(canvas: anytype, left: i32, baseline: i32, width: i32, value: []const u8, rgb: u32) void {
    var buffer: [512]u8 = undefined;
    const text = fitText(canvas, &buffer, width, value);
    if (text.len != 0) canvas.text(left, baseline, text, rgb);
}

pub fn centerText(canvas: anytype, bounds: Rect, value: []const u8, rgb: u32) void {
    var buffer: [512]u8 = undefined;
    const text = fitText(canvas, &buffer, bounds.width, value);
    if (text.len != 0) canvas.text(bounds.left + @divTrunc(bounds.width - canvas.textWidth(text), 2), textBaseline(canvas, bounds), text, rgb);
}

pub fn centerWrapped(canvas: anytype, bounds: Rect, line_height: i32, value: []const u8, rgb: u32) void {
    var remaining = value;
    var height: i32 = 0;
    while (remaining.len != 0 and height + line_height <= bounds.height) : (height += line_height) {
        _ = wrapLine(canvas, bounds.width, &remaining);
    }
    var line = bounds;
    line.top += @divTrunc(bounds.height - height, 2);
    line.height = line_height;
    remaining = value;
    while (height > 0) : (height -= line_height) {
        centerText(canvas, line, wrapLine(canvas, line.width, &remaining), rgb);
        line.top += line_height;
    }
}

pub fn textBaseline(canvas: anytype, bounds: Rect) i32 {
    return bounds.top + @divTrunc(bounds.height, 2) + canvas.baselineOffset();
}

pub fn fitText(canvas: anytype, buffer: []u8, width: i32, value: []const u8) []const u8 {
    if (width <= 0 or value.len == 0) return "";
    if (canvas.textWidth(value) <= width) return value;
    const suffix = "...";
    const available = width - canvas.textWidth(suffix);
    if (available < 0 or buffer.len < suffix.len) return "";
    const limit = utf8Boundary(value, @min(value.len, buffer.len - suffix.len));
    const end = fittingPrefix(canvas, available, value[0..limit]);
    const text = std.fmt.bufPrint(buffer, "{s}{s}", .{ value[0..end], suffix }) catch return "";
    return if (canvas.textWidth(text) <= width) text else suffix;
}

pub fn trailingText(canvas: anytype, width: i32, value: []const u8) []const u8 {
    if (width <= 0) return "";
    var low: usize = 0;
    var high = value.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (canvas.textWidth(value[utf8Boundary(value, middle)..]) <= width) high = middle else low = middle + 1;
    }
    return value[utf8Boundary(value, low)..];
}

fn utf8Boundary(value: []const u8, index: usize) usize {
    var end = index;
    while (end > 0 and end < value.len and value[end] & 0xc0 == 0x80) end -= 1;
    return end;
}

fn fittingPrefix(canvas: anytype, width: i32, value: []const u8) usize {
    var low: usize = 0;
    var high = value.len;
    while (low < high) {
        const middle = low + (high - low + 1) / 2;
        const end = utf8Boundary(value, middle);
        if (canvas.textWidth(value[0..end]) <= width) low = middle else high = middle - 1;
    }
    return utf8Boundary(value, low);
}

pub fn wrapLine(canvas: anytype, width: i32, remaining: *[]const u8) []const u8 {
    const value = remaining.*;
    const paragraph = value[0 .. std.mem.indexOfScalar(u8, value, '\n') orelse value.len];
    const full_line = std.mem.trimEnd(u8, paragraph, " \t\r");
    if (canvas.textWidth(full_line) <= width) {
        remaining.* = value[@min(paragraph.len + 1, value.len)..];
        return full_line;
    }
    var end = fittingPrefix(canvas, width, full_line);
    if (std.mem.lastIndexOf(u8, full_line[0..end], "  ")) |gap| {
        if (gap > 0) end = gap;
    } else if (end < full_line.len and full_line[end] != ' ') {
        if (std.mem.lastIndexOfScalar(u8, full_line[0..end], ' ')) |space| {
            if (space > 0) end = space;
        }
    }
    if (end == 0) end = @min(full_line.len, std.unicode.utf8ByteSequenceLength(full_line[0]) catch 1);
    remaining.* = std.mem.trimStart(u8, value[end..], " \t");
    return full_line[0..end];
}

const TestText = struct {
    left: i32 = 0,
    baseline: i32 = 0,
    width: i32 = 0,

    pub fn textWidth(_: *const TestText, value: []const u8) i32 {
        const count = std.unicode.utf8CountCodepoints(value) catch unreachable;
        return @as(i32, @intCast(count)) * 10;
    }

    pub fn baselineOffset(_: *const TestText) i32 {
        return 4;
    }

    pub fn text(self: *TestText, left: i32, baseline: i32, value: []const u8, _: u32) void {
        self.left = left;
        self.baseline = baseline;
        self.width = self.textWidth(value);
    }
};

test "centered labels measure the displayed string after UTF-8 fitting" {
    var canvas: TestText = .{};
    const bounds: Rect = .{ .left = 12, .top = 10, .width = 44, .height = 26 };
    centerText(&canvas, bounds, "文档路径文本", color.text);
    try std.testing.expectEqual(@as(i32, 40), canvas.width);
    try std.testing.expectEqual(@as(i32, 14), canvas.left);
    try std.testing.expectEqual(@as(i32, 27), canvas.baseline);
    try std.testing.expectEqualStrings("画.png", trailingText(&canvas, 50, "C:/文档/画.png"));
}

test "dialog lines prefer word boundaries, preserve CSV newlines and wrap CJK" {
    const canvas: TestText = .{};
    var remaining: []const u8 = "Open a file\r\n绘画文件打开";
    try std.testing.expectEqualStrings("Open a", wrapLine(&canvas, 60, &remaining));
    try std.testing.expectEqualStrings("file", wrapLine(&canvas, 60, &remaining));
    try std.testing.expectEqualStrings("绘画文", wrapLine(&canvas, 30, &remaining));
    try std.testing.expectEqualStrings("件打开", wrapLine(&canvas, 30, &remaining));
    try std.testing.expectEqualStrings("", remaining);
}
