const std = @import("std");
const core = @import("paintz");
const frontend = @import("frontend");
const allocator = std.heap.page_allocator;

pub const Context = struct {
    session: frontend.Session,
    output: ?[]u8 = null,
    message: [256:0]u8 = @splat(0),
    stroke: ?Stroke = null,

    fn resetStroke(self: *Context) void {
        if (self.stroke) |*stroke| stroke.deinit();
        self.stroke = null;
    }

    fn fail(self: *Context, err: anyerror) c_int {
        @memset(&self.message, 0);
        const name = @errorName(err);
        @memcpy(self.message[0..@min(name.len, 255)], name[0..@min(name.len, 255)]);
        return 0;
    }

    fn result(self: *Context, data: []u8) c_int {
        if (self.output) |old| allocator.free(old);
        self.output = data;
        self.message[0] = 0;
        return 1;
    }
};

const Stroke = struct {
    draft: frontend.Session,
    coverage: core.tools.StrokeCoverage,
    brush: core.tools.Brush,
    points: std.ArrayList(core.tools.Point) = .empty,
    erase: bool,

    fn deinit(self: *Stroke) void {
        self.coverage.deinit(allocator);
        self.draft.deinit();
        self.points.deinit(allocator);
    }
};

fn bytes(pointer: ?[*]const u8, length: usize) ![]const u8 {
    if (length == 0) return &.{};
    return (pointer orelse return error.NullPointer)[0..length];
}

pub export fn pz_abi_version() u32 {
    return 1;
}

pub export fn pz_version() [*:0]const u8 {
    return @import("build_options").version ++ "";
}

pub export fn pz_create(width: u32, height: u32) ?*Context {
    const context = allocator.create(Context) catch return null;
    context.* = .{ .session = frontend.Session.init(allocator, width, height) catch {
        allocator.destroy(context);
        return null;
    } };
    return context;
}

pub export fn pz_destroy(context: ?*Context) void {
    const self = context orelse return;
    self.resetStroke();
    self.session.deinit();
    if (self.output) |owned| allocator.free(owned);
    allocator.destroy(self);
}

pub export fn pz_error(context: ?*Context) [*:0]const u8 {
    return if (context) |self| &self.message else "NullContext";
}

pub export fn pz_apply(context: ?*Context, json: ?[*]const u8, length: usize, rgba: ?[*]const u8, rgba_length: usize) c_int {
    const self = context orelse return 0;
    const command = bytes(json, length) catch |err| return self.fail(err);
    const pixels = bytes(rgba, rgba_length) catch |err| return self.fail(err);
    self.resetStroke();
    self.session.applyJson(command, pixels) catch |err| return self.fail(err);
    self.message[0] = 0;
    return 1;
}

pub export fn pz_open(context: ?*Context, data: ?[*]const u8, length: usize, as_layers: c_int) c_int {
    const self = context orelse return 0;
    const input = bytes(data, length) catch |err| return self.fail(err);
    self.resetStroke();
    const result = if (as_layers != 0) self.session.importLayers(input) else self.session.open(input);
    result catch |err| return self.fail(err);
    self.message[0] = 0;
    return 1;
}

pub export fn pz_width(context: ?*Context) u32 {
    return if (context) |self| self.session.editor.document.width else 0;
}

pub export fn pz_height(context: ?*Context) u32 {
    return if (context) |self| self.session.editor.document.height else 0;
}

pub export fn pz_render(context: ?*Context) c_int {
    const self = context orelse return 0;
    const session = if (self.stroke) |*stroke| &stroke.draft else &self.session;
    return self.result(session.render(allocator) catch |err| return self.fail(err));
}

pub export fn pz_state(context: ?*Context) c_int {
    const self = context orelse return 0;
    return self.result(self.session.state(allocator) catch |err| return self.fail(err));
}

pub export fn pz_histogram(context: ?*Context) c_int {
    const self = context orelse return 0;
    return self.result(self.session.histogram(allocator) catch |err| return self.fail(err));
}

pub export fn pz_history_thumbnail(context: ?*Context, id: usize) c_int {
    const self = context orelse return 0;
    return self.result(self.session.historyThumbnail(allocator, id) catch |err| return self.fail(err));
}

pub export fn pz_encode(context: ?*Context, extension: ?[*]const u8, length: usize) c_int {
    const self = context orelse return 0;
    const suffix = bytes(extension, length) catch |err| return self.fail(err);
    if (suffix.len == 0 or suffix.len > 16 or std.mem.indexOfScalar(u8, suffix, 0) != null) return self.fail(error.UnsupportedOutput);
    var name: [32]u8 = undefined;
    const path = std.fmt.bufPrint(&name, "image.{s}", .{suffix}) catch |err| return self.fail(err);
    return self.result(core.formats.encode(allocator, self.session.editor.document, path) catch |err| return self.fail(err));
}

pub export fn pz_result(context: ?*Context, length: ?*usize) ?[*]const u8 {
    if (length) |size| size.* = 0;
    const self = context orelse return null;
    const output = self.output orelse return null;
    if (length) |size| size.* = output.len;
    return output.ptr;
}

pub export fn pz_result_clear(context: ?*Context) void {
    const self = context orelse return;
    if (self.output) |owned| allocator.free(owned);
    self.output = null;
}

pub export fn pz_stroke_begin(context: ?*Context, rgba: u32, diameter: f64, erase: c_int) c_int {
    const self = context orelse return 0;
    self.resetStroke();
    const color = core.Color{ .red = @truncate(rgba >> 24), .green = @truncate(rgba >> 16), .blue = @truncate(rgba >> 8), .alpha = @truncate(rgba) };
    const brush: core.tools.Brush = .{ .color = color, .diameter = diameter, .erase = erase != 0 };
    if (!std.math.isFinite(diameter) or diameter <= 0 or diameter > 32768) return self.fail(error.InvalidBrush);
    const document = self.session.editor.document.clone() catch |err| return self.fail(err);
    var draft: frontend.Session = .{ .editor = core.Editor.initWithDocument(document) catch |err| {
        var owned = document;
        owned.deinit();
        return self.fail(err);
    } };
    const target = draft.editor.document.editablePixels() catch |err| {
        draft.deinit();
        return self.fail(err);
    };
    const coverage = core.tools.StrokeCoverage.init(target.*) catch |err| {
        draft.deinit();
        return self.fail(err);
    };
    self.stroke = .{ .draft = draft, .coverage = coverage, .brush = brush, .erase = erase != 0 };
    self.message[0] = 0;
    return 1;
}

pub export fn pz_stroke_point(context: ?*Context, horizontal: f64, vertical: f64, pressure: f64) c_int {
    const self = context orelse return 0;
    const stroke = if (self.stroke) |*value| value else return self.fail(error.NoLiveStroke);
    const point: core.tools.Point = .{ .horizontal = horizontal, .vertical = vertical, .pressure = pressure };
    const document = &stroke.draft.editor.document;
    const offset = document.offset(document.active);
    var local = point;
    local.horizontal -= @floatFromInt(offset.horizontal);
    local.vertical -= @floatFromInt(offset.vertical);
    var selection: ?core.Selection = null;
    defer if (selection) |*mask| mask.deinit();
    if (document.selection) |mask| selection = mask.inLayer(allocator, offset.horizontal, offset.vertical) catch |err| {
        self.resetStroke();
        return self.fail(err);
    };
    var brush = stroke.brush;
    brush.mask = if (selection) |*mask| mask else null;
    stroke.points.append(allocator, point) catch |err| {
        self.resetStroke();
        return self.fail(err);
    };
    _ = stroke.coverage.append(document.activePixels(), self.session.editor.document.layers.items[document.active].pixels, brush, &.{local}) catch |err| {
        self.resetStroke();
        return self.fail(err);
    };
    self.message[0] = 0;
    return 1;
}

pub export fn pz_stroke_end(context: ?*Context, commit: c_int) c_int {
    const self = context orelse return 0;
    const stroke = if (self.stroke) |*value| value else return self.fail(error.NoLiveStroke);
    defer self.resetStroke();
    if (commit != 0 and stroke.points.items.len != 0) {
        var color: [9]u8 = undefined;
        const text = std.fmt.bufPrint(&color, "#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ stroke.brush.color.red, stroke.brush.color.green, stroke.brush.color.blue, stroke.brush.color.alpha }) catch unreachable;
        self.session.apply(.{ .op = if (stroke.erase) .erase else .stroke, .points = stroke.points.items, .color = text, .diameter = stroke.brush.diameter }, &.{}) catch |err| return self.fail(err);
    }
    self.message[0] = 0;
    return 1;
}
