const std = @import("std");
const core = @import("paintz");
const ui = @import("ui.zig");
const allocator = std.heap.page_allocator;
const Limit = 256;
const max_file = 32 * 1024 * 1024;
pub const Shape = enum(u8) { round, soft, flat };
const Part = [16 * 24][4]u8;

pub const specials = blk: {
    @setEvalBranchQuota(200000);
    var result: [3]Pen = @splat(.{ .textured = 1 });
    result[0].diameter = 24;
    result[0].shape = @backingInt(Shape.flat);
    result[2].shape = @backingInt(Shape.soft);
    result[1].interval = .{ 0, 8 };
    result[2].interval = .{ 0, 75 };
    for (0..64) |row| for (0..64) |column| {
        const offset = row * 64 + column;
        const diagonal = row + column;
        const dx = @abs(@as(i32, @intCast(row)) - 32);
        const dy = @abs(@as(i32, @intCast(column)) - 32);
        if (diagonal >= 53 and diagonal <= 73 and dx + dy <= 51) result[0].tip[offset] = 255;
        if (row % 6 < 3 and dy < 8 + row % 11) result[1].tip[offset] = 215;
        if (dx * dx + dy * dy <= 950 and (offset * 31337 + column * row * 73) % 53 < 5) result[2].tip[offset] = 175;
    };
    break :blk result;
};

pub const Illustration = struct {
    bounds: ui.Rect,
    pen: ?*const Pen,
    shape: Shape,
    tint: u32,

    pub fn sample(self: Illustration, horizontal: f32, vertical: f32) ui.Paint {
        if (self.pen) |pen| {
            if (pen.textured != 0 and self.bounds.width >= 56) {
                const local_x = horizontal - ui.number(self.bounds.right() - 16);
                const local_y = vertical - ui.number(self.bounds.top);
                if (local_x >= 0 and local_x < 12 and local_y >= 0 and local_y < 12) {
                    const row: usize = @intFromFloat(local_y * 64 / 12);
                    const column: usize = @intFromFloat(local_x * 64 / 12);
                    return .{ .rgb = self.tint, .alpha = @as(f32, @floatFromInt(pen.tip[row * 64 + column])) / 255 };
                }
            }
        }
        const level = (vertical - ui.number(self.bounds.top)) / ui.number(self.bounds.height);
        const half = @min(10, ui.number(self.bounds.width) * 0.44);
        const across = (horizontal - ui.number(self.bounds.left) - ui.number(self.bounds.width) / 2) / half;
        const section: usize = if (level < 0.34) 0 else if (level < 0.57) 1 else 2;
        const progress = switch (section) {
            0 => level / 0.34,
            1 => (level - 0.34) / 0.23,
            else => (level - 0.57) / 0.43,
        };
        if (self.pen) |pen| {
            if (pen.custom & (@as(u8, 1) << @intCast(section)) != 0) {
                if (@abs(across) >= 1) return .{ .rgb = 0, .alpha = 0 };
                const row: usize = @intFromFloat(std.math.clamp(progress * 24, 0, 23));
                const column: usize = @intFromFloat(@min(15, (across + 1) * 8));
                const pixel = pen.parts[section][row * 16 + column];
                return .{ .rgb = @as(u32, pixel[0]) << 16 | @as(u32, pixel[1]) << 8 | pixel[2], .alpha = @as(f32, @floatFromInt(pixel[3])) / 255 };
            }
        }
        const radius: f32 = switch (section) {
            0 => switch (self.shape) {
                .round => 0.09 + 0.61 * @sin(progress * 2.22),
                .soft => 0.85 * @sqrt(@max(0, 1 - (progress - 0.61) * (progress - 0.61) * 2.65)),
                .flat => 0.84 - 0.12 * progress,
            },
            1 => 0.72 - progress * 0.14,
            else => 0.59 + progress * 0.10,
        };
        const base: u32 = switch (section) {
            0 => ui.mix(0xeac59a, 0x6e4030, progress),
            1 => if (progress < 0.09 or progress > 0.85) 0x798a9d else 0xd1dce8,
            else => if (progress > 0.25 and progress < 0.32) 0xffda92 else self.tint,
        };
        const shade = ui.mix(base, 0x121526, @abs(across) * 0.58);
        return .{ .rgb = ui.mix(shade, 0xffffff, 0.42 - @abs(across + 0.21) * 1.7), .alpha = ui.coverage((@abs(across) - radius) * half) };
    }
};

pub const Pen = extern struct {
    title: [96]u8 = @splat(0),
    plugin: [256]u8 = @splat(0),
    diameter: u8 = 32,
    shape: u8 = 0,
    interval: [2]u8 = .{ 0, 20 },
    textured: u8 = 0,
    tip: core.tools.Tip = @splat(0),
    parts: [3]Part = @splat(@splat(@splat(0))),
    custom: u8 = 0,

    pub fn name(self: *const Pen) []const u8 {
        return std.mem.sliceTo(&self.title, 0);
    }

    pub fn spacing(self: *const Pen) u16 {
        return std.mem.readInt(u16, &self.interval, .big);
    }

    fn init(label: []const u8, diameter: usize, spacing_percent: u32) !Pen {
        var pen: Pen = .{ .diameter = @intCast(std.math.clamp(diameter, 1, 255)) };
        std.mem.writeInt(u16, &pen.interval, @intCast(std.math.clamp(spacing_percent, 1, 1000)), .big);
        const text = std.mem.trim(u8, label, " \t\r\n\x00");
        if (text.len == 0 or !std.unicode.utf8ValidateSlice(text)) return error.BadName;
        var length = @min(text.len, pen.title.len);
        while (length < text.len and text[length] & 0xc0 == 0x80) length -= 1;
        @memcpy(pen.title[0..length], text[0..length]);
        return pen;
    }

    fn valid(self: *const Pen) bool {
        return self.diameter > 0 and self.shape <= 2 and self.spacing() > 0 and self.spacing() <= 1000 and
            self.custom <= 7 and self.textured <= 1 and std.unicode.utf8ValidateSlice(std.mem.sliceTo(&self.plugin, 0)) and
            self.name().len > 0 and std.unicode.utf8ValidateSlice(self.name()) and
            (self.textured == 0 or !std.mem.allEqual(u8, &self.tip, 0));
    }

    fn mask(self: *Pen, width: usize, height: usize, source: anytype) void {
        const side = @max(width, height);
        const left = (side - width) / 2;
        const top = (side - height) / 2;
        self.textured = 1;
        for (0..64) |row| for (0..64) |column| {
            const start_x = column * side / 64;
            const start_y = row * side / 64;
            const end_x = @max(start_x + 1, (column + 1) * side / 64);
            const end_y = @max(start_y + 1, (row + 1) * side / 64);
            var total: usize = 0;
            for (start_y..end_y) |vertical| {
                if (vertical < top or vertical >= top + height) continue;
                for (start_x..end_x) |horizontal| {
                    if (horizontal < left or horizontal >= left + width) continue;
                    total += source.alpha(horizontal - left, vertical - top);
                }
            }
            const samples = (end_x - start_x) * (end_y - start_y);
            self.tip[row * 64 + column] = @intCast((total + samples / 2) / samples);
        };
    }
};

const Bitmap = struct {
    bytes: []const u8,
    width: usize,
    channels: usize = 1,

    fn alpha(self: Bitmap, column: usize, row: usize) u8 {
        return self.bytes[(row * self.width + column + 1) * self.channels - 1];
    }
};

const Picture = struct {
    surface: core.Surface,
    transparent: bool = false,

    fn alpha(self: Picture, column: usize, row: usize) u8 {
        const color = self.surface.get(@intCast(column), @intCast(row));
        if (self.transparent) return color.alpha;
        return 255 - @as(u8, @intCast((@as(u32, color.red) * 77 + @as(u32, color.green) * 150 + @as(u32, color.blue) * 29) / 256));
    }
};

fn checkSize(width: usize, height: usize) !void {
    if (width == 0 or height == 0 or width > 4096 or height > 4096) return error.BadDimensions;
}

fn readPicture(pen: *Pen, data: []const u8, part: ?usize, svg: bool) !void {
    var surface = if (svg) blk: {
        if (data.len > 256 * 1024) return error.ImageTooLarge;
        var doc = try core.svg.decodeLimited(allocator, data, 4096);
        defer doc.deinit();
        break :blk try doc.layers.items[0].pixels.clone();
    } else blk: {
        if (data.len < 24) return error.BadImage;
        try checkSize(std.mem.readInt(u32, data[16..20], .big), std.mem.readInt(u32, data[20..24], .big));
        break :blk try core.codec.decodePng(allocator, data);
    };
    defer surface.deinit();
    try checkSize(surface.width, surface.height);
    if (part) |slot| {
        var visible = false;
        for (0..24) |row| for (0..16) |column| {
            const pixel = surface.get(@intCast((2 * column + 1) * surface.width / 32), @intCast((2 * row + 1) * surface.height / 48));
            pen.parts[slot][row * 16 + column] = .{ pixel.red, pixel.green, pixel.blue, pixel.alpha };
            visible = visible or pixel.alpha > 0;
        };
        if (visible) pen.custom |= @as(u8, 1) << @intCast(slot);
    } else {
        var picture: Picture = .{ .surface = surface };
        outer: for (0..surface.height) |row| for (0..surface.width) |column| {
            if (surface.get(@intCast(column), @intCast(row)).alpha < 255) {
                picture.transparent = true;
                break :outer;
            }
        };
        pen.mask(surface.width, surface.height, picture);
    }
}

fn asset(io: std.Io, dir: std.Io.Dir, pen: *Pen, path: []const u8, part: ?usize) !void {
    if (std.mem.findAny(u8, path, "/\\:\x00") != null) return error.BadPath;
    const svg = std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".svg");
    if (!svg and !std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".png")) return error.BadImage;
    const data = try dir.readFileAlloc(io, path, allocator, .limited(max_file));
    defer allocator.free(data);
    try readPicture(pen, data, part, svg);
}

fn native(io: std.Io, dir: std.Io.Dir, data: []const u8) !Pen {
    const Spec = struct {
        name: []const u8,
        base: Shape = .round,
        diameter: u8 = 32,
        spacing: u16 = 20,
        tip: ?[]const u8 = null,
        nib: ?[]const u8 = null,
        grip: ?[]const u8 = null,
        barrel: ?[]const u8 = null,
        plugin: ?[]const u8 = null,
    };
    if (data.len > 16384) return error.BadSpec;
    const parsed = try std.json.parseFromSlice(Spec, allocator, data, .{});
    defer parsed.deinit();
    const spec = parsed.value;
    var pen = try Pen.init(spec.name, spec.diameter, spec.spacing);
    pen.shape = @backingInt(spec.base);
    if (spec.plugin) |name| {
        if (name.len == 0 or name.len > pen.plugin.len or std.mem.findScalar(u8, name, 0) != null) return error.BadPlugin;
        @memcpy(pen.plugin[0..name.len], name);
    }
    if (spec.tip) |path| try asset(io, dir, &pen, path, null);
    for ([_]?[]const u8{ spec.nib, spec.grip, spec.barrel }, 0..) |optional, index| {
        if (optional) |path| asset(io, dir, &pen, path, index) catch continue;
    }
    return pen;
}

const Cursor = struct {
    rest: []const u8,

    fn take(self: *Cursor, count: usize) ![]const u8 {
        if (count > self.rest.len) return error.TruncatedBrush;
        defer self.rest = self.rest[count..];
        return self.rest[0..count];
    }

    fn number(self: *Cursor, comptime Int: type) !Int {
        return std.mem.readInt(Int, (try self.take(@sizeOf(Int)))[0..@sizeOf(Int)], .big);
    }

    fn line(self: *Cursor) ![]const u8 {
        const end = std.mem.findScalar(u8, self.rest, '\n') orelse return error.BadHeader;
        return (try self.take(end + 1))[0..end];
    }

    fn gbr(self: *Cursor, fallback: []const u8) !Pen {
        const size = try self.number(u32);
        if (size < 20) return error.BadHeader;
        var header: Cursor = .{ .rest = try self.take(size - 4) };
        const version = try header.number(u32);
        const width: usize = try header.number(u32);
        const height: usize = try header.number(u32);
        try checkSize(width, height);
        const channels = try header.number(u32);
        if (channels != 1 and channels != 4) return error.UnsupportedChannels;
        var spacing: u32 = 20;
        if (version == 2) {
            if (!std.mem.eql(u8, try header.take(4), "GIMP")) return error.BadHeader;
            spacing = try header.number(u32);
        } else if (version != 1) return error.UnsupportedVersion;
        var pen = Pen.init(header.rest, @max(width, height), spacing) catch try Pen.init(fallback, @max(width, height), spacing);
        pen.mask(width, height, Bitmap{ .width = width, .bytes = try self.take(width * height * channels), .channels = channels });
        return pen;
    }

    fn unpack(self: *Cursor, destination: []u8) !void {
        var offset: usize = 0;
        while (self.rest.len > 0) {
            const code = try self.number(u8);
            if (code == 128) continue;
            const count = if (code < 128) @as(usize, code) + 1 else 257 - @as(usize, code);
            if (count > destination.len - offset) return error.BadRun;
            const run = destination[offset..][0..count];
            if (code < 128) @memcpy(run, try self.take(count)) else @memset(run, try self.number(u8));
            offset += count;
        }
        if (offset != destination.len) return error.BadRun;
    }

    fn sampled(self: *Cursor, label: []const u8, spacing: u32) !Pen {
        const top = try self.number(i32);
        const left = try self.number(i32);
        const height = @as(i64, try self.number(i32)) - top;
        const width = @as(i64, try self.number(i32)) - left;
        if (width <= 0 or height <= 0) return error.BadDimensions;
        const columns: usize = @intCast(width);
        const rows: usize = @intCast(height);
        try checkSize(columns, rows);
        if (try self.number(u16) != 8) return error.UnsupportedDepth;
        var pen = try Pen.init(label, @max(columns, rows), spacing);
        switch (try self.number(u8)) {
            0 => pen.mask(columns, rows, Bitmap{ .width = columns, .bytes = try self.take(rows * columns) }),
            1 => {
                var lengths: Cursor = .{ .rest = try self.take(rows * 2) };
                const pixels = try allocator.alloc(u8, rows * columns);
                defer allocator.free(pixels);
                for (0..rows) |row| {
                    var encoded: Cursor = .{ .rest = try self.take(try lengths.number(u16)) };
                    try encoded.unpack(pixels[row * columns ..][0..columns]);
                }
                pen.mask(columns, rows, Bitmap{ .width = columns, .bytes = pixels });
            },
            else => return error.UnsupportedCompression,
        }
        return pen;
    }
};

pub const Library = struct {
    pens: std.ArrayList(Pen) = .empty,
    cache: ?[]const u8 = null,
    skipped: usize = 0,
    sampled_only: bool = false,

    pub fn deinit(self: *Library) void {
        self.pens.deinit(allocator);
    }

    fn add(self: *Library, pen: *const Pen) !void {
        if (self.pens.items.len >= Limit) return error.FullCase;
        if (!pen.valid()) return error.InvalidPen;
        for (self.pens.items) |*other| if (std.mem.eql(u8, std.mem.asBytes(other), std.mem.asBytes(pen))) return;
        try self.pens.append(allocator, pen.*);
    }

    pub fn load(self: *Library, io: std.Io, path: []const u8) !void {
        self.cache = path;
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(@sizeOf(Pen) * Limit + 4));
        defer allocator.free(bytes);
        if (!std.mem.startsWith(u8, bytes, "PZB1") or (bytes.len - 4) % @sizeOf(Pen) != 0) return error.InvalidCase;
        const pens = std.mem.bytesAsSlice(Pen, bytes[4..]);
        for (pens) |*pen| if (!pen.valid()) return error.InvalidCase;
        try self.pens.appendSlice(allocator, pens);
    }

    fn abr(self: *Library, bytes: []const u8, title: []const u8) !void {
        var source: Cursor = .{ .rest = bytes };
        const version = try source.number(u16);
        const count = try source.number(u16);
        var header: usize = 0;
        if (version == 6) {
            header = switch (count) {
                1 => 47,
                2 => 301,
                else => return error.UnsupportedVersion,
            };
            while (true) {
                const kind = try source.take(8);
                const block = try source.take(try source.number(u32));
                if (std.mem.eql(u8, kind, "8BIMsamp")) {
                    source.rest = block;
                    break;
                }
            }
        } else if (version != 1 and version != 2) return error.UnsupportedVersion;
        var index: usize = 0;
        while (source.rest.len > 0 and (version == 6 or index < count) and self.pens.items.len < Limit) : (index += 1) {
            const kind = if (version == 6) 2 else try source.number(u16);
            const size = try source.number(u32);
            var sample: Cursor = .{ .rest = try source.take(size) };
            if (kind != 2) continue;
            var spacing: u32 = 20;
            if (version == 6) {
                if (source.rest.len > 0) _ = try source.take((4 - size % 4) % 4);
                _ = try sample.take(header);
            } else {
                _ = try sample.take(4);
                spacing = try sample.number(u16);
                if (version == 2) _ = try sample.take(@as(usize, try sample.number(u32)) * 2);
                _ = try sample.take(9);
            }
            var buffer: [128]u8 = undefined;
            const label = std.fmt.bufPrint(&buffer, "{s} #{d}", .{ title, index + 1 }) catch title;
            const pen = sample.sampled(label, spacing) catch continue;
            if (pen.valid()) try self.add(&pen);
        }
    }

    fn file(self: *Library, io: std.Io, dir: std.Io.Dir, filename: []const u8) !void {
        const Format = enum { png, gbr, gih, abr, pzbrush };
        const extension = std.fs.path.extension(filename);
        const format = inline for (std.enums.values(Format)) |value| {
            if (std.ascii.eqlIgnoreCase(extension, "." ++ @tagName(value))) break value;
        } else return error.UnknownFormat;
        const data = try dir.readFileAlloc(io, filename, allocator, .limited(max_file));
        defer allocator.free(data);
        const label = std.fs.path.stem(filename);
        switch (format) {
            .png => {
                var pen = try Pen.init(label, 32, 20);
                try readPicture(&pen, data, null, false);
                try self.add(&pen);
            },
            .pzbrush => try self.add(&try native(io, dir, data)),
            .gbr, .gih => {
                var source: Cursor = .{ .rest = data };
                if (format == .gih) {
                    _ = try source.line();
                    _ = try source.line();
                }
                while (source.rest.len > 0 and self.pens.items.len < Limit) {
                    const pen = try source.gbr(label);
                    if (pen.valid()) try self.add(&pen);
                    if (format == .gbr) break;
                }
            },
            .abr => try self.abr(data, label),
        }
        if (format == .abr or format == .gbr or format == .gih) self.sampled_only = true;
    }

    pub fn importPath(self: *Library, io: std.Io, path: []const u8) !usize {
        if (path.len == 0) return error.EmptyPath;
        const first = self.pens.items.len;
        self.skipped = 0;
        self.sampled_only = false;
        errdefer self.pens.shrinkRetainingCapacity(first);
        const cwd = std.Io.Dir.cwd();
        if ((try cwd.statFile(io, path, .{})).kind == .directory) {
            var dir = try cwd.openDir(io, path, .{ .iterate = true });
            defer dir.close(io);
            var entries = dir.iterate();
            while (try entries.next(io)) |entry| {
                if (self.pens.items.len == Limit) break;
                if (entry.kind == .file) {
                    const before = self.pens.items.len;
                    self.file(io, dir, entry.name) catch {
                        self.pens.shrinkRetainingCapacity(before);
                        self.skipped += 1;
                    };
                }
            }
        } else {
            var dir = try cwd.openDir(io, std.fs.path.dirname(path) orelse ".", .{});
            defer dir.close(io);
            try self.file(io, dir, std.fs.path.basename(path));
        }
        if (self.pens.items.len == first) return error.NoNewBrushes;
        if (self.cache) |target| {
            const data = try std.mem.concat(allocator, u8, &.{ "PZB1", std.mem.sliceAsBytes(self.pens.items) });
            defer allocator.free(data);
            try @import("preferences.zig").write(io, target, data);
        }
        return first;
    }
};

test "sampled ABR vintage and 8BIM records decode raw and PackBits rows" {
    const zeros: [301]u8 = @splat(0);
    const bounds = zeros[0..8] ++ "\x00\x00\x00\x02\x00\x00\x00\x02\x00\x08";
    const raw = bounds ++ "\x00\xff\xff\x42\x42";
    const compressed = bounds ++ "\x01\x00\x02\x00\x02\xff\xff\xff\x42";
    const prefix = zeros[0..4] ++ "\x00\x19";
    const cases = [_][]const u8{
        "\x00\x01\x00\x01\x00\x02\x00\x00\x00\x26" ++ prefix ++ zeros[0..9] ++ raw,
        "\x00\x02\x00\x01\x00\x02\x00\x00\x00\x30" ++ prefix ++ "\x00\x00\x00\x01\x00A" ++ zeros[0..9] ++ compressed,
        "\x00\x06\x00\x018BIMsamp\x00\x00\x00\x4c\x00\x00\x00\x46" ++ zeros[0..47] ++ raw ++ "\x00\x00",
        "\x00\x06\x00\x028BIMsamp\x00\x00\x01\x4c\x00\x00\x01\x48" ++ zeros ++ compressed,
    };
    for (cases) |bytes| {
        var library: Library = .{};
        defer library.deinit();
        try library.abr(bytes, "sample");
        try std.testing.expectEqual(1, library.pens.items.len);
        const pen = &library.pens.items[0];
        try std.testing.expectEqualStrings("sample #1", pen.name());
        try std.testing.expectEqual(255, pen.tip[0]);
        try std.testing.expectEqual(0x42, pen.tip[4095]);
        try std.testing.expectEqual(0, pen.custom);
    }
    var broken: Cursor = .{ .rest = "\xfe\x7f" };
    var destination: [2]u8 = undefined;
    try std.testing.expectError(error.BadRun, broken.unpack(&destination));
}

test "PNG alpha and opaque ink masks, fallback artwork and bounded SVG" {
    var image = try core.Surface.init(std.testing.allocator, 2, 2);
    defer image.deinit();
    for (0..2) |row| {
        try image.set(0, @intCast(row), .black);
        try image.set(1, @intCast(row), core.Color.rgba(255, 255, 255, 255));
    }
    for ([_]u8{ 255, 63 }) |alpha| {
        try image.set(0, 0, core.Color.rgba(0, 0, 0, alpha));
        const png = try core.codec.encodePng(std.testing.allocator, image);
        defer std.testing.allocator.free(png);
        var pen = try Pen.init("Ink", 32, 25);
        try readPicture(&pen, png, null, false);
        try std.testing.expectEqual(alpha, pen.tip[0]);
        try std.testing.expectEqual(if (alpha == 255) @as(u8, 0) else 255, pen.tip[63]);
    }
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    const pen = try native(std.testing.io, directory.dir, "{\"name\":\"Plain\",\"nib\":\"missing.png\",\"barrel\":\"../other.svg\"}");
    try std.testing.expectEqual(0, pen.custom);
    var art = Illustration{ .bounds = .{ .width = 20, .height = 72 }, .pen = &pen, .shape = .round, .tint = 0x4488cc };
    const actual = art.sample(10, 12);
    art.pen = null;
    try std.testing.expectEqualDeep(art.sample(10, 12), actual);
    var oversized: Pen = .{};
    try std.testing.expectError(error.ImageTooLarge, readPicture(&oversized, "<svg width=\"4097\" height=\"16\"/>", 0, true));
}
