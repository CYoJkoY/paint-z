const std = @import("std");
const builtin = @import("builtin");
const api = @import("paint_z_api");
const icons = @import("icons.zig");
const platform = if (builtin.os.tag == .windows) @import("windows.zig") else @import("linux.zig");
const allocator = std.heap.page_allocator;
const Tool = enum { brush, eraser, line, rectangle, ellipse, fill };
const WorkspaceMode = enum { immersive, studio };
const RecallPanel = enum { none, layers, history, tools, document, colors };
const RadialTrigger = enum { middle, back, forward };
const wheel = [_]struct { icon: icons.Icon, label: []const u8, fallback: []const u8, horizontal: i32, vertical: i32 }{
    .{ .icon = .brush, .label = "画笔", .fallback = "Brush", .horizontal = 0, .vertical = -90 },
    .{ .icon = .eraser, .label = "橡皮", .fallback = "Eraser", .horizontal = 64, .vertical = -64 },
    .{ .icon = .line, .label = "直线", .fallback = "Line", .horizontal = 90, .vertical = 0 },
    .{ .icon = .rectangle, .label = "矩形", .fallback = "Rectangle", .horizontal = 64, .vertical = 64 },
    .{ .icon = .ellipse, .label = "椭圆", .fallback = "Ellipse", .horizontal = 0, .vertical = 90 },
    .{ .icon = .fill, .label = "填充", .fallback = "Fill", .horizontal = -64, .vertical = 64 },
    .{ .icon = .undo, .label = "撤销", .fallback = "Undo", .horizontal = -90, .vertical = 0 },
    .{ .icon = .colors, .label = "颜色", .fallback = "Colors", .horizontal = -64, .vertical = -64 },
};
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
    mode: WorkspaceMode = .immersive,
    panel: RecallPanel = .none,
    panel_pinned: bool = false,
    radial_open: bool = false,
    radial_trigger: RadialTrigger = .middle,
    radial_x: i32 = 0,
    radial_y: i32 = 0,
    radial_origin_x: i32 = 0,
    radial_origin_y: i32 = 0,
    radial_keyboard: ?usize = null,
    pointer_x: i32 = 0,
    pointer_y: i32 = 0,
    viewport_width: i32 = 1100,
    viewport_height: i32 = 820,
    panel_close_at: ?i64 = null,
    panel_hold: bool = false,

    const panel_close_delay_ms: i64 = 220;

    fn init(io: std.Io) !App {
        var self: App = .{ .context = api.pz_create(800, 600) orelse return error.CreateFailed, .io = io };
        self.tell("Immersive | middle mouse: wheel | Q: change trigger | M: studio | F10: pin panel");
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
        if (self.mode == .immersive) {
            self.drawImmersive(canvas);
            return;
        }
        self.drawStudio(canvas);
    }

    fn canvasTop(self: *const App) i32 {
        return if (self.mode == .studio) 122 else 56;
    }

    fn drawImmersive(self: *App, canvas: anytype) void {
        const top = self.canvasTop();
        const clip = self.documentClip();
        canvas.beginClip(clip.left, clip.top, clip.width, clip.height);
        canvas.image(16 + @as(i32, @intFromFloat(self.pan_x)), top + @as(i32, @intFromFloat(self.pan_y)), self.image_width, self.image_height, self.zoom, self.image);
        self.drawLiveOutline(canvas);
        self.drawBrushPreview(canvas);
        canvas.endClip();
        canvas.fill(12, 10, @max(0, @min(304, canvas.width - 24)), 36, 0x343d4c);
        var buffer: [160]u8 = undefined;
        const tool_name = switch (self.tool) {
            .brush => "Brush",
            .eraser => "Eraser",
            .line => "Line",
            .rectangle => "Rectangle",
            .ellipse => "Ellipse",
            .fill => "Fill",
        };
        canvas.text(24, 34, tool_name, 0xffffff);
        canvas.text(92, 34, std.fmt.bufPrint(&buffer, "{d:.0}px", .{self.diameter}) catch "", 0xffffff);
        canvas.fill(154, 14, 54, 28, 0x465266);
        canvas.text(160, 34, "Size -", 0xffffff);
        canvas.fill(212, 14, 58, 28, 0x465266);
        canvas.text(220, 34, "Size +", 0xffffff);
        if (canvas.width >= 360) canvas.text(280, 34, std.fmt.bufPrint(&buffer, "{d:.0}%", .{self.zoom * 100}) catch "", 0xd2dce9);
        if (canvas.width >= 540) {
            canvas.fill(canvas.width - 222, 10, 210, 36, 0x343d4c);
            canvas.text(canvas.width - 212, 34, "C Colors", 0xd2dce9);
            canvas.fill(canvas.width - 144, 18, 20, 20, self.color >> 8);
            canvas.text(canvas.width - 116, 34, "M Studio", 0xd2dce9);
        }
        canvas.fill(0, canvas.height - 28, canvas.width, 28, 0x343d4c);
        const summary = std.fmt.bufPrint(&buffer, "{d} x {d}  |  Layer {d}/{d}{s}  |  Ctrl+Z undo  Ctrl+S save", .{ self.image_width, self.image_height, self.active_layer + 1, self.layer_count, if (self.dirty) " *" else "" }) catch "";
        canvas.text(12, canvas.height - 9, summary, 0xd2dce9);
        if (self.panel != .none) self.drawRecallPanel(canvas);
        if (self.radial_open) self.drawRadial(canvas);
        if (self.dialog != .none) self.drawDialog(canvas);
    }

    fn drawStudio(self: *App, canvas: anytype) void {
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
        const clip = self.documentClip();
        canvas.beginClip(clip.left, clip.top, clip.width, clip.height);
        canvas.image(16 + @as(i32, @intFromFloat(self.pan_x)), 122 + @as(i32, @intFromFloat(self.pan_y)), self.image_width, self.image_height, self.zoom, self.image);
        self.drawLiveOutline(canvas);
        self.drawBrushPreview(canvas);
        canvas.endClip();
        canvas.fill(0, canvas.height - 32, canvas.width, 32, 0x343d4c);
        const summary = std.fmt.bufPrint(&buffer, "{d}x{d} | {d:.0}% | Layer {d}/{d}{s}", .{ self.image_width, self.image_height, self.zoom * 100, self.active_layer + 1, self.layer_count, if (self.dirty) " *" else "" }) catch "";
        canvas.text(8, canvas.height - 12, summary, 0xffffff);
        canvas.text(325, canvas.height - 12, self.status[0..self.status_len], 0xd2dce9);
        self.drawDialog(canvas);
    }

    const LiveOutline = struct {
        start_x: i32,
        start_y: i32,
        end_x: i32,
        end_y: i32,
        left: i32,
        top: i32,
        width: i32,
        height: i32,
    };

    fn liveOutline(self: *const App) ?LiveOutline {
        if (!self.dragging or self.tool == .brush or self.tool == .eraser) return null;
        const canvas_top = self.canvasTop();
        const start_x: i32 = @intFromFloat(16 + self.pan_x + @as(f64, @floatFromInt(self.start_x)) * self.zoom);
        const start_y: i32 = @intFromFloat(@as(f64, @floatFromInt(canvas_top)) + self.pan_y + @as(f64, @floatFromInt(self.start_y)) * self.zoom);
        const end_x: i32 = @intFromFloat(16 + self.pan_x + @as(f64, @floatFromInt(self.last_x)) * self.zoom);
        const end_y: i32 = @intFromFloat(@as(f64, @floatFromInt(canvas_top)) + self.pan_y + @as(f64, @floatFromInt(self.last_y)) * self.zoom);
        return .{
            .start_x = start_x,
            .start_y = start_y,
            .end_x = end_x,
            .end_y = end_y,
            .left = @min(start_x, end_x),
            .top = @min(start_y, end_y),
            .width = @intCast(@max(1, @abs(end_x - start_x) + 1)),
            .height = @intCast(@max(1, @abs(end_y - start_y) + 1)),
        };
    }

    fn drawLiveOutline(self: *const App, canvas: anytype) void {
        const outline = self.liveOutline() orelse return;
        switch (self.tool) {
            .line => canvas.line(outline.start_x, outline.start_y, outline.end_x, outline.end_y, 0x40d0ff),
            .ellipse => canvas.ellipse(outline.left, outline.top, outline.width, outline.height, 0x40d0ff),
            .rectangle => {
                canvas.fill(outline.left, outline.top, outline.width, 1, 0x40d0ff);
                canvas.fill(outline.left, outline.top + outline.height - 1, outline.width, 1, 0x40d0ff);
                canvas.fill(outline.left, outline.top, 1, outline.height, 0x40d0ff);
                canvas.fill(outline.left + outline.width - 1, outline.top, 1, outline.height, 0x40d0ff);
            },
            else => {},
        }
    }

    const BrushPreview = struct {
        left: i32,
        top: i32,
        diameter: i32,
    };

    const DocumentClip = struct {
        left: i32,
        top: i32,
        width: i32,
        height: i32,
    };

    fn documentClip(self: *const App) DocumentClip {
        const image_left = 16 + @as(i32, @intFromFloat(self.pan_x));
        const image_top = self.canvasTop() + @as(i32, @intFromFloat(self.pan_y));
        const image_right = image_left + @as(i32, @intFromFloat(@as(f64, @floatFromInt(self.image_width)) * self.zoom));
        const image_bottom = image_top + @as(i32, @intFromFloat(@as(f64, @floatFromInt(self.image_height)) * self.zoom));
        const viewport_bottom = self.viewport_height - (if (self.mode == .studio) @as(i32, 32) else 28);
        const left = @max(0, image_left);
        const top = @max(self.canvasTop(), image_top);
        const right = @min(self.viewport_width, image_right);
        const bottom = @min(viewport_bottom, image_bottom);
        return .{ .left = left, .top = top, .width = @max(0, right - left), .height = @max(0, bottom - top) };
    }

    fn brushPreview(self: *const App) ?BrushPreview {
        if (self.tool != .brush and self.tool != .eraser) return null;
        if (self.pointer_x < 0 or self.pointer_y < self.canvasTop()) return null;
        const canvas_left = 16.0 + self.pan_x;
        const canvas_top = @as(f64, @floatFromInt(self.canvasTop())) + self.pan_y;
        const canvas_right = canvas_left + @as(f64, @floatFromInt(self.image_width)) * self.zoom;
        const canvas_bottom = canvas_top + @as(f64, @floatFromInt(self.image_height)) * self.zoom;
        if (@as(f64, @floatFromInt(self.pointer_x)) < canvas_left or
            @as(f64, @floatFromInt(self.pointer_y)) < canvas_top or
            @as(f64, @floatFromInt(self.pointer_x)) >= canvas_right or
            @as(f64, @floatFromInt(self.pointer_y)) >= canvas_bottom) return null;
        const diameter = @max(1, @as(i32, @intFromFloat(@round(self.diameter * self.zoom))));
        return .{
            .left = self.pointer_x - @divTrunc(diameter, 2),
            .top = self.pointer_y - @divTrunc(diameter, 2),
            .diameter = diameter,
        };
    }

    fn drawBrushPreview(self: *const App, canvas: anytype) void {
        const preview = self.brushPreview() orelse return;
        canvas.ellipse(preview.left, preview.top, preview.diameter, preview.diameter, 0xffffff);
        if (preview.diameter > 2) canvas.ellipse(preview.left + 1, preview.top + 1, preview.diameter - 2, preview.diameter - 2, 0x40d0ff);
    }

    fn drawDialog(self: *App, canvas: anytype) void {
        if (self.dialog != .none) {
            const width = @max(1, @min(650, canvas.width - 24));
            canvas.fill(12, 118, width, 130, 0x172331);
            const confirm = self.dialog != .open and self.dialog != .save;
            canvas.text(24, 142, if (confirm) "Unsaved changes. Enter: discard, Escape: cancel" else if (self.dialog == .open) "Open path (UTF-8). Enter: open, Escape: cancel" else "Save path (.pzdoc/.png/.ora/...). Enter: save, Escape: cancel", 0xffffff);
            if (!confirm) canvas.text(24, 178, self.path.items, 0x60d4ff);
        }
    }

    fn drawRecallPanel(self: *App, canvas: anytype) void {
        const bounds = self.panelBounds();
        const left = bounds.left;
        const top = bounds.top;
        canvas.fill(left, top, bounds.width, bounds.height, 0x172331);
        const title = switch (self.panel) {
            .layers => "Layers",
            .history => "History",
            .tools => "Tools",
            .document => "Document",
            .colors => "Colors",
            .none => "",
        };
        canvas.text(left + 12, top + 24, title, 0xffffff);
        canvas.text(left + 12, top + 50, if (self.panel_pinned) "F10 unpin" else "F10 pin", 0x91a7bd);
        switch (self.panel) {
            .layers => {
                canvas.text(left + 12, top + 84, "Active layer", 0xd2dce9);
                canvas.text(left + 12, top + 112, "Layer <      Layer >", 0xd2dce9);
                canvas.text(left + 12, top + 140, "+ Add layer", 0xd2dce9);
            },
            .history => {
                canvas.text(left + 12, top + 84, "Undo", 0xd2dce9);
                canvas.text(left + 12, top + 112, "Redo", 0xd2dce9);
            },
            .tools => inline for (std.meta.tags(Tool), 0..) |tool, index| {
                var label: [32]u8 = undefined;
                canvas.text(left + 12, top + 84 + @as(i32, @intCast(index)) * 28, std.fmt.bufPrint(&label, "{s}", .{@tagName(tool)}) catch "", if (self.tool == tool) 0x60d4ff else 0xd2dce9);
            },
            .document => {
                canvas.text(left + 12, top + 84, "New document", 0xd2dce9);
                canvas.text(left + 12, top + 112, "Open", 0xd2dce9);
                canvas.text(left + 12, top + 140, "Save", 0xd2dce9);
            },
            .colors => for (palette, 0..) |color, index| {
                const swatch = paletteSwatch(bounds, index);
                canvas.fill(swatch.left, swatch.top, swatch.size, swatch.size, color >> 8);
            },
            .none => {},
        }
    }

    fn drawRadial(self: *App, canvas: anytype) void {
        const selected = self.radialSelection();
        for (wheel, 0..) |entry, index| {
            const x = self.radial_x + entry.horizontal - 24;
            const y = self.radial_y + entry.vertical - 23;
            const highlighted = selected == index;
            canvas.fill(x, y, 48, 46, if (highlighted) 0x286997 else 0x172331);
            if (highlighted or @backingInt(self.tool) == index) canvas.fill(x, y + 45, 48, 1, 0x83cff2);
            icons.draw(canvas, entry.icon, x + 14, y + 3, 20, 0xffffff);
            canvas.label(x + 7, y + 39, entry.label, if (entry.icon == .rectangle) "Rect" else entry.fallback, 0xffffff);
        }
    }

    fn radialSelection(self: *const App) ?usize {
        if (self.radial_keyboard) |selected| return selected;
        const dx = @as(i64, self.pointer_x) - self.radial_origin_x;
        const dy = @as(i64, self.pointer_y) - self.radial_origin_y;
        if (@abs(dx) < 24 and @abs(dy) < 24 and dx * dx + dy * dy < 24 * 24) return null;
        var best: usize = 0;
        var score: i64 = std.math.minInt(i64);
        for (wheel, 0..) |entry, index| {
            const dot = dx * entry.horizontal + dy * entry.vertical;
            if (dot <= score) continue;
            score = dot;
            best = index;
        }
        return best;
    }

    fn button(self: *App, canvas: anytype, left: i32, top: i32, width: i32, label: []const u8, selected: bool) void {
        _ = self;
        canvas.fill(left, top, width, 28, if (selected) 0x286997 else 0x465266);
        canvas.text(left + 6, top + 19, label, 0xffffff);
    }

    fn position(self: *App, horizontal: i32, vertical: i32) struct { x: i32, y: i32 } {
        return .{ .x = @intFromFloat(@floor((@as(f64, @floatFromInt(horizontal)) - 16 - self.pan_x) / self.zoom)), .y = @intFromFloat(@floor((@as(f64, @floatFromInt(vertical)) - self.canvasTop() - self.pan_y) / self.zoom)) };
    }

    pub fn resize(self: *App, width: i32, height: i32) void {
        self.viewport_width = @max(1, width);
        self.viewport_height = @max(1, height);
    }

    pub fn radialDown(self: *App, trigger: RadialTrigger, horizontal: i32, vertical: i32) void {
        if (self.radial_trigger != trigger or self.radial_open or self.mode != .immersive or self.dialog != .none or self.dragging) return;
        self.beginRadial(horizontal, vertical);
    }

    fn beginRadial(self: *App, horizontal: i32, vertical: i32) void {
        const margin: i32 = 115;
        const minimum_x = @min(margin, @divTrunc(self.viewport_width, 2));
        const minimum_y = @min(margin, @divTrunc(self.viewport_height, 2));
        self.radial_x = std.math.clamp(horizontal, minimum_x, @max(minimum_x, self.viewport_width - minimum_x));
        self.radial_y = std.math.clamp(vertical, minimum_y, @max(minimum_y, self.viewport_height - minimum_y));
        self.radial_origin_x = horizontal;
        self.radial_origin_y = vertical;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        self.radial_open = true;
        self.panel_close_at = null;
    }

    pub fn radialUp(self: *App, trigger: RadialTrigger, horizontal: i32, vertical: i32) void {
        if (self.radial_trigger != trigger or self.radial_keyboard != null) return;
        self.endRadial(horizontal, vertical);
    }

    fn endRadial(self: *App, horizontal: i32, vertical: i32) void {
        if (!self.radial_open) return;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        const selection = self.radialSelection();
        self.radial_open = false;
        self.radial_keyboard = null;
        if (selection) |selected| switch (wheel[selected].icon) {
            .undo => self.command("{\"op\":\"undo\"}"),
            .colors => {
                self.showPersistentPanel(.colors);
                return;
            },
            else => |tool| self.tool = std.meta.stringToEnum(Tool, @tagName(tool)).?,
        };
        self.updatePanelDismissal(horizontal, vertical, self.nowMs());
    }

    fn nowMs(self: *const App) i64 {
        return std.Io.Clock.awake.now(self.io).toMilliseconds();
    }

    pub fn panelDelay(self: *const App) ?u32 {
        const deadline = self.panel_close_at orelse return null;
        return @intCast(@max(0, deadline - self.nowMs()));
    }

    fn expirePanelAt(self: *App, now: i64) bool {
        if (now < (self.panel_close_at orelse return false)) return false;
        self.closePanel();
        return true;
    }

    pub fn expirePanel(self: *App) bool {
        return self.expirePanelAt(self.nowMs());
    }

    pub fn pointerLeft(self: *App) void {
        self.pointer_x = -1;
        self.pointer_y = -1;
        if (!self.dragging and !self.radial_open) self.updatePanelDismissal(-1, -1, self.nowMs());
    }

    fn showPanel(self: *App, panel: RecallPanel) void {
        if (self.panel != panel) self.panel_pinned = false;
        self.panel = panel;
        self.panel_close_at = null;
        self.panel_hold = false;
    }

    fn showPersistentPanel(self: *App, panel: RecallPanel) void {
        self.showPanel(panel);
        self.panel_hold = true;
    }

    fn closePanel(self: *App) void {
        self.showPanel(.none);
    }

    fn panelContains(self: *const App, horizontal: i32, vertical: i32) bool {
        if (self.panel == .none) return false;
        const bounds = self.panelBounds();
        return horizontal >= bounds.left and horizontal < bounds.left + bounds.width and vertical >= bounds.top and vertical < bounds.top + bounds.height;
    }

    fn updatePanelDismissal(self: *App, horizontal: i32, vertical: i32, now: i64) void {
        if (self.panel == .none or self.panel_pinned or self.panel_hold) return;
        if (self.panelContains(horizontal, vertical) or self.edgePanel(horizontal, vertical) == self.panel) {
            self.panel_close_at = null;
            return;
        }
        if (self.panel_close_at == null) self.panel_close_at = now + panel_close_delay_ms;
    }

    fn edgePanel(self: *const App, horizontal: i32, vertical: i32) RecallPanel {
        if (horizontal < 0 or vertical < 0 or horizontal >= self.viewport_width or vertical >= self.viewport_height) return .none;
        return if (horizontal < 8) .layers else if (horizontal >= self.viewport_width - 8) .history else if (vertical < 8) .tools else if (vertical >= self.viewport_height - 8) .document else .none;
    }

    fn panelBounds(self: *const App) struct { left: i32, top: i32, width: i32, height: i32 } {
        const width = @max(1, @min(248, self.viewport_width - 16));
        const top: i32 = if (self.panel == .tools) 52 else 64;
        const height = @max(0, @min(300, self.viewport_height - top - 36));
        return .{
            .left = if (self.panel == .history or self.panel == .colors) @max(0, self.viewport_width - width - 8) else @min(8, self.viewport_width - width),
            .top = if (self.panel == .document) @max(top, self.viewport_height - height - 12) else top,
            .width = width,
            .height = height,
        };
    }

    const PaletteSwatch = struct {
        left: i32,
        top: i32,
        size: i32 = 30,
    };

    fn paletteSwatch(bounds: anytype, index: usize) PaletteSwatch {
        return .{
            .left = bounds.left + 12 + @as(i32, @intCast(index % 5)) * 40,
            .top = bounds.top + 82 + @as(i32, @intCast(index / 5)) * 40,
        };
    }

    fn paletteIndexAt(bounds: anytype, horizontal: i32, vertical: i32) ?usize {
        for (0..palette.len) |index| {
            const swatch = paletteSwatch(bounds, index);
            if (horizontal >= swatch.left and horizontal < swatch.left + swatch.size and
                vertical >= swatch.top and vertical < swatch.top + swatch.size) return index;
        }
        return null;
    }

    pub fn down(self: *App, horizontal: i32, vertical: i32) void {
        if (self.dialog != .none or self.dragging or self.radial_open) return;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        if (self.mode == .immersive and self.panel != .none) {
            const bounds = self.panelBounds();
            if (horizontal >= bounds.left and horizontal < bounds.left + bounds.width and vertical >= bounds.top and vertical < bounds.top + bounds.height) {
                if (self.panel == .colors) {
                    if (paletteIndexAt(bounds, horizontal, vertical)) |index| self.color = palette[index];
                    return;
                }
                if (vertical < bounds.top + 84) return;
                const row = @divTrunc(vertical - bounds.top - 84, 28);
                switch (self.panel) {
                    .layers => if (row == 1) {
                        self.selectLayer(horizontal >= bounds.left + @divTrunc(bounds.width, 2));
                    } else if (row == 2) self.command("{\"op\":\"add_layer\"}"),
                    .history => if (row == 0) self.command("{\"op\":\"undo\"}") else if (row == 1) self.command("{\"op\":\"redo\"}"),
                    .tools => {
                        if (row >= 0 and row < 6) self.tool = @fromBackingInt(@intCast(row));
                    },
                    .document => if (row == 0) self.newDocument() else if (row == 1) self.openDialog() else if (row == 2) self.saveDialog(),
                    .colors => {},
                    .none => {},
                }
                return;
            }
            if (!self.panel_pinned) self.closePanel();
        }
        if (self.mode == .immersive and self.viewport_width >= 540 and vertical < 50 and horizontal >= self.viewport_width - 222 and horizontal < self.viewport_width - 120) {
            self.showPersistentPanel(.colors);
            return;
        }
        if (self.mode == .immersive and self.viewport_width >= 540 and vertical < 50 and horizontal >= self.viewport_width - 120) {
            self.mode = .studio;
            self.closePanel();
            return;
        }
        if (self.mode == .immersive and vertical < 50 and horizontal >= 12 and horizontal < 316) {
            if (horizontal >= 212) {
                self.diameter = @min(256, self.diameter + 1);
            } else if (horizontal >= 154) {
                self.diameter = @max(1, self.diameter - 1);
            } else {
                self.showPanel(.tools);
            }
            return;
        }
        if (self.mode == .studio and vertical < 36 and horizontal >= 8) {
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
        if (self.mode == .studio and vertical >= 40 and vertical < 70 and horizontal >= 8) {
            const index: usize = @intCast(@divTrunc(horizontal - 8, 88));
            if (index < 6) self.tool = @fromBackingInt(@intCast(index)) else if (horizontal >= 540 and horizontal < 572) self.diameter = @max(1, self.diameter - 1) else if (horizontal >= 640 and horizontal < 672) self.diameter = @min(256, self.diameter + 1);
            return;
        }
        if (self.mode == .studio and vertical >= 76 and vertical < 102 and horizontal >= 8 and horizontal < 348) {
            self.color = palette[@intCast(@divTrunc(horizontal - 8, 34))];
            return;
        }
        if (self.mode == .studio and vertical < 106) return;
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
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        if (self.radial_open) return true;
        if (!self.dragging) {
            if (self.mode == .immersive and self.dialog == .none and !self.panel_pinned) {
                if (self.panel == .none) self.showPanel(self.edgePanel(horizontal, vertical)) else self.updatePanelDismissal(horizontal, vertical, self.nowMs());
            }
            return true;
        }
        const point = self.position(horizontal, vertical);
        self.last_x = point.x;
        self.last_y = point.y;
        if (self.tool == .brush or self.tool == .eraser) {
            if (!self.check(api.pz_stroke_point(self.context, @floatFromInt(point.x), @floatFromInt(point.y), 1))) {
                self.dragging = false;
                return false;
            }
        }
        if (self.tool == .brush or self.tool == .eraser) self.refresh();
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
        if (self.radial_open) self.updatePanelDismissal(self.pointer_x, self.pointer_y, self.nowMs());
        self.radial_open = false;
        self.radial_keyboard = null;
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
            if (!self.radial_open and !self.dragging) self.closePanel();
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
        if (self.radial_keyboard) |selected| {
            switch (key_code) {
                0x100, 0x102 => self.radial_keyboard = (selected + wheel.len - 1) % wheel.len,
                0x101, 0x103 => self.radial_keyboard = (selected + 1) % wheel.len,
                13 => self.endRadial(self.pointer_x, self.pointer_y),
                else => {},
            }
            return;
        }
        if (key_code == 0x108 and self.mode == .immersive and !self.dragging and !self.radial_open) {
            self.beginRadial(@divTrunc(self.viewport_width, 2), @divTrunc(self.viewport_height, 2));
            self.radial_keyboard = @backingInt(self.tool);
            return;
        }
        if (key_code == 0x70 and self.panel != .none and !self.dragging and !self.radial_open) {
            self.panel_pinned = !self.panel_pinned;
            self.panel_close_at = null;
            self.updatePanelDismissal(self.pointer_x, self.pointer_y, self.nowMs());
            return;
        }
        if (!control and key_code == 'Q' and self.mode == .immersive and !self.dragging) {
            self.radial_open = false;
            self.radial_trigger = switch (self.radial_trigger) {
                .middle => .back,
                .back => .forward,
                .forward => .middle,
            };
            self.tell(switch (self.radial_trigger) {
                .middle => "Wheel trigger: middle mouse",
                .back => "Wheel trigger: mouse button 4 (back)",
                .forward => "Wheel trigger: mouse button 5 (forward)",
            });
            self.updatePanelDismissal(self.pointer_x, self.pointer_y, self.nowMs());
            return;
        }
        if (!control and key_code == 'M' and !self.dragging) {
            self.radial_open = false;
            self.mode = if (self.mode == .immersive) .studio else .immersive;
            self.closePanel();
            return;
        }
        if (!control and key_code == 'C' and self.mode == .immersive and !self.dragging and !self.radial_open) {
            if (self.panel == .colors) self.closePanel() else self.showPersistentPanel(.colors);
            return;
        }
        if (self.dragging or self.radial_open) return;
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
    const top = app.canvasTop();
    app.down(16 + start_x, top + start_y);
    defer app.dragging = false;
    try std.testing.expect(app.dragging);
    const before = try allocator.dupe(u32, app.image);
    errdefer allocator.free(before);
    _ = app.move(16 + end_x, top + end_y);
    try std.testing.expectEqualSlices(u32, before, app.image);
    app.up(16 + end_x, top + end_y);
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
    app.down(16 + 25, app.canvasTop() + 25);
    try testChanged(before_fill, &app, 25, 25);
    try testChanged(before_fill, &app, 0, 0);

    app.tool = .eraser;
    app.diameter = 8;
    app.down(16 + 25, app.canvasTop() + 25);
    _ = app.move(16 + 25, app.canvasTop() + 25);
    app.up(16 + 25, app.canvasTop() + 25);
    try std.testing.expectEqual(before_fill[@as(usize, 25) * app.image_width + 25], testPixel(&app, 25, 25));
}

test "immersive workspace uses canvas coordinates and keeps edge panels reachable" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    try std.testing.expectEqual(WorkspaceMode.immersive, app.mode);
    app.resize(640, 480);
    _ = app.move(0, 180);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    _ = app.move(80, 100);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    _ = app.move(320, 200);
    const deadline = app.panel_close_at orelse return error.ExpectedDismissal;
    try std.testing.expect(!app.expirePanelAt(deadline - 1));
    _ = app.move(80, 100);
    try std.testing.expect(!app.expirePanelAt(deadline + 1));
    app.pointerLeft();
    try std.testing.expect(app.expirePanelAt(app.panel_close_at orelse return error.ExpectedDismissal));
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    _ = app.move(0, 180);
    app.key(0x70, false);
    _ = app.move(320, 200);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    app.key('M', false);
    try std.testing.expectEqual(WorkspaceMode.studio, app.mode);
    try std.testing.expectEqual(@as(i32, 122), app.canvasTop());
    app.key('M', false);
    try std.testing.expectEqual(@as(i32, 56), app.canvasTop());
}

test "radial palette stays open until explicitly closed" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.radialDown(.middle, 300, 200);
    app.radialUp(.middle, 220, 120);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    try std.testing.expect(app.panel_hold);
    _ = app.move(40, 120);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    try std.testing.expect(app.panel_close_at == null);
    const swatch = App.paletteSwatch(app.panelBounds(), 1);
    app.down(swatch.left + 15, swatch.top + 15);
    try std.testing.expectEqual(palette[1], app.color);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    app.key(27, false);
    try std.testing.expectEqual(RecallPanel.none, app.panel);

    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    _ = app.move(320, 200);
    try std.testing.expect(app.panel_hold);
    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.none, app.panel);

    app.key(0x108, false);
    app.key(0x100, false);
    try std.testing.expect(app.radial_keyboard != null);
    app.key(13, false);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    try std.testing.expect(app.panel_hold);
}

test "brush and eraser previews follow zoomed diameter inside the canvas" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.tool = .brush;
    app.diameter = 8;
    app.zoom = 2;
    _ = app.move(16 + 32, app.canvasTop() + 40);
    const brush = app.brushPreview() orelse return error.ExpectedBrushPreview;
    try std.testing.expectEqual(@as(i32, 16), brush.diameter);
    try std.testing.expectEqual(@as(i32, 40), brush.left);
    try std.testing.expectEqual(@as(i32, app.canvasTop() + 32), brush.top);
    const clip = app.documentClip();
    try std.testing.expectEqual(@as(i32, 16), clip.left);
    try std.testing.expectEqual(@as(i32, app.canvasTop()), clip.top);
    try std.testing.expectEqual(@as(i32, 624), clip.width);
    try std.testing.expectEqual(@as(i32, 396), clip.height);

    _ = app.move(16, app.canvasTop() + 40);
    const edge = app.brushPreview() orelse return error.ExpectedEdgeBrushPreview;
    try std.testing.expect(edge.left < clip.left);
    try std.testing.expect(edge.left + edge.diameter > clip.left);

    app.tool = .eraser;
    const eraser = app.brushPreview() orelse return error.ExpectedEraserPreview;
    try std.testing.expectEqual(@as(i32, 16), eraser.diameter);
    _ = app.move(16 + @as(i32, @intCast(app.image_width)) * 2, app.canvasTop() + 40);
    try std.testing.expect(app.brushPreview() == null);
    app.tool = .line;
    _ = app.move(16 + 32, app.canvasTop() + 40);
    try std.testing.expect(app.brushPreview() == null);
}

test "radial tool selection cancels at center and selects by direction" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.tool = .ellipse;
    app.radialDown(.middle, 4, 4);
    try std.testing.expect(app.radial_open);
    app.radialUp(.middle, 4, 4);
    try std.testing.expectEqual(Tool.ellipse, app.tool);
    try std.testing.expect(!app.radial_open);
    app.radialDown(.middle, 300, 200);
    app.radialUp(.middle, 300, 120);
    try std.testing.expectEqual(Tool.brush, app.tool);
    app.radialDown(.middle, 300, 200);
    app.radialUp(.middle, 380, 120);
    try std.testing.expectEqual(Tool.eraser, app.tool);
    app.mode = .studio;
    app.radialDown(.middle, 300, 200);
    try std.testing.expect(!app.radial_open);
    app.mode = .immersive;
    app.key('Q', false);
    try std.testing.expectEqual(RadialTrigger.back, app.radial_trigger);
    app.radialDown(.middle, 300, 200);
    try std.testing.expect(!app.radial_open);
    app.radialDown(.back, 300, 200);
    try std.testing.expect(app.radial_open);
    app.radialUp(.forward, 220, 200);
    try std.testing.expect(app.radial_open);
    app.radialUp(.back, 220, 280);
    try std.testing.expectEqual(Tool.fill, app.tool);
    app.radialDown(.back, 300, 200);
    app.key('Q', false);
    try std.testing.expectEqual(RadialTrigger.forward, app.radial_trigger);
    try std.testing.expect(!app.radial_open);
    app.radialDown(.forward, 300, 200);
    app.cancelStroke();
    try std.testing.expect(!app.radial_open);
}

test "immersive edge panel bounds remain valid in tiny windows" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(8, 40);
    _ = app.move(0, 20);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    const bounds = app.panelBounds();
    try std.testing.expect(bounds.left >= 0);
    try std.testing.expect(bounds.width >= 1);
    try std.testing.expect(bounds.left + bounds.width <= app.viewport_width);
    app.radialDown(.middle, 0, 0);
    try std.testing.expect(app.radial_open);
    try std.testing.expect(app.radial_x >= 0 and app.radial_x <= app.viewport_width);
    try std.testing.expect(app.radial_y >= 0 and app.radial_y <= app.viewport_height);
    app.radialUp(.middle, 0, 0);
}

test "recall panel actions use visible rows and outside clicks return to canvas" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.tool = .fill;
    _ = app.move(320, 0);
    app.down(20, 136);
    try std.testing.expectEqual(Tool.brush, app.tool);
    try std.testing.expectEqual(RecallPanel.tools, app.panel);
    app.down(300, 200);
    try std.testing.expect(app.dragging);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.up(304, 204);
    try std.testing.expect(app.dirty);
}

test "panel hit testing ends at the visible clipped panel boundary" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 130);
    app.panel = .colors;
    const bounds = app.panelBounds();
    try std.testing.expectEqual(@as(i32, 30), bounds.height);
    try std.testing.expect(bounds.top + bounds.height < 130);
    _ = app.move(bounds.left + 12, bounds.top + bounds.height + 1);
    try std.testing.expect(app.expirePanelAt(app.panel_close_at orelse return error.ExpectedDismissal));
    try std.testing.expectEqual(RecallPanel.none, app.panel);

    app.panel = .colors;
    const bottom = bounds.top + bounds.height;
    app.down(bounds.left + 12, bottom + 1);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    try std.testing.expect(app.dragging);
    try std.testing.expectEqual(palette[0], app.color);
    app.cancelStroke();
}

test "immersive HUD routes colors and studio toggle and live outlines track the canvas" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    try std.testing.expectEqual(@as(i32, 56), app.canvasTop());
    app.down(430, 30);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    app.down(20, 30);
    try std.testing.expectEqual(palette[0], app.color);
    try std.testing.expectEqual(RecallPanel.tools, app.panel);
    app.key('C', false);
    app.key('C', false);

    app.tool = .rectangle;
    app.down(16 + 10, app.canvasTop() + 12);
    _ = app.move(16 + 40, app.canvasTop() + 32);
    const outline = app.liveOutline() orelse return error.ExpectedLiveOutline;
    try std.testing.expectEqual(@as(i32, 56 + 12), outline.top);
    try std.testing.expectEqual(@as(i32, 31), outline.width);
    try std.testing.expectEqual(@as(i32, 21), outline.height);
    app.cancelStroke();
    try std.testing.expect(app.liveOutline() == null);

    app.panel = .layers;
    app.key(0x70, false);
    _ = app.move(320, 200);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    app.key(0x70, false);
    _ = app.move(320, 200);
    try std.testing.expect(app.expirePanelAt(app.panel_close_at orelse return error.ExpectedDismissal));
    try std.testing.expectEqual(RecallPanel.none, app.panel);

    app.down(530, 30);
    try std.testing.expectEqual(WorkspaceMode.studio, app.mode);
    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.key('M', false);
    try std.testing.expectEqual(WorkspaceMode.immersive, app.mode);
    app.tool = .line;
    app.down(16 + 12, app.canvasTop() + 14);
    _ = app.move(16 + 44, app.canvasTop() + 34);
    const studio_line = app.liveOutline() orelse return error.ExpectedLiveOutline;
    try std.testing.expectEqual(@as(i32, 56 + 14), studio_line.start_y);
    try std.testing.expectEqual(@as(i32, 56 + 34), studio_line.end_y);
    app.key('M', false);
    try std.testing.expectEqual(WorkspaceMode.immersive, app.mode);
    app.cancelStroke();
    app.key('M', false);
    try std.testing.expectEqual(@as(i32, 122), app.canvasTop());
    app.cancelStroke();
}

test "narrow immersive HUD avoids overlapping hidden color and studio controls" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(320, 480);
    app.down(150, 30);
    try std.testing.expectEqual(WorkspaceMode.immersive, app.mode);
    try std.testing.expectEqual(RecallPanel.tools, app.panel);
    app.down(250, 30);
    try std.testing.expectEqual(WorkspaceMode.immersive, app.mode);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.key('M', false);
    try std.testing.expectEqual(WorkspaceMode.studio, app.mode);
}

test "edge recall stays suppressed throughout canvas and radial gestures" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.down(40, 100);
    try std.testing.expect(app.dragging);
    _ = app.move(0, 200);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.cancelStroke();
    app.radialDown(.middle, 200, 200);
    _ = app.move(0, 200);
    try std.testing.expect(app.radial_open);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.radialUp(.middle, 0, 200);
}
