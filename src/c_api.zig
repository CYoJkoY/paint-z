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
    edit: core.Edit,
    coverage: core.tools.StrokeCoverage,
    brush: core.tools.Brush,
    tip: core.tools.Tip = undefined,
    offset: struct { horizontal: i32, vertical: i32 },
    selection: ?core.Selection,
    damaged: ?core.tools.Rect = null,

    fn deinit(self: *Stroke) void {
        self.coverage.deinit(allocator);
        if (self.selection) |*selection| selection.deinit();
        self.edit.deinit();
    }
};

const StrokeStyle = enum(c_int) { round, soft, flat, pencil, eraser, dodge, burn };
const StrokeSample = extern struct { horizontal: f64, vertical: f64, pressure: f64 };
const StrokeRegion = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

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

pub export fn pz_snapshot(context: ?*Context) ?*Context {
    const self = context orelse return null;
    const document = self.session.editor.document.clone() catch |err| {
        _ = self.fail(err);
        return null;
    };
    const editor = core.Editor.initWithDocument(document) catch |err| {
        _ = self.fail(err);
        return null;
    };
    const copy = allocator.create(Context) catch {
        var owned = editor;
        owned.deinit();
        _ = self.fail(error.OutOfMemory);
        return null;
    };
    copy.* = .{ .session = .{ .editor = editor } };
    return copy;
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
    if (self.stroke) |*stroke| {
        var pixels = stroke.edit.document.composite() catch |err| return self.fail(err);
        defer pixels.deinit();
        return self.result(frontend.surfaceToRgba(allocator, pixels) catch |err| return self.fail(err));
    }
    return self.result(self.session.render(allocator) catch |err| return self.fail(err));
}

pub export fn pz_render_region(context: ?*Context, region: StrokeRegion) c_int {
    const self = context orelse return 0;
    const document = if (self.stroke) |*stroke| &stroke.edit.document else &self.session.editor.document;
    if (region.right <= region.left or region.bottom <= region.top) return self.fail(error.InvalidRegion);
    var pixels = document.compositeRegion(.{ .left = region.left, .top = region.top, .right = region.right, .bottom = region.bottom }) catch |err| return self.fail(err);
    defer pixels.deinit();
    const width: usize = @intCast(region.right - region.left);
    const height: usize = @intCast(region.bottom - region.top);
    const output = allocator.alloc(u8, width * height * 4) catch |err| return self.fail(err);
    for (0..height) |row| for (0..width) |column| {
        const color = pixels.get(region.left + @as(i32, @intCast(column)), region.top + @as(i32, @intCast(row)));
        const offset = (row * width + column) * 4;
        output[offset..][0..4].* = .{ color.red, color.green, color.blue, color.alpha };
    };
    return self.result(output);
}

pub export fn pz_layer_revision(context: ?*Context, index: usize) u64 {
    const self = context orelse return 0;
    const document = &self.session.editor.document;
    if (index >= document.layers.items.len) return 0;
    const layer = document.layers.items[index];
    var hash = std.hash.Wyhash.init(layer.id);
    const first = if (layer.group) 0 else index;
    const last = if (layer.group) document.layers.items.len else index + 1;
    for (document.layers.items[first..last]) |item| {
        const revision = item.pixels.revision();
        hash.update(std.mem.asBytes(&revision));
        hash.update(std.mem.asBytes(&item.id));
        hash.update(std.mem.asBytes(&item.offset_x));
        hash.update(std.mem.asBytes(&item.offset_y));
        hash.update(std.mem.asBytes(&item.visible));
        hash.update(std.mem.asBytes(&item.opacity));
        hash.update(std.mem.asBytes(&item.mode));
        hash.update(std.mem.asBytes(&item.group));
        hash.update(std.mem.asBytes(&item.clipping));
        hash.update(std.mem.asBytes(&item.frame));
        const parent = item.parent orelse std.math.maxInt(u32);
        hash.update(std.mem.asBytes(&parent));
    }
    return hash.final() | 1;
}

pub export fn pz_selection_region(context: ?*Context, region: StrokeRegion, coverage: ?[*]u8, length: usize) c_int {
    const self = context orelse return 0;
    const document = &self.session.editor.document;
    const selection = document.selection orelse return self.fail(error.NoSelection);
    if (region.left < 0 or region.top < 0 or region.right <= region.left or region.bottom <= region.top or region.right > document.width or region.bottom > document.height) return self.fail(error.InvalidRegion);
    const width: usize = @intCast(region.right - region.left);
    const height: usize = @intCast(region.bottom - region.top);
    if (coverage == null or length != width * height) return self.fail(error.InvalidLength);
    for (0..height) |row| for (0..width) |column| {
        coverage.?[row * width + column] = selection.mask.get(region.left + @as(i32, @intCast(column)), region.top + @as(i32, @intCast(row))).alpha;
    };
    return 1;
}

pub export fn pz_render_view(context: ?*Context, region: StrokeRegion, step: u32, frame: i32) c_int {
    const self = context orelse return 0;
    const document = if (self.stroke) |*stroke| &stroke.edit.document else &self.session.editor.document;
    if (step == 0 or step > 64 or region.left < 0 or region.top < 0 or region.right > document.width or region.bottom > document.height or region.right <= region.left or region.bottom <= region.top or frame < -1) return self.fail(error.InvalidRegion);
    const source_width: usize = @intCast(region.right - region.left);
    const source_height: usize = @intCast(region.bottom - region.top);
    const width = std.math.divCeil(usize, source_width, step) catch unreachable;
    const height = std.math.divCeil(usize, source_height, step) catch unreachable;
    if (width * height > 4 * 1024 * 1024) return self.fail(error.ViewTooLarge);
    const output = allocator.alloc(u8, width * height * 4) catch |err| return self.fail(err);
    var first: usize = 0;
    while (first < height) {
        const last = @min(height, first + @max(1, 64 / step));
        const strip: core.tools.Rect = .{ .left = region.left, .right = region.right, .top = region.top + @as(i32, @intCast(first * step)), .bottom = region.top + @as(i32, @intCast(@min(source_height, last * step))) };
        var pixels = (if (frame < 0) document.compositeRegion(strip) else document.compositeFrameRegion(@intCast(frame), strip)) catch |err| {
            allocator.free(output);
            return self.fail(err);
        };
        defer pixels.deinit();
        for (first..last) |row| for (0..width) |column| {
            var sums: [4]u64 = @splat(0);
            const bottom = @min(source_height, (row + 1) * step);
            const right = @min(source_width, (column + 1) * step);
            const count = (bottom - row * step) * (right - column * step);
            for (row * step..bottom) |vertical| for (column * step..right) |horizontal| {
                const color = pixels.get(region.left + @as(i32, @intCast(horizontal)), region.top + @as(i32, @intCast(vertical)));
                sums[0] += @as(u64, color.red) * color.alpha;
                sums[1] += @as(u64, color.green) * color.alpha;
                sums[2] += @as(u64, color.blue) * color.alpha;
                sums[3] += color.alpha;
            };
            const offset = (row * width + column) * 4;
            for (0..3) |channel| output[offset + channel] = if (sums[3] == 0) 0 else @intCast((sums[channel] + sums[3] / 2) / sums[3]);
            output[offset + 3] = @intCast((sums[3] + count / 2) / count);
        };
        first = last;
    }
    return self.result(output);
}

pub export fn pz_selection_view(context: ?*Context, region: StrokeRegion, step: u32, coverage: ?[*]u8, length: usize) c_int {
    const self = context orelse return 0;
    const document = &self.session.editor.document;
    const selection = document.selection orelse return self.fail(error.NoSelection);
    if (step == 0 or step > 64 or region.left < 0 or region.top < 0 or region.right > document.width or region.bottom > document.height or region.right <= region.left or region.bottom <= region.top) return self.fail(error.InvalidRegion);
    const width = std.math.divCeil(usize, @intCast(region.right - region.left), step) catch unreachable;
    const height = std.math.divCeil(usize, @intCast(region.bottom - region.top), step) catch unreachable;
    if (coverage == null or length != width * height) return self.fail(error.InvalidLength);
    for (0..height) |row| for (0..width) |column| {
        const horizontal = @min(region.right - 1, region.left + @as(i32, @intCast(column * step + step / 2)));
        const vertical = @min(region.bottom - 1, region.top + @as(i32, @intCast(row * step + step / 2)));
        coverage.?[row * width + column] = selection.mask.get(horizontal, vertical).alpha;
    };
    return 1;
}

pub export fn pz_sample_rgba(context: ?*Context, horizontal: i32, vertical: i32, rgba: ?*u32) c_int {
    const self = context orelse return 0;
    const output = rgba orelse return self.fail(error.NullPointer);
    const document = &self.session.editor.document;
    if (horizontal < 0 or vertical < 0 or horizontal >= document.width or vertical >= document.height) return self.fail(error.InvalidCoordinate);
    var pixels = document.compositeRegion(.{ .left = horizontal, .top = vertical, .right = horizontal + 1, .bottom = vertical + 1 }) catch |err| return self.fail(err);
    defer pixels.deinit();
    const pixel = pixels.get(horizontal, vertical);
    output.* = @as(u32, pixel.red) << 24 | @as(u32, pixel.green) << 16 | @as(u32, pixel.blue) << 8 | pixel.alpha;
    self.message[0] = 0;
    return 1;
}

pub export fn pz_sample_active_rgba(context: ?*Context, horizontal: i32, vertical: i32, rgba: ?*u32) c_int {
    const self = context orelse return 0;
    const output = rgba orelse return self.fail(error.NullPointer);
    const document = &self.session.editor.document;
    if (horizontal < 0 or vertical < 0 or horizontal >= document.width or vertical >= document.height) return self.fail(error.InvalidCoordinate);
    var pixels = document.samplingSurface(false) catch |err| return self.fail(err);
    defer pixels.deinit();
    const pixel = pixels.get(horizontal, vertical);
    output.* = @as(u32, pixel.red) << 24 | @as(u32, pixel.green) << 16 | @as(u32, pixel.blue) << 8 | pixel.alpha;
    self.message[0] = 0;
    return 1;
}

pub export fn pz_selection_mask(context: ?*Context, coverage: ?[*]u8, length: usize) c_int {
    const self = context orelse return 0;
    const document = &self.session.editor.document;
    const selection = document.selection orelse return self.fail(error.NoSelection);
    if (coverage == null or length != @as(usize, document.width) * document.height) return self.fail(error.InvalidLength);
    selection.mask.copyAlpha(coverage.?[0..length]);
    self.message[0] = 0;
    return 1;
}

pub export fn pz_state(context: ?*Context) c_int {
    const self = context orelse return 0;
    return self.result(self.session.state(allocator) catch |err| return self.fail(err));
}

pub export fn pz_workspace_state(context: ?*Context) c_int {
    const self = context orelse return 0;
    return self.result(self.session.stateWithPreviews(allocator, false) catch |err| return self.fail(err));
}

pub export fn pz_render_frame(context: ?*Context, frame: usize) c_int {
    const self = context orelse return 0;
    var pixels = self.session.editor.document.compositeFrame(frame) catch |err| return self.fail(err);
    defer pixels.deinit();
    return self.result(frontend.surfaceToRgba(allocator, pixels) catch |err| return self.fail(err));
}

pub export fn pz_layer_thumbnail(context: ?*Context, index: usize, width: *u32, height: *u32) c_int {
    return pz_layer_thumbnail_sized(context, index, 32, width, height);
}

pub export fn pz_layer_thumbnail_sized(context: ?*Context, index: usize, maximum: u32, width: *u32, height: *u32) c_int {
    const self = context orelse return 0;
    if (maximum == 0 or maximum > 256) return self.fail(error.InvalidDimensions);
    const document = self.session.editor.document;
    if (index >= document.layers.items.len) return self.fail(error.InvalidLayer);
    const layer = document.layers.items[index];
    var group = if (layer.group) document.compositeGroupContents(index) catch |err| return self.fail(err) else null;
    defer if (group) |*pixels| pixels.deinit();
    var thumbnail = core.transform.thumbnail(group orelse layer.pixels, maximum) catch |err| return self.fail(err);
    defer thumbnail.deinit();
    const rgba = frontend.surfaceToRgba(allocator, thumbnail) catch |err| return self.fail(err);
    width.* = thumbnail.width;
    height.* = thumbnail.height;
    return self.result(rgba);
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
    return encode(context, extension, length, false);
}

pub export fn pz_encode_layer(context: ?*Context, extension: ?[*]const u8, length: usize) c_int {
    return encode(context, extension, length, true);
}

fn encode(context: ?*Context, extension: ?[*]const u8, length: usize, layer_only: bool) c_int {
    const self = context orelse return 0;
    const suffix = bytes(extension, length) catch |err| return self.fail(err);
    if (suffix.len == 0 or suffix.len > 16 or std.mem.indexOfScalar(u8, suffix, 0) != null) return self.fail(error.UnsupportedOutput);
    var name: [32]u8 = undefined;
    const path = std.fmt.bufPrint(&name, "image.{s}", .{suffix}) catch |err| return self.fail(err);
    const document = self.session.editor.document;
    if (!layer_only) return self.result(core.formats.encode(allocator, document, path) catch |err| return self.fail(err));
    var isolated = core.Document.init(allocator, document.width, document.height) catch |err| return self.fail(err);
    defer isolated.deinit();
    const pixels = document.samplingSurface(false) catch |err| return self.fail(err);
    isolated.activePixels().deinit();
    isolated.activePixels().* = pixels;
    if (document.vector) |vector| {
        if (vector.layer_id == document.layers.items[document.active].id) {
            isolated.layers.items[0].locked = true;
            isolated.setVector(isolated.layers.items[0].id, vector.bytes) catch |err| return self.fail(err);
        }
    }
    return self.result(core.formats.encode(allocator, isolated, path) catch |err| return self.fail(err));
}

pub export fn pz_copy_png(context: ?*Context) c_int {
    const self = context orelse return 0;
    var pixels = self.session.copyPixels() catch |err| return self.fail(err);
    defer pixels.deinit();
    return self.result(core.codec.encodePng(allocator, pixels) catch |err| return self.fail(err));
}

pub export fn pz_paste_image(context: ?*Context, data: ?[*]const u8, length: usize) c_int {
    const self = context orelse return 0;
    if (length > 256 * 1024 * 1024) return self.fail(error.FileTooLarge);
    const input = bytes(data, length) catch |err| return self.fail(err);
    var pixels = (if (std.mem.startsWith(u8, input, "BM")) core.codec.decodeBmp(allocator, input) else core.codec.decodePng(allocator, input)) catch |err| return self.fail(err);
    defer pixels.deinit();
    self.resetStroke();
    self.session.pastePixels(pixels) catch |err| return self.fail(err);
    self.message[0] = 0;
    return 1;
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
    return beginStroke(context orelse return 0, rgba, diameter, if (erase != 0) .eraser else .round);
}

pub export fn pz_stroke_begin_styled(context: ?*Context, rgba: u32, diameter: f64, style: c_int) c_int {
    const self = context orelse return 0;
    return beginStroke(self, rgba, diameter, std.enums.fromInt(StrokeStyle, style) orelse return self.fail(error.InvalidBrush));
}

pub export fn pz_stroke_begin_tip(context: ?*Context, rgba: u32, diameter: f64, alpha: ?[*]const u8, length: usize, spacing: u16) c_int {
    const self = context orelse return 0;
    if (alpha == null or length != @sizeOf(core.tools.Tip) or spacing == 0 or spacing > 1000) return self.fail(error.InvalidBrush);
    if (beginStroke(self, rgba, diameter, .round) == 0) return 0;
    const stroke = &self.stroke.?;
    @memcpy(&stroke.tip, alpha.?[0..length]);
    stroke.brush.tip = &stroke.tip;
    stroke.brush.spacing = spacing;
    return 1;
}

pub export fn pz_stroke_parameters(context: ?*Context, hardness: f64, spacing: u16, strength: f64) c_int {
    const self = context orelse return 0;
    if (!(hardness >= 0 and hardness <= 1) or spacing == 0 or spacing > 1000 or !(strength >= 0 and strength <= 1)) return self.fail(error.InvalidBrush);
    const stroke = if (self.stroke) |*value| value else return self.fail(error.NoLiveStroke);
    stroke.brush.hardness = hardness;
    stroke.brush.spacing = spacing;
    if (stroke.brush.tone) |*tone| tone.strength = strength;
    return 1;
}

fn beginStroke(self: *Context, rgba: u32, diameter: f64, style: StrokeStyle) c_int {
    self.resetStroke();
    if (!std.math.isFinite(diameter) or diameter <= 0 or diameter > 32768) return self.fail(error.InvalidBrush);
    self.stroke = startStroke(self, rgba, diameter, style) catch |err| return self.fail(err);
    self.message[0] = 0;
    return 1;
}

fn startStroke(self: *Context, rgba: u32, diameter: f64, style: StrokeStyle) !Stroke {
    var edit = try self.session.editor.begin(switch (style) {
        .pencil => "pencil",
        .eraser => "erase",
        .dodge => "dodge",
        .burn => "burn",
        else => "stroke",
    });
    errdefer edit.deinit();
    const target = try edit.document.editablePixels();
    const offset = edit.document.offset(edit.document.active);
    var selection: ?core.Selection = null;
    errdefer if (selection) |*mask| mask.deinit();
    if (edit.document.selection) |mask| {
        if (offset.horizontal != 0 or offset.vertical != 0) selection = try mask.inLayer(allocator, offset.horizontal, offset.vertical);
    }
    return .{
        .edit = edit,
        .coverage = try core.tools.StrokeCoverage.init(target.*),
        .offset = .{ .horizontal = offset.horizontal, .vertical = offset.vertical },
        .selection = selection,
        .brush = .{
            .color = .{ .red = @truncate(rgba >> 24), .green = @truncate(rgba >> 16), .blue = @truncate(rgba >> 8), .alpha = @truncate(rgba) },
            .diameter = diameter,
            .hardness = if (style == .soft or style == .dodge or style == .burn) 0.15 else 1,
            .tone = switch (style) {
                .dodge => .{ .mode = .dodge },
                .burn => .{ .mode = .burn },
                else => null,
            },
            .nib_aspect = if (style == .flat) 0.4 else 1,
            .erase = style == .eraser,
            .pixelated = style == .pencil,
        },
    };
}

pub export fn pz_stroke_point(context: ?*Context, horizontal: f64, vertical: f64, pressure: f64) c_int {
    return strokePoints(context orelse return 0, &.{.{ .horizontal = horizontal, .vertical = vertical, .pressure = pressure }});
}

pub export fn pz_stroke_points(context: ?*Context, samples: ?[*]const StrokeSample, count: usize) c_int {
    const self = context orelse return 0;
    return strokePoints(self, if (count == 0) &.{} else (samples orelse return self.fail(error.NullPointer))[0..count]);
}

fn strokePoints(self: *Context, points: []const StrokeSample) c_int {
    const stroke = if (self.stroke) |*value| value else return self.fail(error.NoLiveStroke);
    const document = &stroke.edit.document;
    const offset = stroke.offset;
    var brush = stroke.brush;
    brush.mask = if (stroke.selection) |*mask| mask else if (document.selection) |*mask| mask else null;
    const base = self.session.editor.document.layers.items[document.active].pixels;
    var local: [32]core.tools.Point = undefined;
    var rest = points;
    while (rest.len > 0) {
        const batch = local[0..@min(local.len, rest.len)];
        for (batch, rest[0..batch.len]) |*destination, point| destination.* = .{
            .horizontal = point.horizontal - @as(f64, @floatFromInt(offset.horizontal)),
            .vertical = point.vertical - @as(f64, @floatFromInt(offset.vertical)),
            .pressure = point.pressure,
        };
        const dirty = stroke.coverage.append(document.activePixels(), base, brush, batch) catch |err| {
            self.resetStroke();
            return self.fail(err);
        };
        if (dirty) |rect| {
            const translated: core.tools.Rect = .{
                .left = @max(0, rect.left +| offset.horizontal),
                .top = @max(0, rect.top +| offset.vertical),
                .right = @min(@as(i32, @intCast(document.width)), rect.right +| offset.horizontal),
                .bottom = @min(@as(i32, @intCast(document.height)), rect.bottom +| offset.vertical),
            };
            if (translated.right > translated.left and translated.bottom > translated.top) {
                stroke.damaged = if (stroke.damaged) |previous| previous.joined(translated) else translated;
            }
        }
        rest = rest[batch.len..];
    }
    self.message[0] = 0;
    return 1;
}

pub export fn pz_stroke_preview(context: ?*Context, output: ?*StrokeRegion) c_int {
    const self = context orelse return 0;
    const rectangle = output orelse return self.fail(error.NullPointer);
    rectangle.* = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    const stroke = if (self.stroke) |*value| value else return self.fail(error.NoLiveStroke);
    const region = stroke.damaged orelse {
        self.message[0] = 0;
        return 1;
    };
    var pixels = stroke.edit.document.compositeRegion(region) catch |err| return self.fail(err);
    defer pixels.deinit();
    const width: usize = @intCast(region.right - region.left);
    const height: usize = @intCast(region.bottom - region.top);
    const rgba = allocator.alloc(u8, width * height * 4) catch |err| return self.fail(err);
    frontend.writeRgbaRegion(pixels, @intCast(region.left), @intCast(region.top), @intCast(region.right), @intCast(region.bottom), rgba);
    stroke.damaged = null;
    rectangle.* = .{ .left = region.left, .top = region.top, .right = region.right, .bottom = region.bottom };
    return self.result(rgba);
}

pub export fn pz_stroke_damage(context: ?*Context, output: ?*StrokeRegion) c_int {
    const self = context orelse return 0;
    const rectangle = output orelse return self.fail(error.NullPointer);
    const stroke = if (self.stroke) |*value| value else return self.fail(error.NoLiveStroke);
    rectangle.* = if (stroke.damaged) |region| .{ .left = region.left, .top = region.top, .right = region.right, .bottom = region.bottom } else .{ .left = 0, .top = 0, .right = 0, .bottom = 0 };
    stroke.damaged = null;
    return 1;
}

pub export fn pz_stroke_end(context: ?*Context, commit: c_int) c_int {
    const self = context orelse return 0;
    const stroke = if (self.stroke) |*value| value else return self.fail(error.NoLiveStroke);
    defer self.resetStroke();
    if (commit != 0 and stroke.coverage.count != 0) stroke.edit.commit() catch |err| return self.fail(err);
    self.message[0] = 0;
    return 1;
}
