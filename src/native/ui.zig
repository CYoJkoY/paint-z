const std = @import("std");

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
    pub const active: u32 = 0x414e34;
    pub const active_outline: u32 = 0x819761;
};

pub fn rounded(canvas: anytype, bounds: Rect, radius: i32, rgb: u32) void {
    if (bounds.width <= 0 or bounds.height <= 0) return;
    const corner = @min(radius, @divTrunc(@min(bounds.width, bounds.height), 2));
    var row: i32 = 0;
    var inset = corner;
    while (row < corner) : (row += 1) {
        const vertical = 2 * (corner - row) - 1;
        while (inset > 0) {
            const horizontal = 2 * (corner - inset) + 1;
            if (horizontal * horizontal + vertical * vertical > 4 * corner * corner) break;
            inset -= 1;
        }
        canvas.fill(bounds.left + inset, bounds.top + row, bounds.width - 2 * inset, 1, rgb);
        canvas.fill(bounds.left + inset, bounds.bottom() - 1 - row, bounds.width - 2 * inset, 1, rgb);
    }
    if (bounds.height > 2 * corner) canvas.fill(bounds.left, bounds.top + corner, bounds.width, bounds.height - 2 * corner, rgb);
}

pub fn card(canvas: anytype, bounds: Rect, radius: i32, surface: u32, outline: u32) void {
    rounded(canvas, bounds, radius, outline);
    rounded(canvas, bounds.inset(1), radius - 1, surface);
}

pub fn fitted(canvas: anytype, left: i32, baseline: i32, width: i32, value: []const u8, rgb: u32) void {
    if (width <= 0 or value.len == 0) return;
    if (canvas.textWidth(value) <= width) {
        canvas.text(left, baseline, value, rgb);
        return;
    }
    const suffix = "...";
    const available = width - canvas.textWidth(suffix);
    if (available <= 0) return;
    var end = value.len;
    var low: usize = 0;
    var high = value.len;
    while (low < high) {
        const middle = low + (high - low + 1) / 2;
        end = middle;
        while (end > 0 and end < value.len and value[end] & 0xc0 == 0x80) end -= 1;
        if (canvas.textWidth(value[0..end]) <= available) low = middle else high = middle - 1;
    }
    end = low;
    while (end > 0 and end < value.len and value[end] & 0xc0 == 0x80) end -= 1;
    var buffer: [512]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{s}{s}", .{ value[0..end], suffix }) catch return;
    canvas.text(left, baseline, text, rgb);
}
