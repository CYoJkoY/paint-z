const std = @import("std");
const Point = @import("paint_z_api").pz_stroke_sample;

pub const Mode = enum { direct, spline, stabilized };

pub const Input = struct {
    mode: Mode = .direct,
    zoom: f64 = 1,
    raw: ?Point = null,
    control: Point = undefined,
    tail: Point = undefined,
    curved: bool = false,

    fn mix(first: Point, second: Point, amount: f64) Point {
        return .{
            .horizontal = first.horizontal + (second.horizontal - first.horizontal) * amount,
            .vertical = first.vertical + (second.vertical - first.vertical) * amount,
            .pressure = first.pressure + (second.pressure - first.pressure) * amount,
        };
    }

    fn distance(first: Point, second: Point) f64 {
        const dx = second.horizontal - first.horizontal;
        const dy = second.vertical - first.vertical;
        return @sqrt(dx * dx + dy * dy);
    }

    fn curve(self: *Input, control: Point, end: Point, output: *[16]Point) []const Point {
        const start = self.tail;
        const steps: usize = @intFromFloat(std.math.clamp(@ceil((distance(start, control) + distance(control, end)) * self.zoom / 2), 2, @as(f64, @floatFromInt(output.len))));
        for (output[0..steps], 1..) |*sample, index| {
            const amount = @as(f64, @floatFromInt(index)) / @as(f64, @floatFromInt(steps));
            sample.* = mix(mix(start, control, amount), mix(control, end, amount), amount);
        }
        self.tail = end;
        return output[0..steps];
    }

    pub fn append(self: *Input, point: Point, output: *[16]Point) []const Point {
        if (self.raw) |previous| {
            if (std.meta.eql(previous, point)) return &.{};
        } else {
            self.raw = point;
            self.control = point;
            self.tail = point;
            output[0] = point;
            return output[0..1];
        }
        self.raw = point;
        if (self.mode == .direct) {
            self.tail = point;
            output[0] = point;
            return output[0..1];
        }
        const separation = distance(self.control, point) * self.zoom;
        const filtered = if (self.mode == .stabilized) mix(self.control, point, std.math.clamp(separation / 8, 0.28, 1)) else point;
        const delta = distance(self.control, filtered) * self.zoom;
        const tail = mix(self.control, filtered, if (delta > 0) @max(0.5, 1 - 2 / delta) else 0.5);
        const result = self.curve(self.control, tail, output);
        self.control = filtered;
        self.curved = true;
        return result;
    }

    pub fn finish(self: *Input, output: *[16]Point) []const Point {
        if (!self.curved) return &.{};
        self.curved = false;
        return self.curve(self.control, self.raw.?, output);
    }
};

test "spline starts immediately, bends a corner, and reaches the release point" {
    const start: Point = .{ .horizontal = 0, .vertical = 0, .pressure = 1 };
    const corner: Point = .{ .horizontal = 12, .vertical = 0, .pressure = 1 };
    const end: Point = .{ .horizontal = 12, .vertical = 12, .pressure = 1 };
    var input: Input = .{ .mode = .spline };
    var output: [16]Point = undefined;
    try std.testing.expectEqualSlices(Point, &.{start}, input.append(start, &output));
    try std.testing.expectEqual(@as(usize, 0), input.append(start, &output).len);
    _ = input.append(corner, &output);
    const corner_curve = input.append(end, &output);
    try std.testing.expect(corner_curve[0].horizontal < 12 and corner_curve[0].vertical > 0);
    const closing = input.finish(&output);
    try std.testing.expectEqual(end, closing[closing.len - 1]);
}

test "stabilizer damps small jitter but catches up on long moves" {
    var spline: Input = .{ .mode = .spline };
    var stabilized: Input = .{ .mode = .stabilized };
    var output: [16]Point = undefined;
    const start: Point = .{ .horizontal = 0, .vertical = 0, .pressure = 1 };
    const jitter: Point = .{ .horizontal = 1, .vertical = 1, .pressure = 1 };
    _ = spline.append(start, &output);
    _ = stabilized.append(start, &output);
    _ = spline.append(jitter, &output);
    _ = stabilized.append(jitter, &output);
    try std.testing.expect(stabilized.tail.vertical < spline.tail.vertical);
    const end: Point = .{ .horizontal = 40, .vertical = 0, .pressure = 1 };
    _ = stabilized.append(end, &output);
    try std.testing.expect(Input.distance(stabilized.tail, end) <= 2.001);
}
