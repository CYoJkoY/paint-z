const std = @import("std");
const ui = @import("ui.zig");
const number = ui.number;

pub const Hsv = struct {
    hue: f32 = 0,
    saturation: f32 = 0,
    value: f32 = 1,

    pub fn fromColor(rgba: u32, previous: Hsv) Hsv {
        const red = number(@intCast((rgba >> 24) & 255)) / 255;
        const green = number(@intCast((rgba >> 16) & 255)) / 255;
        const blue = number(@intCast((rgba >> 8) & 255)) / 255;
        const high = @max(red, green, blue);
        const span = high - @min(red, green, blue);
        var result = previous;
        result.value = high;
        if (high == 0) return result;
        result.saturation = span / high;
        if (span == 0) return result;
        const hue = if (high == red) (green - blue) / span else if (high == green) 2 + (blue - red) / span else 4 + (red - green) / span;
        result.hue = @mod(hue / 6, 1);
        return result;
    }

    pub fn rgb(self: Hsv) u32 {
        const hue = @mod(self.hue, 1) * 6;
        const chroma = self.value * self.saturation;
        const intermediate = chroma * (1 - @abs(@mod(hue, 2) - 1));
        const base = self.value - chroma;
        const components: [3]f32 = switch (@as(u3, @intFromFloat(hue))) {
            0 => .{ chroma, intermediate, 0 },
            1 => .{ intermediate, chroma, 0 },
            2 => .{ 0, chroma, intermediate },
            3 => .{ 0, intermediate, chroma },
            4 => .{ intermediate, 0, chroma },
            else => .{ chroma, 0, intermediate },
        };
        var result: u32 = 0;
        for (components) |component| result = (result << 8) | @as(u32, @intFromFloat(@round((component + base) * 255)));
        return result;
    }
};

pub fn parseHex(input: []const u8) ?u32 {
    const value = if (input.len > 0 and input[0] == '#') input[1..] else input;
    if (value.len != 6 and value.len != 8) return null;
    var rgba: u32 = 0;
    for (value) |digit| rgba = rgba << 4 | (std.fmt.charToDigit(digit, 16) catch return null);
    return if (value.len == 6) rgba << 8 | 255 else rgba;
}

pub const Disc = struct {
    bounds: ui.Rect,

    fn radius(self: Disc) f32 {
        return number(self.bounds.width) / 2;
    }

    pub fn contains(self: Disc, horizontal: i32, vertical: i32) bool {
        const dx = number(horizontal - self.bounds.left) + 0.5 - self.radius();
        const dy = number(vertical - self.bounds.top) + 0.5 - self.radius();
        return dx * dx + dy * dy <= self.radius() * self.radius();
    }

    pub fn pick(self: Disc, hsv: Hsv, horizontal: f32, vertical: f32) Hsv {
        const dx = horizontal - (number(self.bounds.left) + self.radius());
        const dy = vertical - (number(self.bounds.top) + self.radius());
        const distance = @sqrt(dx * dx + dy * dy);
        return .{
            .hue = if (distance < 0.01) hsv.hue else @mod(std.math.atan2(dy, dx) / (2 * std.math.pi), 1),
            .saturation = @min(1, distance / self.radius()),
            .value = hsv.value,
        };
    }

    pub fn sample(self: Disc, horizontal: f32, vertical: f32) ui.Paint {
        const dx = horizontal - (number(self.bounds.left) + self.radius());
        const dy = vertical - (number(self.bounds.top) + self.radius());
        const distance = @sqrt(dx * dx + dy * dy) - self.radius();
        const alpha = ui.coverage(distance);
        if (alpha == 0) return .{ .rgb = 0, .alpha = 0 };
        return .{ .rgb = ui.mix(ui.color.outline, self.pick(.{}, horizontal, vertical).rgb(), ui.coverage(distance + 1)), .alpha = alpha };
    }

    pub fn marker(self: Disc, hsv: Hsv) ui.Rect {
        const angle = hsv.hue * (2 * std.math.pi);
        const radius_px = self.radius() * hsv.saturation;
        const horizontal: i32 = @intFromFloat(@round(self.radius() + @cos(angle) * radius_px));
        const vertical: i32 = @intFromFloat(@round(self.radius() + @sin(angle) * radius_px));
        return .{ .left = self.bounds.left + horizontal - 5, .top = self.bounds.top + vertical - 5, .width = 10, .height = 10 };
    }
};

pub const Mode = enum { rgb, hsv };

pub const Channel = enum {
    red,
    green,
    blue,
    alpha,
    hue,
    saturation,
    brightness,

    pub fn list(mode: Mode) [4]Channel {
        return if (mode == .rgb) .{ .red, .green, .blue, .alpha } else .{ .hue, .saturation, .brightness, .alpha };
    }

    pub fn limit(self: Channel) u32 {
        return switch (self) {
            .hue => 360,
            .saturation, .brightness => 100,
            else => 255,
        };
    }

    fn shift(self: Channel) u5 {
        return switch (self) {
            .red => 24,
            .green => 16,
            .blue => 8,
            .alpha => 0,
            else => unreachable,
        };
    }

    pub fn read(self: Channel, rgba: u32, hsv: Hsv) u32 {
        const fraction = switch (self) {
            .hue => hsv.hue,
            .saturation => hsv.saturation,
            .brightness => hsv.value,
            else => return (rgba >> self.shift()) & 255,
        };
        return @intFromFloat(@round(fraction * number(@intCast(self.limit()))));
    }

    pub fn write(self: Channel, rgba: *u32, hsv: *Hsv, value: u32) void {
        if (value > self.limit()) return;
        const fraction = number(@intCast(value)) / number(@intCast(self.limit()));
        switch (self) {
            .hue => hsv.hue = fraction,
            .saturation => hsv.saturation = fraction,
            .brightness => hsv.value = fraction,
            else => {
                const offset = self.shift();
                rgba.* = (rgba.* & ~(@as(u32, 255) << offset)) | (value << offset);
                if (self != .alpha) hsv.* = Hsv.fromColor(rgba.*, hsv.*);
                return;
            },
        }
        rgba.* = hsv.rgb() << 8 | (rgba.* & 255);
    }
};

pub const Value = struct {
    bounds: ui.Rect,
    hsv: Hsv,
    channel: Channel = .brightness,
    rgba: u32 = 0,

    pub fn at(self: Value, horizontal: f32) f32 {
        return std.math.clamp((horizontal - number(self.bounds.left + 5)) / number(self.bounds.width - 10), 0, 1);
    }

    pub fn sample(self: Value, horizontal: f32, vertical: f32) ui.Paint {
        var hsv = self.hsv;
        const fraction = self.at(horizontal);
        var rgba = self.rgba;
        const rgb = switch (self.channel) {
            .brightness => blk: {
                hsv.value = fraction;
                break :blk hsv.rgb();
            },
            .hue => (Hsv{ .hue = fraction, .saturation = 1 }).rgb(),
            .saturation => (Hsv{ .hue = hsv.hue, .saturation = fraction }).rgb(),
            .alpha => ui.mix(if ((@as(u32, @intFromFloat(horizontal / 5)) + @as(u32, @intFromFloat(vertical / 5))) % 2 == 0) 0xeeeeee else 0x999999, rgba >> 8, fraction),
            else => blk: {
                const offset = self.channel.shift();
                rgba = (rgba & ~(@as(u32, 255) << offset)) | (@as(u32, @intFromFloat(fraction * 255)) << offset);
                break :blk rgba >> 8;
            },
        };
        const radius = number(self.bounds.height) / 2;
        const center = std.math.clamp(horizontal, number(self.bounds.left) + radius, number(self.bounds.right()) - radius);
        const dx = horizontal - center;
        const dy = vertical - number(self.bounds.top) - radius;
        const distance = @sqrt(dx * dx + dy * dy) - radius;
        return .{ .rgb = ui.mix(ui.color.outline, rgb, ui.coverage(distance + 1)), .alpha = ui.coverage(distance) };
    }

    pub fn marker(self: Value) ui.Rect {
        const fraction = if (self.channel == .brightness) self.hsv.value else number(@intCast(self.channel.read(self.rgba, self.hsv))) / number(@intCast(self.channel.limit()));
        const horizontal: i32 = @intFromFloat(@round(fraction * number(self.bounds.width - 10)));
        return .{ .left = self.bounds.left + horizontal, .top = self.bounds.top - 2, .width = 10, .height = self.bounds.height + 4 };
    }
};

test "HSV endpoints preserve hue through transparent gray and black" {
    var rgba: u32 = 0;
    var hsv = Hsv.fromColor(rgba, .{});
    Channel.hue.write(&rgba, &hsv, 360);
    Channel.saturation.write(&rgba, &hsv, 100);
    Channel.brightness.write(&rgba, &hsv, 100);
    try std.testing.expectEqual(0xff000000, rgba);
    try std.testing.expectEqual(360, Channel.hue.read(rgba, hsv));
    Channel.saturation.write(&rgba, &hsv, 0);
    Channel.alpha.write(&rgba, &hsv, 255);
    try std.testing.expectEqual(0xffffffff, rgba);
    try std.testing.expectEqual(360, Channel.hue.read(rgba, hsv));
    Channel.green.write(&rgba, &hsv, 0);
    try std.testing.expectEqual(300, Channel.hue.read(rgba, hsv));
    Channel.blue.write(&rgba, &hsv, 256);
    try std.testing.expectEqual(0xff00ffff, rgba);
}

test "HEX accepts exact RGB or RGBA and rejects incomplete and non-hex values" {
    try std.testing.expectEqual(@as(?u32, 0x12ab34ff), parseHex("#12aB34"));
    try std.testing.expectEqual(@as(?u32, 0x00112280), parseHex("00112280"));
    for ([_][]const u8{ "", "#abc", "#1234567", "#12x456", "##123456", "+12345", "12345_" }) |invalid| try std.testing.expectEqual(null, parseHex(invalid));
}

test "HSV round trips RGB and keeps hue when moving through gray and black" {
    for ([_]u32{ 0xff0000ff, 0x22ff5580, 0x001122ff, 0x7123a4ff, 0xccccccff, 0x000000ff, 0xffffffff }) |sample| {
        try std.testing.expectEqual(sample >> 8, Hsv.fromColor(sample, .{}).rgb());
    }
    const previous: Hsv = .{ .hue = 0.75, .saturation = 0.5 };
    try std.testing.expectEqual(previous.hue, Hsv.fromColor(0x999999ff, previous).hue);
    try std.testing.expectEqual(previous.saturation, Hsv.fromColor(0x000000ff, previous).saturation);
    const disc: Disc = .{ .bounds = .{ .width = 80, .height = 80 } };
    try std.testing.expectEqual(@as(u32, 0xff0000), disc.pick(.{}, 90, 40).rgb());
    try std.testing.expectEqual(@as(u32, 0xffffff), disc.pick(.{}, 40, 40).rgb());
}
