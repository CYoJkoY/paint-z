const std = @import("std");
const builtin = @import("builtin");
const api = @import("paint_z_api");
const platform = if (builtin.os.tag == .windows) @import("windows.zig") else @import("linux.zig");
const allocator = std.heap.page_allocator;
const Tool = enum { brush, eraser, line, rectangle, ellipse, fill };
const Dialog = enum { none, open, save, confirm_new, confirm_open, confirm_quit };
const palette = [_]u32{ 0x202020ff, 0xffffffff, 0xe34a4aff, 0xf39430ff, 0xf2d04fff, 0x44b86aff, 0x38b9cfff, 0x447ae0ff, 0x9854cfff, 0xe55d9bff };

pub const App = struct {
    context: *api.pz_context,
    io: std.Io,
    tool: Tool = .brush,
    color: u32 = palette[0],
    diameter: f64 = 8,
    zoom: f64 = 1,
    pan_x: f64 = 0,
    pan_y: f64 = 0,
    dragging: bool = false,
    start_x: i32 = 0,
    start_y: i32 = 0,
    last_x: i32 = 0,
    last_y: i32 = 0,
    dirty: bool = false,
    quit: bool = false,
    dialog: Dialog = .none,
    path: std.ArrayList(u8) = .empty,
    save_path: std.ArrayList(u8) = .empty,
    image: []u32 = &.{},
    image_width: u32 = 0,
    image_height: u32 = 0,
    status: [512]u8 = @splat(0),
    status_len: usize = 0,
    active_layer: usize = 0,
    layer_count: usize = 1,

    fn init(io: std.Io) !App {
        var self: App = .{ .context = api.pz_create(800, 600) orelse return error.CreateFailed, .io = io };
        self.tell("Ready | B brush E erase L line R rectangle O ellipse F fill | Ctrl+O/S/Z/Y");
        self.refresh();
        return self;
    }

    fn deinit(self: *App) void {
        api.pz_destroy(self.context);
        allocator.free(self.image);
        self.path.deinit(allocator);
        self.save_path.deinit(allocator);
    }

    fn tell(self: *App, text: []const u8) void {
        self.status_len = @min(text.len, self.status.len);
        @memcpy(self.status[0..self.status_len], text[0..self.status_len]);
    }

    fn check(self: *App, result: c_int) bool {
        if (result != 0) return true;
        self.tell(std.mem.span(api.pz_error(self.context)));
        return false;
    }

    fn command(self: *App, json: []const u8) void {
        self.cancelStroke();
        if (self.check(api.pz_apply(self.context, json.ptr, json.len, null, 0))) {
            self.dirty = true;
            self.refresh();
        }
    }

    fn refresh(self: *App) void {
        if (!self.check(api.pz_render(self.context))) return;
        var length: usize = 0;
        const rgba = api.pz_result(self.context, &length);
        const count = length / 4;
        if (self.image.len != count) {
            const replacement = allocator.alloc(u32, count) catch {
                self.tell("OutOfMemory");
                return;
            };
            allocator.free(self.image);
            self.image = replacement;
        }
        self.image_width = api.pz_width(self.context);
        self.image_height = api.pz_height(self.context);
        for (self.image, 0..) |*pixel, index| {
            const alpha: u32 = rgba[index * 4 + 3];
            const checker: u32 = if ((index % self.image_width / 12 + index / self.image_width / 12) % 2 == 0) 230 else 192;
            const red = (rgba[index * 4] * alpha + checker * (255 - alpha) + 127) / 255;
            const green = (rgba[index * 4 + 1] * alpha + checker * (255 - alpha) + 127) / 255;
            const blue = (rgba[index * 4 + 2] * alpha + checker * (255 - alpha) + 127) / 255;
            pixel.* = red << 16 | green << 8 | blue;
        }
        if (!self.dragging and api.pz_state(self.context) != 0) {
            const state = api.pz_result(self.context, &length);
            const parsed = std.json.parseFromSlice(std.json.Value, allocator, state[0..length], .{ .allocate = .alloc_always }) catch {
                self.tell("InvalidState");
                return;
            };
            defer parsed.deinit();
            const active = parsed.value.object.get("active") orelse {
                self.tell("InvalidState");
                return;
            };
            const layers = parsed.value.object.get("layers") orelse {
                self.tell("InvalidState");
                return;
            };
            if (active != .integer or active.integer < 0 or layers != .array) {
                self.tell("InvalidState");
                return;
            }
            self.active_layer = @intCast(active.integer);
            self.layer_count = @max(1, layers.array.items.len);
        }
    }

    pub fn draw(self: *App, canvas: anytype) void {
        canvas.fill(0, 0, canvas.width, canvas.height, 0x252b35);
        canvas.fill(0, 0, canvas.width, 106, 0x343d4c);
        const actions = [_][]const u8{ "New", "Open", "Save", "Undo", "Redo", "+ Layer", "Layer <", "Layer >" };
        for (actions, 0..) |label, index| self.button(canvas, 8 + @as(i32, @intCast(index)) * 88, 6, 82, label, false);
        inline for (std.meta.tags(Tool), 0..) |tool, index| self.button(canvas, 8 + @as(i32, @intCast(index)) * 88, 40, 82, @tagName(tool), self.tool == tool);
        self.button(canvas, 540, 40, 32, "-", false);
        self.button(canvas, 640, 40, 32, "+", false);
        var buffer: [128]u8 = undefined;
        canvas.text(580, 60, std.fmt.bufPrint(&buffer, "{d:.0}px", .{self.diameter}) catch "", 0xffffff);
        for (palette, 0..) |color, index| {
            const left = 8 + @as(i32, @intCast(index)) * 34;
            canvas.fill(left, 76, 28, 24, if (color == self.color) 0xffffff else 0x111820);
            canvas.fill(left + 3, 79, 22, 18, color >> 8);
        }
        canvas.text(370, 94, "[ ] size | +/- zoom | arrows pan | Esc cancel", 0xd2dce9);
        canvas.beginClip(0, 106, canvas.width, @max(0, canvas.height - 138));
        canvas.image(16 + @as(i32, @intFromFloat(self.pan_x)), 122 + @as(i32, @intFromFloat(self.pan_y)), self.image_width, self.image_height, self.zoom, self.image);
        if (self.dragging and self.tool != .brush and self.tool != .eraser) {
            const start_x: i32 = @intFromFloat(16 + self.pan_x + @as(f64, @floatFromInt(self.start_x)) * self.zoom);
            const start_y: i32 = @intFromFloat(122 + self.pan_y + @as(f64, @floatFromInt(self.start_y)) * self.zoom);
            const end_x: i32 = @intFromFloat(16 + self.pan_x + @as(f64, @floatFromInt(self.last_x)) * self.zoom);
            const end_y: i32 = @intFromFloat(122 + self.pan_y + @as(f64, @floatFromInt(self.last_y)) * self.zoom);
            const left = @min(start_x, end_x);
            const top = @min(start_y, end_y);
            const width = @max(1, @abs(end_x - start_x) + 1);
            const height = @max(1, @abs(end_y - start_y) + 1);
            switch (self.tool) {
                .line => canvas.line(start_x, start_y, end_x, end_y, 0x40d0ff),
                .ellipse => canvas.ellipse(left, top, @intCast(width), @intCast(height), 0x40d0ff),
                .rectangle => {
                    canvas.fill(left, top, @intCast(width), 1, 0x40d0ff);
                    canvas.fill(left, top + @as(i32, @intCast(height)) - 1, @intCast(width), 1, 0x40d0ff);
                    canvas.fill(left, top, 1, @intCast(height), 0x40d0ff);
                    canvas.fill(left + @as(i32, @intCast(width)) - 1, top, 1, @intCast(height), 0x40d0ff);
                },
                else => {},
            }
        }
        canvas.endClip();
        canvas.fill(0, canvas.height - 32, canvas.width, 32, 0x343d4c);
        const summary = std.fmt.bufPrint(&buffer, "{d}x{d} | {d:.0}% | Layer {d}/{d}{s}", .{ self.image_width, self.image_height, self.zoom * 100, self.active_layer + 1, self.layer_count, if (self.dirty) " *" else "" }) catch "";
        canvas.text(8, canvas.height - 12, summary, 0xffffff);
        canvas.text(325, canvas.height - 12, self.status[0..self.status_len], 0xd2dce9);
        if (self.dialog != .none) {
            const width = @max(1, @min(650, canvas.width - 24));
            canvas.fill(12, 118, width, 130, 0x172331);
            const confirm = self.dialog != .open and self.dialog != .save;
            canvas.text(24, 142, if (confirm) "Unsaved changes. Enter: discard, Escape: cancel" else if (self.dialog == .open) "Open path (UTF-8). Enter: open, Escape: cancel" else "Save path (.pzdoc/.png/.ora/...). Enter: save, Escape: cancel", 0xffffff);
            if (!confirm) canvas.text(24, 178, self.path.items, 0x60d4ff);
        }
    }

    fn button(self: *App, canvas: anytype, left: i32, top: i32, width: i32, label: []const u8, selected: bool) void {
        _ = self;
        canvas.fill(left, top, width, 28, if (selected) 0x286997 else 0x465266);
        canvas.text(left + 6, top + 19, label, 0xffffff);
    }

    fn position(self: *App, horizontal: i32, vertical: i32) struct { x: i32, y: i32 } {
        return .{ .x = @intFromFloat(@floor((@as(f64, @floatFromInt(horizontal)) - 16 - self.pan_x) / self.zoom)), .y = @intFromFloat(@floor((@as(f64, @floatFromInt(vertical)) - 122 - self.pan_y) / self.zoom)) };
    }

    pub fn down(self: *App, horizontal: i32, vertical: i32) void {
        if (self.dialog != .none) return;
        if (vertical < 36 and horizontal >= 8) {
            switch (@divTrunc(horizontal - 8, 88)) {
                0 => self.newDocument(),
                1 => self.openDialog(),
                2 => self.saveDialog(),
                3 => self.command("{\"op\":\"undo\"}"),
                4 => self.command("{\"op\":\"redo\"}"),
                5 => self.command("{\"op\":\"add_layer\"}"),
                6 => self.selectLayer(false),
                7 => self.selectLayer(true),
                else => {},
            }
            return;
        }
        if (vertical >= 40 and vertical < 70 and horizontal >= 8) {
            const index: usize = @intCast(@divTrunc(horizontal - 8, 88));
            if (index < 6) self.tool = @fromBackingInt(@intCast(index)) else if (horizontal >= 540 and horizontal < 572) self.diameter = @max(1, self.diameter - 1) else if (horizontal >= 640 and horizontal < 672) self.diameter = @min(256, self.diameter + 1);
            return;
        }
        if (vertical >= 76 and vertical < 102 and horizontal >= 8 and horizontal < 348) {
            self.color = palette[@intCast(@divTrunc(horizontal - 8, 34))];
            return;
        }
        if (vertical < 106) return;
        const point = self.position(horizontal, vertical);
        if (point.x < 0 or point.y < 0 or point.x >= self.image_width or point.y >= self.image_height) return;
        self.start_x = point.x;
        self.start_y = point.y;
        self.last_x = point.x;
        self.last_y = point.y;
        self.dragging = true;
        if (self.tool == .brush or self.tool == .eraser) {
            if (!self.check(api.pz_stroke_begin(self.context, self.color, self.diameter, @intFromBool(self.tool == .eraser)))) {
                self.dragging = false;
                return;
            }
            _ = self.move(horizontal, vertical);
        } else if (self.tool == .fill) self.up(horizontal, vertical);
    }

    pub fn move(self: *App, horizontal: i32, vertical: i32) bool {
        if (!self.dragging) return true;
        const point = self.position(horizontal, vertical);
        self.last_x = point.x;
        self.last_y = point.y;
        if (self.tool == .brush or self.tool == .eraser) {
            if (!self.check(api.pz_stroke_point(self.context, @floatFromInt(point.x), @floatFromInt(point.y), 1))) {
                self.dragging = false;
                return false;
            }
        }
        self.refresh();
        return true;
    }

    pub fn up(self: *App, horizontal: i32, vertical: i32) void {
        if (!self.dragging) return;
        const moved = self.move(horizontal, vertical);
        self.dragging = false;
        if (self.tool == .brush or self.tool == .eraser) {
            if (!moved) {
                _ = api.pz_stroke_end(self.context, 0);
                self.refresh();
                return;
            }
            if (self.check(api.pz_stroke_end(self.context, 1))) self.dirty = true;
        } else {
            var buffer: [512]u8 = undefined;
            const json = if (self.tool == .line)
                std.fmt.bufPrint(&buffer, "{{\"op\":\"line\",\"points\":[{{\"horizontal\":{d},\"vertical\":{d},\"pressure\":1}},{{\"horizontal\":{d},\"vertical\":{d},\"pressure\":1}}],\"diameter\":{d},\"color\":\"#{x:0>8}\"}}", .{ self.start_x, self.start_y, self.last_x, self.last_y, self.diameter, self.color }) catch unreachable
            else blk: {
                const left = @min(self.start_x, self.last_x);
                const top = @min(self.start_y, self.last_y);
                const right = @max(self.start_x, self.last_x) + 1;
                const bottom = @max(self.start_y, self.last_y) + 1;
                break :blk std.fmt.bufPrint(&buffer, "{{\"op\":\"{s}\",\"horizontal\":{d},\"vertical\":{d},\"right\":{d},\"bottom\":{d},\"diameter\":{d},\"color\":\"#{x:0>8}\"}}", .{ if (self.tool == .fill) "flood" else @tagName(self.tool), left, top, right, bottom, self.diameter, self.color }) catch unreachable;
            };
            self.command(json);
        }
        self.refresh();
    }

    pub fn cancelStroke(self: *App) void {
        if (!self.dragging) return;
        self.dragging = false;
        if (self.tool == .brush or self.tool == .eraser) _ = api.pz_stroke_end(self.context, 0);
        self.refresh();
    }

    fn selectLayer(self: *App, next: bool) void {
        self.cancelStroke();
        const index = if (next) @min(self.active_layer + 1, self.layer_count - 1) else self.active_layer -| 1;
        var buffer: [80]u8 = undefined;
        const json = std.fmt.bufPrint(&buffer, "{{\"op\":\"layer\",\"index\":{d}}}", .{index}) catch unreachable;
        if (self.check(api.pz_apply(self.context, json.ptr, json.len, null, 0))) self.refresh();
    }

    fn newDocument(self: *App) void {
        self.cancelStroke();
        if (self.dirty) {
            self.dialog = .confirm_new;
            return;
        }
        self.command("{\"op\":\"new\",\"width\":800,\"height\":600}");
        self.dirty = false;
        self.save_path.clearRetainingCapacity();
        self.pan_x = 0;
        self.pan_y = 0;
    }

    fn openDialog(self: *App) void {
        self.cancelStroke();
        self.dialog = if (self.dirty) .confirm_open else .open;
        self.path.clearRetainingCapacity();
    }

    fn saveDialog(self: *App) void {
        self.cancelStroke();
        self.dialog = .save;
        self.path.clearRetainingCapacity();
        self.path.appendSlice(allocator, if (self.save_path.items.len == 0) "untitled.pzdoc" else self.save_path.items) catch {};
    }

    fn load(self: *App, path: []const u8) !void {
        const data = try std.Io.Dir.cwd().readFileAlloc(self.io, path, allocator, .limited(512 * 1024 * 1024));
        defer allocator.free(data);
        if (!self.check(api.pz_open(self.context, data.ptr, data.len, 0))) return error.OpenFailed;
        self.save_path.clearRetainingCapacity();
        try self.save_path.appendSlice(allocator, path);
        self.dirty = false;
        self.pan_x = 0;
        self.pan_y = 0;
        self.refresh();
        self.tell("Opened");
    }

    fn save(self: *App) !void {
        const extension = std.fs.path.extension(self.path.items);
        if (extension.len < 2) return error.MissingExtension;
        if (!self.check(api.pz_encode(self.context, extension.ptr + 1, extension.len - 1))) return error.EncodeFailed;
        var length: usize = 0;
        const data = api.pz_result(self.context, &length);
        var atomic = try std.Io.Dir.cwd().createFileAtomic(self.io, self.path.items, .{});
        defer atomic.deinit(self.io);
        try atomic.file.writeStreamingAll(self.io, data[0..length]);
        try atomic.replace(self.io);
        self.save_path.clearRetainingCapacity();
        try self.save_path.appendSlice(allocator, self.path.items);
        if (std.ascii.eqlIgnoreCase(extension, ".pzdoc")) self.dirty = false;
        self.tell(if (self.dirty) "Exported; save .pzdoc to preserve editable layers" else "Saved");
    }

    pub fn close(self: *App) void {
        self.cancelStroke();
        if (self.dirty) self.dialog = .confirm_quit else self.quit = true;
    }

    pub fn key(self: *App, key_code: u32, control: bool) void {
        if (key_code == 27) {
            self.dialog = .none;
            self.cancelStroke();
            return;
        }
        if (self.dialog != .none) {
            if (key_code == 8 and (self.dialog == .open or self.dialog == .save) and self.path.items.len != 0) {
                var start = self.path.items.len - 1;
                while (start > 0 and self.path.items[start] & 0xc0 == 0x80) start -= 1;
                self.path.shrinkRetainingCapacity(start);
            }
            if (key_code == 13) {
                switch (self.dialog) {
                    .confirm_new => {
                        self.dirty = false;
                        self.dialog = .none;
                        self.newDocument();
                    },
                    .confirm_open => self.dialog = .open,
                    .confirm_quit => self.quit = true,
                    .open => {
                        self.load(self.path.items) catch |err| {
                            self.tell(@errorName(err));
                            return;
                        };
                        self.dialog = .none;
                    },
                    .save => {
                        self.save() catch |err| {
                            self.tell(@errorName(err));
                            return;
                        };
                        self.dialog = .none;
                    },
                    .none => {},
                }
            }
            return;
        }
        self.cancelStroke();
        if (control) {
            switch (key_code) {
                'N' => self.newDocument(),
                'O' => self.openDialog(),
                'S' => self.saveDialog(),
                'Z' => self.command("{\"op\":\"undo\"}"),
                'Y' => self.command("{\"op\":\"redo\"}"),
                else => {},
            }
        } else switch (key_code) {
            'B' => self.tool = .brush,
            'E' => self.tool = .eraser,
            'L' => self.tool = .line,
            'R' => self.tool = .rectangle,
            'O' => self.tool = .ellipse,
            'F' => self.tool = .fill,
            '[' => self.diameter = @max(1, self.diameter - 1),
            ']' => self.diameter = @min(256, self.diameter + 1),
            '+', '=' => self.zoom = @min(8, self.zoom * 1.25),
            '-' => self.zoom = @max(0.125, self.zoom / 1.25),
            0x100 => self.pan_x += 40,
            0x101 => self.pan_x -= 40,
            0x102 => self.pan_y += 40,
            0x103 => self.pan_y -= 40,
            else => {},
        }
    }

    pub fn character(self: *App, codepoint: u32) void {
        if ((self.dialog != .open and self.dialog != .save) or codepoint < 32 or codepoint > 0x10ffff or self.path.items.len >= 4096) return;
        var encoded: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(@intCast(codepoint), &encoded) catch return;
        self.path.appendSlice(allocator, encoded[0..length]) catch {};
    }
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var app = try App.init(init.io);
    defer app.deinit();
    if (args.len > 1 and std.mem.eql(u8, args[1], "--help")) {
        var buffer: [512]u8 = undefined;
        var stdout = std.Io.File.Writer.init(.stdout(), init.io, &buffer);
        try stdout.interface.writeAll("paint-z-gui [image/project] | --smoke-test | --window-smoke-test\nNative Windows/Linux painting UI. Ctrl+O open, Ctrl+S save, Ctrl+Z/Y undo/redo.\n");
        try stdout.interface.flush();
        return;
    }
    if (args.len > 1 and std.mem.eql(u8, args[1], "--smoke-test")) {
        app.down(26, 132);
        _ = app.move(56, 152);
        if (!app.dragging) return error.SmokeStrokeFailed;
        const preview = try allocator.dupe(u32, app.image);
        defer allocator.free(preview);
        app.up(56, 152);
        if (!std.mem.eql(u32, preview, app.image) or !app.dirty) return error.SmokePreviewMismatch;
        app.command("{\"op\":\"undo\"}");
        if (std.mem.eql(u32, preview, app.image)) return error.SmokeUndoFailed;
        return;
    }
    const window_smoke = args.len > 1 and std.mem.eql(u8, args[1], "--window-smoke-test");
    if (args.len > 1 and !window_smoke) try app.load(args[1]);
    try platform.run(&app, window_smoke);
}

fn testPixel(app: *const App, x: i32, y: i32) u32 {
    return app.image[@as(usize, @intCast(y)) * app.image_width + @as(usize, @intCast(x))];
}

fn testDrag(app: *App, start_x: i32, start_y: i32, end_x: i32, end_y: i32) !struct { before: []u32 } {
    app.down(16 + start_x, 122 + start_y);
    defer app.dragging = false;
    try std.testing.expect(app.dragging);
    const before = try allocator.dupe(u32, app.image);
    errdefer allocator.free(before);
    _ = app.move(16 + end_x, 122 + end_y);
    try std.testing.expectEqualSlices(u32, before, app.image);
    app.up(16 + end_x, 122 + end_y);
    try std.testing.expect(app.dirty);
    try std.testing.expect(!std.mem.eql(u32, before, app.image));
    return .{ .before = before };
}

fn testChanged(before: []const u32, app: *const App, x: i32, y: i32) !void {
    const index = @as(usize, @intCast(y)) * app.image_width + @as(usize, @intCast(x));
    try std.testing.expect(before[index] != app.image[index]);
}

fn testUnchanged(before: []const u32, app: *const App, x: i32, y: i32) !void {
    const index = @as(usize, @intCast(y)) * app.image_width + @as(usize, @intCast(x));
    try std.testing.expectEqual(before[index], app.image[index]);
}

test "native line commits the dragged endpoints in both directions" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.tool = .line;
    app.diameter = 1;
    app.color = palette[2];
    const drag = try testDrag(&app, 20, 10, 4, 30);
    defer allocator.free(drag.before);
    try testChanged(drag.before, &app, 20, 10);
    try testChanged(drag.before, &app, 4, 30);
    try testChanged(drag.before, &app, 12, 20);
    try testUnchanged(drag.before, &app, 4, 10);
    app.command("{\"op\":\"undo\"}");
    try std.testing.expectEqualSlices(u32, drag.before, app.image);
}

test "native rectangle, ellipse, fill and eraser commit their geometry" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.diameter = 1;
    app.color = palette[2];
    app.tool = .rectangle;
    const rectangle = try testDrag(&app, 30, 30, 10, 10);
    defer allocator.free(rectangle.before);
    try testChanged(rectangle.before, &app, 10, 10);
    try testChanged(rectangle.before, &app, 30, 30);
    try testChanged(rectangle.before, &app, 10, 30);
    try testUnchanged(rectangle.before, &app, 20, 20);
    app.command("{\"op\":\"undo\"}");
    try std.testing.expectEqualSlices(u32, rectangle.before, app.image);

    app.tool = .ellipse;
    const ellipse = try testDrag(&app, 10, 10, 50, 40);
    defer allocator.free(ellipse.before);
    try testChanged(ellipse.before, &app, 30, 10);
    try testChanged(ellipse.before, &app, 30, 40);
    try testUnchanged(ellipse.before, &app, 11, 11);
    app.command("{\"op\":\"undo\"}");
    try std.testing.expectEqualSlices(u32, ellipse.before, app.image);

    const before_fill = try allocator.dupe(u32, app.image);
    defer allocator.free(before_fill);
    app.tool = .fill;
    app.down(16 + 25, 122 + 25);
    try testChanged(before_fill, &app, 25, 25);
    try testChanged(before_fill, &app, 0, 0);

    app.tool = .eraser;
    app.diameter = 8;
    app.down(16 + 25, 122 + 25);
    _ = app.move(16 + 25, 122 + 25);
    app.up(16 + 25, 122 + 25);
    try std.testing.expectEqual(before_fill[@as(usize, 25) * app.image_width + 25], testPixel(&app, 25, 25));
}
