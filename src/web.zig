const std = @import("std");
const frontend = @import("frontend");
const core = @import("paintz");
const allocator = std.heap.wasm_allocator;
var output: ?[]u8 = null;
var histogram_cache: ?[]u8 = null;
const max_documents = 32;
var sessions: [max_documents]?frontend.Session = @splat(null);
var active_index: usize = 0;

fn replaceOutput(bytes: []u8) void {
    if (output) |old| allocator.free(old);
    output = bytes;
}

fn invalidateHistogram() void {
    if (histogram_cache) |bytes| allocator.free(bytes);
    histogram_cache = null;
}

fn failure(err: anyerror) u32 {
    replaceOutput(allocator.dupe(u8, @errorName(err)) catch return 0);
    return 0;
}

fn current() !*frontend.Session {
    const slot = &sessions[active_index];
    if (slot.* == null) slot.* = try frontend.Session.init(allocator, 800, 600);
    return &slot.*.?;
}

export fn pz_alloc(length: usize) usize {
    const bytes = allocator.alloc(u8, length) catch return 0;
    return @intFromPtr(bytes.ptr);
}

export fn pz_free(pointer: usize, length: usize) void {
    if (pointer != 0) allocator.free(@as([*]u8, @ptrFromInt(pointer))[0..length]);
}

fn input(pointer: usize, length: usize) []const u8 {
    if (length == 0) return &.{};
    return @as([*]const u8, @ptrFromInt(pointer))[0..length];
}

export fn pz_apply(pointer: usize, length: usize, rgba_pointer: usize, rgba_length: usize) u32 {
    const active = current() catch |err| return failure(err);
    invalidateHistogram();
    active.applyJson(input(pointer, length), input(rgba_pointer, rgba_length)) catch |err| return failure(err);
    return 1;
}

export fn pz_document_limit() usize {
    return sessions.len;
}

export fn pz_max_pixels() usize {
    return core.surface.max_pixels;
}

fn selectDocument(index: usize, bytes: []const u8) !void {
    if (index >= sessions.len) return error.InvalidDocument;
    if (sessions[index] == null) {
        var next = try frontend.Session.init(allocator, 1, 1);
        errdefer next.deinit();
        if (bytes.len != 0) try next.open(bytes);
        sessions[index] = next;
    } else if (bytes.len != 0) return error.DocumentAlreadyOpen;
    if (index == active_index) return;
    if (sessions[active_index]) |*previous| {
        sessions[index].?.clipboard = previous.clipboard;
        previous.clipboard = null;
    }
    active_index = index;
    invalidateHistogram();
}

export fn pz_select(index: usize, pointer: usize, length: usize) u32 {
    selectDocument(index, input(pointer, length)) catch |err| return failure(err);
    return 1;
}

export fn pz_close(index: usize) u32 {
    if (index >= sessions.len or index == active_index) return failure(error.InvalidDocument);
    if (sessions[index]) |*item| item.deinit();
    sessions[index] = null;
    return 1;
}

export fn pz_snapshot(index: usize) u32 {
    if (index >= sessions.len or sessions[index] == null) return failure(error.InvalidDocument);
    replaceOutput(core.project.encode(allocator, sessions[index].?.editor.document) catch |err| return failure(err));
    return 1;
}

export fn pz_open(pointer: usize, length: usize) u32 {
    const active = current() catch |err| return failure(err);
    invalidateHistogram();
    active.open(input(pointer, length)) catch |err| return failure(err);
    return 1;
}

export fn pz_import_layers(pointer: usize, length: usize) u32 {
    const active = current() catch |err| return failure(err);
    invalidateHistogram();
    active.importLayers(input(pointer, length)) catch |err| return failure(err);
    return 1;
}

export fn pz_open_preview_snapshot(pointer: usize, length: usize) u32 {
    const active = current() catch |err| return failure(err);
    invalidateHistogram();
    active.open(input(pointer, length)) catch |err| return failure(err);
    return 1;
}

fn previewSession(document: core.Document) !frontend.Session {
    var preview = try frontend.Session.init(allocator, 1, 1);
    errdefer preview.deinit();
    var snapshot = try document.clone();
    errdefer snapshot.deinit();
    try preview.editor.replaceDocument(snapshot);
    return preview;
}

export fn pz_preview(pointer: usize, length: usize, rgba_pointer: usize, rgba_length: usize) u32 {
    const active = current() catch |err| return failure(err);
    var preview = previewSession(active.editor.document) catch |err| return failure(err);
    defer preview.deinit();
    preview.applyJson(input(pointer, length), input(rgba_pointer, rgba_length)) catch |err| return failure(err);
    replaceOutput(preview.render(allocator) catch |err| return failure(err));
    return 1;
}

fn strokePatch(document: core.Document, json: []const u8) ![]u8 {
    const parsed = try std.json.parseFromSlice(frontend.Command, allocator, json, .{});
    defer parsed.deinit();
    switch (parsed.value.op) {
        .stroke, .pencil, .erase, .line => {},
        else => return error.UnsupportedPreviewPatch,
    }
    var preview = try previewSession(document);
    defer preview.deinit();
    try preview.apply(parsed.value, &.{});

    const before = document.layers.items[document.active].pixels;
    const after = preview.editor.document.activePixels().*;
    const offset = document.offset(document.active);
    const tile_side = core.surface.tile_side;
    const canvas_width: i32 = @intCast(document.width);
    const canvas_height: i32 = @intCast(document.height);
    var left = canvas_width;
    var top = canvas_height;
    var right: i32 = 0;
    var bottom: i32 = 0;
    for (before.tiles, after.tiles, 0..) |previous, next, index| {
        if (previous == next) continue;
        const tile_left: i32 = @intCast(index % before.columns * tile_side);
        const tile_top: i32 = @intCast(index / before.columns * tile_side);
        const start_x = @max(0, tile_left +| offset.horizontal);
        const start_y = @max(0, tile_top +| offset.vertical);
        const end_x = @min(canvas_width, @min(canvas_width, tile_left + tile_side) +| offset.horizontal);
        const end_y = @min(canvas_height, @min(canvas_height, tile_top + tile_side) +| offset.vertical);
        if (end_x <= start_x or end_y <= start_y) continue;
        left = @min(left, start_x);
        top = @min(top, start_y);
        right = @max(right, end_x);
        bottom = @max(bottom, end_y);
    }
    if (right == 0) {
        left = 0;
        top = 0;
    }
    const width: usize = @intCast(right - left);
    const height: usize = @intCast(bottom - top);
    const bytes = try allocator.alloc(u8, 16 + width * height * 4);
    errdefer allocator.free(bytes);
    std.mem.writeInt(u32, bytes[0..4], @intCast(left), .little);
    std.mem.writeInt(u32, bytes[4..8], @intCast(top), .little);
    std.mem.writeInt(u32, bytes[8..12], @intCast(width), .little);
    std.mem.writeInt(u32, bytes[12..16], @intCast(height), .little);
    if (width != 0) {
        var composite = try preview.editor.document.compositeRegion(.{ .left = left, .top = top, .right = right, .bottom = bottom });
        defer composite.deinit();
        frontend.writeRgbaRegion(composite, @intCast(left), @intCast(top), @intCast(right), @intCast(bottom), bytes[16..]);
    }
    return bytes;
}

export fn pz_preview_stroke_patch(pointer: usize, length: usize) u32 {
    const active = current() catch |err| return failure(err);
    replaceOutput(strokePatch(active.editor.document, input(pointer, length)) catch |err| return failure(err));
    return 1;
}

export fn pz_state() u32 {
    const active = current() catch |err| return failure(err);
    replaceOutput(active.state(allocator) catch |err| return failure(err));
    return 1;
}

export fn pz_histogram() u32 {
    if (histogram_cache) |bytes| {
        replaceOutput(allocator.dupe(u8, bytes) catch |err| return failure(err));
        return 1;
    }
    const active = current() catch |err| return failure(err);
    replaceOutput(active.histogram(allocator) catch |err| return failure(err));
    return 1;
}

export fn pz_levels_table(black: u32, white: u32, gamma: f64) u32 {
    if (black > 255 or white > 255) return failure(error.InvalidEffectOptions);
    const table = core.effects.levelsTable(@intCast(black), @intCast(white), gamma) catch |err| return failure(err);
    replaceOutput(allocator.dupe(u8, &table) catch |err| return failure(err));
    return 1;
}

export fn pz_curve_table(pointer: usize, length: usize) u32 {
    var points: [32]core.effects.CurvePoint = undefined;
    if (length < 4 or length > points.len * 2 or length % 2 != 0) return failure(error.InvalidCurve);
    const bytes = input(pointer, length);
    const curve = points[0 .. length / 2];
    for (curve, 0..) |*point, index| {
        point.* = .{ .input = bytes[index * 2], .output = bytes[index * 2 + 1] };
    }
    const table = core.effects.curveTable(curve) catch |err| return failure(err);
    replaceOutput(allocator.dupe(u8, &table) catch |err| return failure(err));
    return 1;
}

export fn pz_render() u32 {
    const active = current() catch |err| return failure(err);
    replaceOutput(active.render(allocator) catch |err| return failure(err));
    return 1;
}

fn renderRefresh(with_histogram: u32) u32 {
    const active = current() catch |err| return failure(err);
    var pixels = active.editor.document.composite() catch |err| return failure(err);
    defer pixels.deinit();
    const rgba = frontend.surfaceToRgba(allocator, pixels) catch |err| return failure(err);
    invalidateHistogram();
    if (with_histogram == 0) {
        replaceOutput(rgba);
        return 1;
    }
    const selection: ?*const core.Selection = if (active.editor.document.selection) |*mask| mask else null;
    const bins = core.effects.histogram(pixels, selection) catch |err| {
        allocator.free(rgba);
        return failure(err);
    };
    const histogram_json = std.json.Stringify.valueAlloc(allocator, bins, .{}) catch |err| {
        allocator.free(rgba);
        return failure(err);
    };
    histogram_cache = histogram_json;
    replaceOutput(rgba);
    return 1;
}

export fn pz_render_refresh() u32 {
    return renderRefresh(1);
}

export fn pz_render_refresh_mode(with_histogram: u32) u32 {
    return renderRefresh(with_histogram);
}

export fn pz_mask() u32 {
    const active = current() catch |err| return failure(err);
    const document = &active.editor.document;
    const selection = document.selection orelse {
        const empty = allocator.alloc(u8, @as(usize, document.width) * document.height) catch |err| return failure(err);
        @memset(empty, 0);
        replaceOutput(empty);
        return 1;
    };
    const bytes = selection.mask.alphaBytes(allocator) catch |err| return failure(err);
    replaceOutput(bytes);
    return 1;
}

export fn pz_history_thumbnail(id: usize) u32 {
    const active = current() catch |err| return failure(err);
    replaceOutput(active.historyThumbnail(allocator, id) catch |err| return failure(err));
    return 1;
}

export fn pz_encode(format: u32) u32 {
    const active = current() catch |err| return failure(err);
    if (format == 0) {
        replaceOutput(core.project.encode(allocator, active.editor.document) catch |err| return failure(err));
    } else if (format == 5) {
        replaceOutput(core.openraster.encode(allocator, active.editor.document) catch |err| return failure(err));
    } else if (format == 9 or format == 10) {
        replaceOutput(core.formats.encode(allocator, active.editor.document, if (format == 9) "export.pdn" else "export.psd") catch |err| return failure(err));
    } else if (format == 11) {
        replaceOutput(core.pdn_format.encodeRasterizedGroups(allocator, active.editor.document) catch |err| return failure(err));
    } else {
        const selected: core.codec.Format = switch (format) {
            1 => .png,
            2 => .bmp,
            3 => .tga,
            4 => .ppm,
            6 => .jpeg,
            7 => .gif,
            8 => .webp,
            12 => .dds,
            13 => .tiff,
            else => return failure(error.UnsupportedOutput),
        };
        var pixels = active.editor.document.composite() catch |err| return failure(err);
        defer pixels.deinit();
        replaceOutput(core.codec.encode(allocator, pixels, selected) catch |err| return failure(err));
    }
    return 1;
}

export fn pz_result() usize {
    return if (output) |bytes| @intFromPtr(bytes.ptr) else 0;
}

export fn pz_length() usize {
    return if (output) |bytes| bytes.len else 0;
}

export fn pz_dispose() void {
    for (&sessions) |*slot| {
        if (slot.*) |*item| item.deinit();
        slot.* = null;
    }
    active_index = 0;
    invalidateHistogram();
    if (output) |bytes| allocator.free(bytes);
    output = null;
}
