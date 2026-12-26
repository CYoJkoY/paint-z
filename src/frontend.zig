const std = @import("std");
const core = @import("paintz");
const Allocator = std.mem.Allocator;

pub const Operation = enum {
    new,
    undo,
    redo,
    stroke,
    pencil,
    erase,
    line,
    rectangle,
    ellipse,
    flood,
    gradient,
    clone_stamp,
    heal,
    smudge,
    dodge,
    burn,
    auto_light,
    liquify,
    add_group,
    color_profile,
    select_rectangle,
    select_ellipse,
    select_lasso,
    select_wand,
    select_all,
    select_none,
    select_invert,
    select_feather,
    select_grow,
    add_layer,
    duplicate_layer,
    delete_layer,
    move_layer,
    layer_batch,
    group_layers,
    layer,
    merge_down,
    flatten,
    rasterize,
    text,
    image,
    effect,
    resize,
    crop,
    crop_selection,
    flip_horizontal,
    flip_vertical,
    rotate,
    clear,
    copy,
    cut,
    paste,
    move_pixels,
    move_selection,
    perspective,
    perspective_selection,
    grid_warp,
    history_jump,
    select_frame,
    add_frame,
    duplicate_frame,
    delete_frame,
    frame_delay,
    join_up,
    join_down,
    split_layer,
};

pub const Command = struct {
    op: Operation,
    width: u32 = 800,
    height: u32 = 600,
    horizontal: i32 = 0,
    vertical: i32 = 0,
    right: i32 = 1,
    bottom: i32 = 1,
    points: []const core.tools.Point = &.{},
    color: []const u8 = "#202020",
    secondary: []const u8 = "#ffffff",
    diameter: f64 = 8,
    hardness: f64 = 1,
    opacity: ?u8 = null,
    pressure: f64 = 1,
    filled: bool = false,
    tolerance: u8 = 24,
    contiguous: bool = true,
    combine: core.SelectionCombine = .replace,
    index: ?usize = null,
    indices: []const usize = &.{},
    destination: usize = 0,
    delay: u16 = 10,
    name: ?[]const u8 = null,
    visible: ?bool = null,
    locked: ?bool = null,
    select: bool = true,
    mode: ?core.blend.Mode = null,
    clipping: ?bool = null,
    content: []const u8 = "",
    size: u16 = 28,
    font_family: core.FontFamily = .sans_serif,
    bold: bool = false,
    italic: bool = false,
    alignment: core.TextAlignment = .left,
    effect: core.effects.Kind = .invert,
    amount: f64 = 0,
    radius: u8 = 2,
    seed: u64 = 1,
    black: u8 = 0,
    white: u8 = 255,
    gamma: f64 = 1,
    filter: core.transform.Filter = .bilinear,
    as_layer: bool = false,
    stages: []const core.effects.Stage = &.{},
    scale_x: f64 = 1,
    scale_y: f64 = 1,
    angle: f64 = 0,
    history: ?usize = null,
    history_id: ?usize = null,
    grip: ?core.transform.Handle = null,
    drag: ?core.tools.Point = null,
    channel: core.effects.Channel = .rgb,
    curve: []const core.effects.CurvePoint = &.{ .{ .input = 0, .output = 0 }, .{ .input = 255, .output = 255 } },
    parent: ?u32 = null,
    ungroup: bool = false,
    offset_x: ?i32 = null,
    offset_y: ?i32 = null,
    profile: core.profile.Profile = .srgb,
    convert: bool = false,
    sample_merged: bool = false,
    sample_layer_id: ?u32 = null,
    strength: ?f64 = null,
    tone_range: core.tools.DodgeBurnRange = .all,
    liquify_mode: core.tools.LiquifyMode = .push,
    gradient_kind: core.tools.GradientKind = .linear,
    gradient_repeat: core.tools.GradientRepeat = .none,
    gradient_stops: []const core.tools.GradientStop = &.{},
    gradient_dither: bool = false,
    gradient_transparency: bool = false,
    gradient_reverse: bool = false,
    perspective_corners: ?[4]core.tools.Point = null,
    grid_points: ?[]const core.tools.Point = null,
    grid_columns: usize = 2,
    grid_rows: usize = 2,

    pub fn brush(self: Command, mask: ?*const core.Selection) !core.tools.Brush {
        if (!std.math.isFinite(self.pressure) or self.pressure < 0 or self.pressure > 1) return error.InvalidPressure;
        return .{
            .color = try core.Color.parse(self.color),
            .diameter = self.diameter * @max(0.001, self.pressure),
            .hardness = self.hardness,
            .opacity = self.opacity orelse 255,
            .erase = self.op == .erase or self.op == .clear or self.op == .cut,
            .pixelated = self.op == .pencil,
            .mask = mask,
        };
    }
};

fn importOrigin(source_size: u32, target_size: u32, offset: i32) i32 {
    if (offset >= 0 or source_size <= target_size) return 0;
    return @intCast(@min(@abs(offset), source_size - target_size));
}

pub const Session = struct {
    editor: core.Editor,
    clipboard: ?core.Surface = null,

    pub fn init(allocator: Allocator, width: u32, height: u32) !Session {
        return .{ .editor = try core.Editor.init(allocator, width, height) };
    }

    pub fn deinit(self: *Session) void {
        if (self.clipboard) |*clipboard| clipboard.deinit();
        self.editor.deinit();
    }

    pub fn applyJson(self: *Session, json: []const u8, rgba: []const u8) !void {
        const parsed = try std.json.parseFromSlice(Command, self.editor.document.allocator, json, .{});
        defer parsed.deinit();
        try self.apply(parsed.value, rgba);
    }

    pub fn open(self: *Session, bytes: []const u8) !void {
        const allocator = self.editor.document.allocator;
        var replacement = try core.formats.decode(allocator, bytes);
        errdefer replacement.deinit();
        try self.editor.replaceDocument(replacement);
    }

    pub fn importLayers(self: *Session, bytes: []const u8) !void {
        if (bytes.len > core.project.max_file_size) return error.FileTooLarge;
        var source = try core.formats.decode(self.editor.document.allocator, bytes);
        defer source.deinit();
        const target = &self.editor.document;
        if (source.frame_count != 1) return error.AnimatedLayerImport;
        if (source.layers.items.len > 256 - target.layers.items.len) return error.TooManyLayers;

        var edit = try self.editor.begin("Import layers");
        defer edit.deinit();
        const document = &edit.document;
        const allocator = document.allocator;
        const imported_ids = try allocator.alloc(u32, source.layers.items.len);
        defer allocator.free(imported_ids);

        for (source.layers.items, 0..) |*source_layer, index| {
            try document.addLayer(source_layer.name);
            const destination_index = document.active;
            imported_ids[index] = document.layers.items[destination_index].id;
            const destination = &document.layers.items[destination_index];
            const offset = source.offset(index);
            const left = if (source_layer.group) 0 else importOrigin(source.width, document.width, offset.horizontal);
            const top = if (source_layer.group) 0 else importOrigin(source.height, document.height, offset.vertical);
            if (source.width == document.width and source.height == document.height) {
                std.mem.swap(core.Surface, &source_layer.pixels, &destination.pixels);
            } else {
                try destination.pixels.copyWindow(source_layer.pixels, @intCast(left), @intCast(top));
            }
            destination.visible = source_layer.visible;
            destination.opacity = source_layer.opacity;
            destination.mode = source_layer.mode;
            destination.locked = source_layer.locked;
            destination.group = source_layer.group;
            destination.joined = source_layer.joined;
            destination.clipping = source_layer.clipping;
            destination.offset_x = try std.math.add(i32, source_layer.offset_x, left);
            destination.offset_y = try std.math.add(i32, source_layer.offset_y, top);
            if (@abs(destination.offset_x) > 1000000 or @abs(destination.offset_y) > 1000000) return error.InvalidCoordinate;
            if (source_layer.text) |text| {
                var adjusted = text;
                adjusted.horizontal -= left;
                adjusted.vertical -= top;
                destination.text = try adjusted.clone(allocator);
            }
        }

        for (source.layers.items, 0..) |source_layer, index| {
            if (source_layer.parent) |parent_id| {
                var parent_index: ?usize = null;
                for (source.layers.items, 0..) |candidate, candidate_index| {
                    if (candidate.id == parent_id) {
                        parent_index = candidate_index;
                        break;
                    }
                }
                try document.setParent(target.layers.items.len + index, imported_ids[parent_index orelse return error.InvalidParent]);
            }
        }
        document.active = target.layers.items.len + source.active;
        try edit.commit();
    }

    pub fn apply(self: *Session, incoming: Command, rgba: []const u8) !void {
        var command = incoming;
        const allocator = self.editor.document.allocator;
        if (command.op == .new) {
            var replacement = try core.Document.init(allocator, command.width, command.height);
            errdefer replacement.deinit();
            try self.editor.replaceDocument(replacement);
            return;
        }
        if (command.op == .undo) {
            if (!try self.editor.undo()) return error.NothingToUndo;
            return;
        }
        if (command.op == .redo) {
            if (!try self.editor.redo()) return error.NothingToRedo;
            return;
        }
        if (command.op == .history_jump) {
            if (command.history_id) |id| {
                try self.editor.seek(id);
                return;
            }
            try self.editor.jump(command.history orelse return error.InvalidHistoryPosition);
            return;
        }
        if (command.op == .copy) return self.copy();
        if (command.op == .select_frame) return self.editor.document.selectFrame(command.index orelse return error.InvalidFrame);
        if (command.op == .layer and command.select and command.name == null and command.opacity == null and command.visible == null and command.locked == null and command.mode == null and command.clipping == null and command.offset_x == null and command.offset_y == null and command.parent == null and !command.ungroup) {
            const index = command.index orelse self.editor.document.active;
            if (index >= self.editor.document.layers.items.len) return error.InvalidLayer;
            self.editor.document.active = index;
            return;
        }
        if (command.op == .image and !command.as_layer) {
            var pixels = try surfaceFromRgba(allocator, command.width, command.height, rgba);
            errdefer pixels.deinit();
            var replacement = try core.Document.init(allocator, command.width, command.height);
            replacement.activePixels().deinit();
            replacement.layers.items[0].pixels = pixels;
            errdefer replacement.layers.deinit(allocator);
            errdefer allocator.free(replacement.layers.items[0].name);
            try self.editor.replaceDocument(replacement);
            return;
        }
        var edit = try self.editor.begin(@tagName(command.op));
        defer edit.deinit();
        const document = &edit.document;
        var local_selection: ?core.Selection = null;
        defer if (local_selection) |*selection| selection.deinit();
        var local_points: ?[]core.tools.Point = null;
        defer if (local_points) |points| allocator.free(points);
        const local_operation = switch (command.op) {
            .stroke, .pencil, .erase, .line, .rectangle, .ellipse, .gradient, .flood, .clone_stamp, .heal, .smudge, .dodge, .burn, .auto_light, .liquify, .effect, .clear => true,
            else => false,
        };
        if (local_operation) {
            const offset = document.offset(document.active);
            if (offset.horizontal != 0 or offset.vertical != 0) {
                if (command.op != .clone_stamp and command.op != .heal) {
                    command.horizontal -= offset.horizontal;
                    command.vertical -= offset.vertical;
                    command.right -= offset.horizontal;
                    command.bottom -= offset.vertical;
                }
                local_points = try allocator.dupe(core.tools.Point, command.points);
                for (local_points.?) |*point| {
                    point.horizontal -= @floatFromInt(offset.horizontal);
                    point.vertical -= @floatFromInt(offset.vertical);
                }
                command.points = local_points.?;
                if (document.selection) |selection| {
                    local_selection = try selection.inLayer(allocator, offset.horizontal, offset.vertical);
                }
            }
        }
        const mask: ?*const core.Selection = if (local_selection) |*selection| selection else if (document.selection) |*selection| selection else null;
        const brush = try command.brush(mask);
        const bounds: core.tools.Rect = .{ .left = command.horizontal, .top = command.vertical, .right = command.right, .bottom = command.bottom };
        switch (command.op) {
            .new, .undo, .redo, .copy, .select_frame => unreachable,
            .stroke, .pencil, .erase, .line => try core.tools.stroke(try document.editablePixels(), command.points, brush),
            .rectangle, .ellipse => try core.tools.shape(try document.editablePixels(), bounds, if (command.op == .rectangle) .rectangle else .ellipse, command.filled, brush),
            .flood => {
                if (document.vector != null and document.layers.items[document.active].id == document.vector.?.layer_id) {
                    if (mask != null) return error.VectorSelectionUnsupported;
                    try core.formats.vector.recolor(document, command.horizontal, command.vertical, brush.color);
                } else _ = try core.tools.floodFill(try document.editablePixels(), command.horizontal, command.vertical, brush, command.tolerance);
            },
            .gradient => {
                const stops: []const core.tools.GradientStop = if (command.gradient_stops.len != 0) command.gradient_stops else &.{
                    .{ .position = 0, .color = brush.color },
                    .{ .position = 1, .color = try core.Color.parse(command.secondary) },
                };
                try core.tools.gradientWithOptions(try document.editablePixels(), .{
                    .horizontal = @floatFromInt(command.horizontal),
                    .vertical = @floatFromInt(command.vertical),
                }, .{
                    .horizontal = @floatFromInt(command.right),
                    .vertical = @floatFromInt(command.bottom),
                }, stops, null, mask, .{ .kind = command.gradient_kind, .repeat = command.gradient_repeat, .dither = command.gradient_dither, .transparency = command.gradient_transparency, .reverse = command.gradient_reverse });
            },
            .clone_stamp => {
                const target = try document.editablePixels();
                if (command.sample_merged and command.sample_layer_id != null) return error.ConflictingSampleSources;
                const index = if (command.sample_layer_id) |id| document.layerIndex(id) orelse return error.InvalidLayer else document.active;
                if (document.layers.items[index].group) return error.GroupHasNoPixels;
                var merged = if (command.sample_merged) try document.composite() else null;
                defer if (merged) |*pixels| pixels.deinit();
                const source = merged orelse document.layers.items[index].pixels;
                const origin: core.Offset = if (command.sample_merged) .{ .horizontal = 0, .vertical = 0 } else document.offset(index);
                const destination = document.offset(document.active);
                const horizontal = @as(i64, command.horizontal) + destination.horizontal - origin.horizontal;
                const vertical = @as(i64, command.vertical) + destination.vertical - origin.vertical;
                try core.tools.cloneStamp(target, source, command.points, horizontal, vertical, brush);
            },
            .heal, .smudge => try core.tools.retouch(try document.editablePixels(), command.points, command.horizontal, command.vertical, brush, command.op == .heal),
            .dodge, .burn => try core.tools.dodgeBurn(try document.editablePixels(), command.points, if (command.op == .dodge) .dodge else .burn, command.tone_range, command.strength orelse 0.5, brush),
            .auto_light => if (!try core.tools.autoLight(try document.editablePixels(), mask, command.strength orelse core.tools.lighting_strength)) return,
            .liquify => try core.tools.liquify(try document.editablePixels(), command.points, command.liquify_mode, command.strength orelse 0.5, brush),
            .color_profile => {
                if (rgba.len > 0) try document.assignIcc(rgba) else if (command.convert) try document.convertProfile(command.profile) else {
                    if (document.icc) |old| allocator.free(old);
                    document.icc = null;
                    document.profile = command.profile;
                }
            },
            .select_rectangle, .select_ellipse, .select_lasso, .select_wand, .select_all => {
                var selection = try core.Selection.init(allocator, document.width, document.height);
                defer selection.deinit();
                switch (command.op) {
                    .select_rectangle, .select_ellipse => try selection.rectangle(bounds, command.op == .select_ellipse),
                    .select_lasso => try selection.polygon(command.points),
                    .select_wand => {
                        var source = try document.samplingSurface(command.sample_merged);
                        defer source.deinit();
                        try selection.wand(source, command.horizontal, command.vertical, command.tolerance, command.contiguous);
                    },
                    .select_all => try selection.mask.fill(.white),
                    else => unreachable,
                }
                if (document.selection) |*existing| try existing.combine(selection, command.combine) else {
                    var empty = try core.Selection.init(allocator, document.width, document.height);
                    defer empty.deinit();
                    try empty.combine(selection, command.combine);
                    try document.setSelection(empty);
                }
            },
            .select_none => document.clearSelection(),
            .select_invert => {
                if (document.selection) |*selection| try selection.invert() else {
                    var selection = try core.Selection.init(allocator, document.width, document.height);
                    defer selection.deinit();
                    try document.setSelection(selection);
                }
            },
            .select_feather, .select_grow => {
                if (document.selection) |*selection| {
                    if (command.op == .select_feather) try selection.feather(command.radius) else try selection.grow(command.radius);
                } else return error.NoSelection;
            },
            .add_layer => try document.addLayer(command.name orelse "Layer"),
            .add_group => {
                try document.addLayer(command.name orelse "Group");
                document.layers.items[document.active].group = true;
            },
            .duplicate_layer => try document.duplicateLayer(command.index orelse document.active),
            .delete_layer => try document.removeLayer(command.index orelse document.active),
            .move_layer => try document.moveLayer(command.index orelse document.active, command.destination),
            .layer_batch, .group_layers => {
                if (command.indices.len == 0 or command.indices.len > document.layers.items.len) return error.InvalidLayer;
                for (command.indices, 0..) |index, position| {
                    if (index >= document.layers.items.len) return error.InvalidLayer;
                    if (std.mem.findScalar(usize, command.indices[0..position], index) != null) return error.InvalidLayer;
                }
                var parent = command.parent;
                if (command.op == .group_layers) {
                    try document.addLayer(command.name orelse "Group");
                    document.layers.items[document.active].group = true;
                    parent = document.layers.items[document.active].id;
                }
                for (command.indices) |index| {
                    if (parent != null or command.ungroup) try document.setParent(index, if (command.ungroup) null else parent);
                    const layer = &document.layers.items[index];
                    if (command.visible) |visible| layer.visible = visible;
                    if (command.locked) |locked| layer.locked = locked;
                    if (command.clipping) |clipping| layer.clipping = clipping;
                }
            },
            .layer => {
                const index = command.index orelse document.active;
                if (index >= document.layers.items.len) return error.InvalidLayer;
                if (command.select) document.active = index;
                if (command.name) |name| try document.renameLayer(index, name);
                if (command.ungroup or command.parent != null) try document.setParent(index, if (command.ungroup) null else command.parent);
                const layer = &document.layers.items[index];
                if (command.offset_x) |offset| {
                    if (@abs(@as(i64, offset)) > 1000000) return error.InvalidCoordinate;
                    layer.offset_x = offset;
                }
                if (command.offset_y) |offset| {
                    if (@abs(@as(i64, offset)) > 1000000) return error.InvalidCoordinate;
                    layer.offset_y = offset;
                }
                if (command.opacity) |opacity| layer.opacity = opacity;
                if (command.visible) |visible| layer.visible = visible;
                if (command.locked) |locked| layer.locked = locked;
                if (command.mode) |mode| layer.mode = mode;
                if (command.clipping) |clipping| layer.clipping = clipping;
            },
            .merge_down => try document.mergeDown(),
            .join_up, .join_down => try document.joinLayers(command.op == .join_up),
            .split_layer => try document.splitLayer(),
            .add_frame, .duplicate_frame => try document.insertFrame(command.op == .duplicate_frame),
            .delete_frame => try document.deleteFrame(),
            .frame_delay => {
                if (command.delay == 0) return error.InvalidFrameDelay;
                document.frame_delays[document.activeFrame()] = command.delay;
            },
            .flatten => try document.flatten(),
            .rasterize => try document.rasterizeText(),
            .text => {
                if (command.as_layer) try document.addLayer(command.name orelse "Text");
                var text = try core.Text.initStyled(allocator, command.content, command.horizontal, command.vertical, command.size, brush.color, .{ .font_family = command.font_family, .bold = command.bold, .italic = command.italic, .alignment = command.alignment });
                defer text.deinit(allocator);
                if (rgba.len > 0) {
                    var rendered = try surfaceFromRgba(allocator, document.width, document.height, rgba);
                    defer rendered.deinit();
                    try document.setText(text, rendered);
                } else try document.setText(text, null);
            },
            .image => {
                var source = try surfaceFromRgba(allocator, command.width, command.height, rgba);
                defer source.deinit();
                try document.addLayer(command.name orelse "Imported image");
                try blit(document.activePixels(), source, command.horizontal, command.vertical);
            },
            .effect => {
                const pixels = try document.editablePixels();
                const replacement = if (command.stages.len > 0)
                    try core.effects.pipeline(pixels.*, command.stages, mask)
                else
                    try core.effects.apply(pixels.*, command.effect, .{ .amount = command.amount, .radius = command.radius, .seed = command.seed, .black = command.black, .white = command.white, .gamma = command.gamma, .channel = command.channel, .curve = command.curve }, mask);
                pixels.deinit();
                pixels.* = replacement;
            },
            .resize => try core.transform.document(document, .{ .resize = .{ .width = command.width, .height = command.height, .filter = command.filter } }),
            .crop => try core.transform.document(document, .{ .crop = bounds }),
            .crop_selection => {
                const selection = document.selection orelse return error.NoSelection;
                try core.transform.document(document, .{ .crop = selection.bounds() orelse return error.EmptySelection });
                document.clearSelection();
            },
            .flip_horizontal => try core.transform.document(document, .flip_horizontal),
            .flip_vertical => try core.transform.document(document, .flip_vertical),
            .rotate => try core.transform.document(document, .rotate_clockwise),
            .clear, .cut => {
                const pixels = try document.editablePixels();
                if (command.op == .cut) try self.copy();
                var eraser = brush;
                eraser.color = .black;
                eraser.opacity = 255;
                try core.tools.fill(pixels, eraser);
            },
            .paste => {
                const clipboard = self.clipboard orelse return error.EmptyClipboard;
                try document.addLayer("Pasted selection");
                try blit(document.activePixels(), clipboard, command.horizontal, command.vertical);
                document.clearSelection();
            },
            .move_pixels, .move_selection => try core.transform.selected(document, if (command.grip) |grip| geometry: {
                const selection_bounds = if (document.selection) |selection| selection.bounds() orelse return error.EmptySelection else return error.NoSelection;
                const drag = command.drag orelse return error.InvalidTransform;
                var affine = core.transform.dragAffine(selection_bounds, grip, drag.horizontal, drag.vertical);
                affine.filter = command.filter;
                break :geometry affine;
            } else .{
                .horizontal = @floatFromInt(command.horizontal),
                .vertical = @floatFromInt(command.vertical),
                .scale_x = command.scale_x,
                .scale_y = command.scale_y,
                .angle = command.angle,
                .filter = command.filter,
            }, command.op == .move_selection),
            .perspective, .perspective_selection => try core.transform.perspective(document, .{
                .corners = command.perspective_corners orelse return error.InvalidTransform,
                .filter = command.filter,
            }, command.op == .perspective_selection),
            .grid_warp => blk: {
                const points = command.grid_points orelse return error.InvalidTransform;
                break :blk try core.transform.gridWarp(document, .{
                    .points = points,
                    .columns = command.grid_columns,
                    .rows = command.grid_rows,
                    .filter = command.filter,
                });
            },
            .history_jump => unreachable,
        }
        try edit.commit();
    }

    pub fn copyPixels(self: *Session) !core.Surface {
        const document = &self.editor.document;
        var source = try document.samplingSurface(false);
        if (document.selection == null) return source;
        defer source.deinit();
        const bounds = if (document.selection) |selection| selection.bounds() orelse return error.EmptySelection else core.tools.Rect{ .left = 0, .top = 0, .right = @intCast(document.width), .bottom = @intCast(document.height) };
        var clipboard = try core.Surface.init(document.allocator, @intCast(bounds.right - bounds.left), @intCast(bounds.bottom - bounds.top));
        errdefer clipboard.deinit();
        for (0..clipboard.height) |row| for (0..clipboard.width) |column| {
            const horizontal = bounds.left + @as(i32, @intCast(column));
            const vertical = bounds.top + @as(i32, @intCast(row));
            var value = source.get(horizontal, vertical);
            if (document.selection) |selection| value.alpha = core.color.scale(value.alpha, selection.coverage(horizontal, vertical));
            try clipboard.set(@intCast(column), @intCast(row), value);
        };
        return clipboard;
    }

    fn copy(self: *Session) !void {
        const clipboard = try self.copyPixels();
        if (self.clipboard) |*old| old.deinit();
        self.clipboard = clipboard;
    }

    pub fn pastePixels(self: *Session, source: core.Surface) !void {
        var edit = try self.editor.begin("paste");
        defer edit.deinit();
        const document = &edit.document;
        const destination = try document.editablePixels();
        const origin = document.offset(document.active);
        const bounds = if (document.selection) |selection| selection.bounds() orelse return error.EmptySelection else core.tools.Rect{ .left = 0, .top = 0, .right = @intCast(document.width), .bottom = @intCast(document.height) };
        for (0..@min(source.height, @as(u32, @intCast(bounds.bottom - bounds.top)))) |row| {
            const vertical = bounds.top + @as(i32, @intCast(row));
            const local_y = vertical -| origin.vertical;
            if (local_y < 0 or local_y >= destination.height) continue;
            for (0..@min(source.width, @as(u32, @intCast(bounds.right - bounds.left)))) |column| {
                const horizontal = bounds.left + @as(i32, @intCast(column));
                const local_x = horizontal -| origin.horizontal;
                if (local_x < 0 or local_x >= destination.width) continue;
                const opacity = if (document.selection) |selection| selection.coverage(horizontal, vertical) else 255;
                const pixel = source.get(@intCast(column), @intCast(row));
                if (opacity == 0 or pixel.alpha == 0) continue;
                try destination.set(local_x, local_y, core.blend.composite(destination.get(local_x, local_y), pixel, .normal, opacity));
            }
        }
        try edit.commit();
    }

    pub fn state(self: Session, allocator: Allocator) ![]u8 {
        return self.stateWithPreviews(allocator, true);
    }

    pub fn stateWithPreviews(self: Session, allocator: Allocator, previews: bool) ![]u8 {
        const LayerState = struct { name: []const u8, visible: bool, locked: bool, opacity: u8, mode: core.blend.Mode, text: ?core.Text, id: u32, parent: ?u32, group: bool, joined: bool, frame: u8, clipping: bool, offset_x: i32, offset_y: i32, thumbnail: ?[]const u8 };
        const document = self.editor.document;
        const layers = try allocator.alloc(LayerState, document.layers.items.len);
        defer allocator.free(layers);
        var thumbnails: std.ArrayList([]u8) = .empty;
        defer {
            for (thumbnails.items) |bytes| allocator.free(bytes);
            thumbnails.deinit(allocator);
        }
        for (layers, document.layers.items) |*output, layer| {
            var thumbnail: ?[]const u8 = null;
            if (previews and !layer.group) {
                var small = try core.transform.thumbnail(layer.pixels, 32);
                defer small.deinit();
                const rgba = try surfaceToRgba(allocator, small);
                defer allocator.free(rgba);
                const encoded = try allocator.alloc(u8, std.base64.standard.Encoder.calcSize(rgba.len));
                errdefer allocator.free(encoded);
                thumbnail = std.base64.standard.Encoder.encode(encoded, rgba);
                try thumbnails.append(allocator, encoded);
            }
            output.* = .{ .name = layer.name, .visible = layer.visible, .locked = layer.locked, .opacity = layer.opacity, .mode = layer.mode, .text = layer.text, .id = layer.id, .parent = layer.parent, .group = layer.group, .joined = layer.joined, .frame = layer.frame, .clipping = layer.clipping, .offset_x = layer.offset_x, .offset_y = layer.offset_y, .thumbnail = thumbnail };
        }
        var labels = try self.editor.labels();
        defer labels.deinit(document.allocator);
        const branches = try self.editor.branches(allocator);
        defer allocator.free(branches);
        return std.json.Stringify.valueAlloc(allocator, .{
            .width = document.width,
            .height = document.height,
            .profile = document.profile,
            .icc_bytes = if (document.icc) |bytes| bytes.len else @as(usize, 0),
            .active = document.active,
            .frame = document.activeFrame(),
            .frame_delays = document.frame_delays[0..document.frame_count],
            .can_join_up = document.adjacentLayer(document.active, true) != null,
            .can_join_down = document.adjacentLayer(document.active, false) != null,
            .layers = layers,
            .history = labels.items,
            .history_nodes = branches,
            .history_id = self.editor.nodes.items[self.editor.current].id,
            .history_position = self.editor.position(),
            .undo = self.editor.undoCount(),
            .redo = self.editor.redoCount(),
            .selection = document.selection != null,
            .bounds = if (document.selection) |selection| selection.bounds() else null,
        }, .{});
    }

    /// Renders a small RGBA preview of the document stored at one history node,
    /// so the history panel can show what each entry looks like.
    pub fn historyThumbnail(self: Session, allocator: Allocator, history_id: usize) ![]u8 {
        var document = try self.editor.materializedDocument(history_id);
        defer document.deinit();
        var composite = try document.composite();
        defer composite.deinit();
        var small = try core.transform.thumbnail(composite, 24);
        defer small.deinit();
        return surfaceToRgba(allocator, small);
    }

    pub fn render(self: Session, allocator: Allocator) ![]u8 {
        var pixels = try self.editor.document.composite();
        defer pixels.deinit();
        return surfaceToRgba(allocator, pixels);
    }

    pub fn histogram(self: Session, allocator: Allocator) ![]u8 {
        return self.histogramWithLuminance(allocator, true);
    }

    pub fn histogramWithLuminance(self: Session, allocator: Allocator, include_luminance: bool) ![]u8 {
        var pixels = try self.editor.document.composite();
        defer pixels.deinit();
        const mask: ?*const core.Selection = if (self.editor.document.selection) |*selection| selection else null;
        const bins = try core.effects.histogramWithLuminance(pixels, mask, include_luminance);
        return std.json.Stringify.valueAlloc(allocator, bins, .{});
    }
};

pub fn surfaceFromRgba(allocator: Allocator, width: u32, height: u32, bytes: []const u8) !core.Surface {
    try core.surface.validateDimensions(width, height);
    if (bytes.len != @as(usize, width) * height * 4) return error.InvalidRgbaLength;
    var result = try core.Surface.init(allocator, width, height);
    errdefer result.deinit();
    for (0..height) |row| for (0..width) |column| {
        const offset = (row * width + column) * 4;
        try result.set(@intCast(column), @intCast(row), core.Color.rgba(bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3]));
    };
    return result;
}

pub fn surfaceToRgba(allocator: Allocator, pixels: core.Surface) ![]u8 {
    const bytes = try allocator.alloc(u8, @as(usize, pixels.width) * pixels.height * 4);
    writeRgbaRegion(pixels, 0, 0, pixels.width, pixels.height, bytes);
    return bytes;
}

pub fn writeRgbaRegion(pixels: core.Surface, left: usize, top: usize, right: usize, bottom: usize, bytes: []u8) void {
    @memset(bytes, 0);
    if (left == right or top == bottom) return;
    const tile_side = core.surface.tile_side;
    for (top / tile_side..(bottom - 1) / tile_side + 1) |tile_row| {
        for (left / tile_side..(right - 1) / tile_side + 1) |tile_column| {
            const source = pixels.tiles[tile_row * pixels.columns + tile_column] orelse continue;
            const tile_left = tile_column * tile_side;
            const tile_top = tile_row * tile_side;
            const start = @max(left, tile_left);
            const width = @min(right, tile_left + tile_side) - start;
            for (@max(top, tile_top)..@min(bottom, tile_top + tile_side)) |row| {
                const source_row = std.mem.sliceAsBytes(source.pixels[(row - tile_top) * tile_side + start - tile_left ..][0..width]);
                const destination = ((row - top) * (right - left) + start - left) * 4;
                @memcpy(bytes[destination..][0 .. width * 4], source_row);
            }
        }
    }
}

fn blit(destination: *core.Surface, source: core.Surface, offset_horizontal: i32, offset_vertical: i32) !void {
    if (@abs(@as(i64, offset_horizontal)) > 1000000 or @abs(@as(i64, offset_vertical)) > 1000000) return error.InvalidCoordinate;
    for (0..source.height) |row| for (0..source.width) |column| {
        const horizontal = @as(i32, @intCast(column)) + offset_horizontal;
        const vertical = @as(i32, @intCast(row)) + offset_vertical;
        try destination.set(horizontal, vertical, core.blend.composite(destination.get(horizontal, vertical), source.get(@intCast(column), @intCast(row)), .normal, 255));
    };
}

fn movePixels(document: *core.Document, horizontal: i32, vertical: i32) !void {
    const pixels = try document.editablePixels();
    var source = try pixels.clone();
    defer source.deinit();
    var moved = try core.Surface.init(document.allocator, document.width, document.height);
    defer moved.deinit();
    var next_selection = try core.Selection.init(document.allocator, document.width, document.height);
    defer next_selection.deinit();
    for (0..document.height) |row| for (0..document.width) |column| {
        const original = source.get(@intCast(column), @intCast(row));
        const coverage = if (document.selection) |selection| selection.coverage(@intCast(column), @intCast(row)) else 255;
        var retained = original;
        retained.alpha = core.color.scale(original.alpha, 255 - @as(u32, coverage));
        try pixels.set(@intCast(column), @intCast(row), retained);
        var selected = original;
        selected.alpha = core.color.scale(original.alpha, coverage);
        try moved.set(@intCast(column), @intCast(row), selected);
        const destination_horizontal = @as(i64, @intCast(column)) + horizontal;
        const destination_vertical = @as(i64, @intCast(row)) + vertical;
        if (destination_horizontal >= 0 and destination_horizontal < document.width and destination_vertical >= 0 and destination_vertical < document.height) try next_selection.mask.set(@intCast(destination_horizontal), @intCast(destination_vertical), .{ .alpha = coverage });
    };
    try blit(pixels, moved, horizontal, vertical);
    if (document.selection != null) try document.setSelection(next_selection);
}

test "RGBA export matches pixel reads for sparse, partial and full surfaces" {
    var sparse = try core.Surface.init(std.testing.allocator, 70, 40);
    defer sparse.deinit();
    try sparse.set(0, 0, .{ .red = 1, .alpha = 255 });
    try sparse.set(69, 39, .{ .green = 200, .alpha = 128 });
    try sparse.set(32, 32, .{ .blue = 77, .alpha = 9 });
    const sparse_bytes = try surfaceToRgba(std.testing.allocator, sparse);
    defer std.testing.allocator.free(sparse_bytes);
    try std.testing.expectEqual(@as(usize, 70 * 40 * 4), sparse_bytes.len);
    for (0..40) |row| for (0..70) |column| {
        const value = sparse.get(@intCast(column), @intCast(row));
        const offset = (row * 70 + column) * 4;
        try std.testing.expectEqualSlices(u8, &.{ value.red, value.green, value.blue, value.alpha }, sparse_bytes[offset..][0..4]);
    };

    var full = try core.Surface.init(std.testing.allocator, 35, 34);
    defer full.deinit();
    try full.fill(.{ .red = 10, .green = 20, .blue = 30, .alpha = 40 });
    try full.set(34, 33, .white);
    const full_bytes = try surfaceToRgba(std.testing.allocator, full);
    defer std.testing.allocator.free(full_bytes);
    for (0..34) |row| for (0..35) |column| {
        const value = full.get(@intCast(column), @intCast(row));
        const offset = (row * 35 + column) * 4;
        try std.testing.expectEqualSlices(u8, &.{ value.red, value.green, value.blue, value.alpha }, full_bytes[offset..][0..4]);
    };
}

test "frontend selection, clipboard, history, locked layer and atomic errors" {
    var session = try Session.init(std.testing.allocator, 8, 6);
    defer session.deinit();
    try session.apply(.{ .op = .rectangle, .right = 8, .bottom = 6, .filled = true, .color = "#ff0000" }, &.{});
    try session.applyJson("{\"op\":\"select_rectangle\",\"horizontal\":1,\"vertical\":1,\"right\":4,\"bottom\":4}", &.{});
    try session.apply(.{ .op = .cut }, &.{});
    try std.testing.expectEqual(0, session.editor.document.activePixels().get(2, 2).alpha);
    try session.apply(.{ .op = .paste, .horizontal = 4, .vertical = 2 }, &.{});
    try std.testing.expectEqual(2, session.editor.document.layers.items.len);
    try std.testing.expectEqual(255, session.editor.document.activePixels().get(5, 3).red);
    try session.apply(.{ .op = .undo }, &.{});
    try std.testing.expectEqual(1, session.editor.document.layers.items.len);
    try session.apply(.{ .op = .redo }, &.{});
    try session.apply(.{ .op = .layer, .locked = true }, &.{});
    try std.testing.expectError(error.LayerLocked, session.apply(.{ .op = .clear }, &.{}));
    try std.testing.expectEqual(255, session.editor.document.activePixels().get(5, 3).red);
    try std.testing.expectError(error.InvalidLayer, session.apply(.{ .op = .layer, .index = 99 }, &.{}));
    const json = try session.state(std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"locked\":true") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"thumbnail\":\"") != null);
    const rgba = try session.render(std.testing.allocator);
    defer std.testing.allocator.free(rgba);
    try std.testing.expectEqual(8 * 6 * 4, rgba.len);
}

test "system image clipboard crops the selection and respects layer offsets and locks" {
    var session = try Session.init(std.testing.allocator, 12, 10);
    defer session.deinit();
    try session.apply(.{ .op = .rectangle, .right = 12, .bottom = 10, .filled = true, .color = "#112233" }, &.{});
    try session.apply(.{ .op = .add_layer }, &.{});
    try session.apply(.{ .op = .rectangle, .horizontal = 0, .vertical = 0, .right = 6, .bottom = 5, .filled = true, .color = "#ee8844" }, &.{});
    try session.apply(.{ .op = .layer, .offset_x = 2, .offset_y = 1 }, &.{});
    try session.apply(.{ .op = .select_rectangle, .horizontal = 3, .vertical = 2, .right = 6, .bottom = 4 }, &.{});
    var copied = try session.copyPixels();
    defer copied.deinit();
    try std.testing.expectEqual(@as(u32, 3), copied.width);
    try std.testing.expectEqual(@as(u32, 2), copied.height);
    try std.testing.expectEqual(core.Color.rgba(238, 136, 68, 255), copied.get(0, 0));
    const original = session.editor.document.activePixels().get(5, 3);
    const replacement = core.Color.rgba(51, 102, 204, 255);
    try copied.set(0, 0, replacement);
    try session.pastePixels(copied);
    try std.testing.expectEqual(replacement, session.editor.document.activePixels().get(1, 1));
    try std.testing.expectEqual(original, session.editor.document.activePixels().get(5, 3));
    try session.apply(.{ .op = .layer, .locked = true }, &.{});
    try std.testing.expectError(error.LayerLocked, session.pastePixels(copied));
}

test "automatic lighting translates the selection and edits only the unlocked active layer in one step" {
    var session = try Session.init(std.testing.allocator, 16, 16);
    defer session.deinit();
    try session.apply(.{ .op = .rectangle, .right = 16, .bottom = 16, .filled = true, .color = "#808080" }, &.{});
    try session.apply(.{ .op = .add_layer }, &.{});
    try session.apply(.{ .op = .rectangle, .horizontal = 2, .vertical = 2, .right = 10, .bottom = 10, .filled = true, .color = "#80808080" }, &.{});
    try session.apply(.{ .op = .layer, .offset_x = 3, .offset_y = 4 }, &.{});
    try session.apply(.{ .op = .select_rectangle, .horizontal = 5, .vertical = 6, .right = 6, .bottom = 7 }, &.{});
    const document = &session.editor.document;
    const original = document.activePixels().get(2, 2);
    const before = session.editor.current;
    try session.apply(.{ .op = .auto_light, .strength = 0 }, &.{});
    try std.testing.expectEqual(before, session.editor.current);
    try std.testing.expectEqual(original, document.activePixels().get(2, 2));
    try session.applyJson("{\"op\":\"auto_light\"}", &.{});
    const lit = document.activePixels().get(2, 2);
    try std.testing.expect(lit.red > original.red);
    try std.testing.expectEqual(original.alpha, lit.alpha);
    try std.testing.expectEqual(original, document.activePixels().get(9, 9));
    try std.testing.expectEqual(128, document.layers.items[0].pixels.get(0, 0).red);
    try session.apply(.{ .op = .undo }, &.{});
    try std.testing.expectEqual(original, document.activePixels().get(2, 2));
    try session.apply(.{ .op = .redo }, &.{});
    try std.testing.expectEqual(lit, document.activePixels().get(2, 2));
    try session.apply(.{ .op = .layer, .locked = true }, &.{});
    try std.testing.expectError(error.LayerLocked, session.apply(.{ .op = .auto_light }, &.{}));
}

test "clone stamp samples a hidden reference layer instead of the active layer" {
    var session = try Session.init(std.testing.allocator, 8, 2);
    defer session.deinit();
    const reference = session.editor.document.layers.items[0].id;
    try session.editor.document.activePixels().set(0, 0, .{ .green = 200, .alpha = 255 });
    try session.apply(.{ .op = .layer, .index = 0, .visible = false, .locked = true }, &.{});
    try session.apply(.{ .op = .add_layer }, &.{});
    try session.apply(.{ .op = .clone_stamp, .sample_layer_id = reference, .points = &.{.{ .horizontal = 0.5, .vertical = 0.5 }}, .horizontal = 0, .vertical = 0, .diameter = 1 }, &.{});
    const stamped = session.editor.document.activePixels().get(0, 0);
    try std.testing.expectEqual(200, stamped.green);
    try std.testing.expectEqual(0, stamped.red);
    try std.testing.expectEqual(0, session.editor.document.activePixels().get(1, 0).alpha);
    const history = session.editor.undoCount();
    try std.testing.expectError(error.ConflictingSampleSources, session.apply(.{ .op = .clone_stamp, .sample_layer_id = reference, .sample_merged = true, .points = &.{.{ .horizontal = 1, .vertical = 1 }} }, &.{}));
    try std.testing.expectError(error.InvalidLayer, session.apply(.{ .op = .clone_stamp, .sample_layer_id = 99, .points = &.{.{ .horizontal = 1, .vertical = 1 }} }, &.{}));
    try std.testing.expectEqual(history, session.editor.undoCount());
    try session.apply(.{ .op = .add_group }, &.{});
    const group = session.editor.document.layers.items[session.editor.document.active].id;
    try session.apply(.{ .op = .layer, .index = 1 }, &.{});
    try std.testing.expectError(error.GroupHasNoPixels, session.apply(.{ .op = .clone_stamp, .sample_layer_id = group, .points = &.{.{ .horizontal = 1, .vertical = 1 }} }, &.{}));
}

test "editable text, selection and lock survive project round trip" {
    var session = try Session.init(std.testing.allocator, 16, 16);
    defer session.deinit();
    try session.apply(.{ .op = .text, .content = "A", .size = 7, .font_family = .serif, .bold = true, .italic = true, .alignment = .right }, &.{});
    try session.apply(.{ .op = .select_all }, &.{});
    try session.apply(.{ .op = .layer, .locked = true }, &.{});
    const bytes = try core.project.encode(std.testing.allocator, session.editor.document);
    defer std.testing.allocator.free(bytes);
    try session.open(bytes);
    try std.testing.expectEqualStrings("A", session.editor.document.layers.items[0].text.?.content);
    try std.testing.expectEqual(core.FontFamily.serif, session.editor.document.layers.items[0].text.?.font_family);
    try std.testing.expect(session.editor.document.layers.items[0].text.?.bold and session.editor.document.layers.items[0].text.?.italic);
    try std.testing.expectEqual(core.TextAlignment.right, session.editor.document.layers.items[0].text.?.alignment);
    try std.testing.expect(session.editor.document.layers.items[0].locked);
    try std.testing.expectEqual(255, session.editor.document.selection.?.coverage(15, 15));
    try std.testing.expectEqual(0, session.editor.undoCount());
    try std.testing.expectError(error.InvalidProject, session.open("PZDOCinvalid"));
    try std.testing.expect(session.editor.document.layers.items[0].locked);
}

test "layer import preserves hierarchy and appearance in one atomic clipped edit" {
    var source = try core.Document.init(std.testing.allocator, 4, 3);
    defer source.deinit();
    source.layers.items[0].group = true;
    source.layers.items[0].offset_x = 1;
    source.layers.items[0].opacity = 220;
    try source.addLayer("Imported ink");
    const group_id = source.layers.items[0].id;
    try source.setParent(source.active, group_id);
    source.layers.items[source.active].offset_x = -1;
    source.layers.items[source.active].mode = .multiply;
    source.layers.items[source.active].visible = false;
    try source.activePixels().set(1, 1, .{ .red = 210, .green = 80, .alpha = 255 });
    const bytes = try core.project.encode(std.testing.allocator, source);
    defer std.testing.allocator.free(bytes);

    var session = try Session.init(std.testing.allocator, 2, 2);
    defer session.deinit();
    try session.editor.document.activePixels().set(0, 0, .{ .blue = 90, .alpha = 255 });
    var selection = try core.Selection.init(std.testing.allocator, 2, 2);
    defer selection.deinit();
    try selection.mask.set(1, 1, .white);
    try session.editor.document.setSelection(selection);
    session.editor.document.profile = .display_p3;
    const history_before = session.editor.nodes.items.len;

    try session.importLayers(bytes);
    const document = &session.editor.document;
    try std.testing.expectEqual(@as(usize, 3), document.layers.items.len);
    try std.testing.expect(document.layers.items[1].group);
    try std.testing.expectEqual(@as(u8, 220), document.layers.items[1].opacity);
    try std.testing.expectEqualStrings("Imported ink", document.layers.items[2].name);
    try std.testing.expectEqual(document.layers.items[1].id, document.layers.items[2].parent.?);
    try std.testing.expectEqual(@as(i32, -1), document.layers.items[2].offset_x);
    try std.testing.expectEqual(core.blend.Mode.multiply, document.layers.items[2].mode);
    try std.testing.expect(!document.layers.items[2].visible);
    try std.testing.expectEqual(@as(u8, 210), document.layers.items[2].pixels.get(1, 1).red);
    try std.testing.expectEqual(@as(u8, 90), document.layers.items[0].pixels.get(0, 0).blue);
    try std.testing.expectEqual(@as(u8, 255), document.selection.?.coverage(1, 1));
    try std.testing.expectEqual(core.profile.Profile.display_p3, document.profile);
    try std.testing.expectEqual(history_before + 1, session.editor.nodes.items.len);
    const current_layers = document.layers.items.len;
    const current_history = session.editor.nodes.items.len;
    try std.testing.expectError(error.ProjectChecksumMismatch, session.importLayers(bytes[0 .. bytes.len - 1]));
    try std.testing.expectEqual(current_layers, session.editor.document.layers.items.len);
    try std.testing.expectEqual(current_history, session.editor.nodes.items.len);
}

test "appending PSD and PZDOC preserves the clipping base across undo and redo" {
    var source = try core.Document.init(std.testing.allocator, 4, 2);
    defer source.deinit();
    try source.activePixels().set(1, 0, .white);
    try source.addLayer("Clipped ink");
    source.layers.items[source.active].clipping = true;
    try source.activePixels().fill(.black);
    for ([_][]const u8{ "stack.psd", "stack.pzdoc" }) |path| {
        const bytes = try core.formats.encode(std.testing.allocator, source, path);
        defer std.testing.allocator.free(bytes);
        var session = try Session.init(std.testing.allocator, 3, 2);
        defer session.deinit();
        try session.importLayers(bytes);
        try session.apply(.{ .op = .undo }, &.{});
        try std.testing.expectEqual(1, session.editor.document.layers.items.len);
        try session.apply(.{ .op = .redo }, &.{});
        const document = &session.editor.document;
        try std.testing.expect(document.layers.items[2].clipping);
        try std.testing.expect(document.layers.items[2].pixels.get(0, 0).eql(.black));
        var output = try document.composite();
        defer output.deinit();
        try std.testing.expect(output.get(0, 0).eql(.transparent));
        try std.testing.expect(output.get(1, 0).eql(.black));
    }
}

test "layer import shares the document decoders for project exchange formats" {
    var source = try core.Document.init(std.testing.allocator, 3, 2);
    defer source.deinit();
    try source.activePixels().set(0, 0, .{ .red = 180, .alpha = 255 });
    try source.addLayer("Top layer");
    try source.activePixels().set(1, 1, .{ .green = 170, .alpha = 255 });

    for ([_][]const u8{ "source.pzdoc", "source.pdn", "source.psd", "source.ora" }) |path| {
        const bytes = try core.formats.encode(std.testing.allocator, source, path);
        defer std.testing.allocator.free(bytes);
        var session = try Session.init(std.testing.allocator, 2, 2);
        defer session.deinit();
        try session.importLayers(bytes);
        try std.testing.expectEqual(@as(usize, 3), session.editor.document.layers.items.len);
        try std.testing.expectEqualStrings("Top layer", session.editor.document.layers.items[2].name);
        try std.testing.expectEqual(@as(u8, 170), session.editor.document.layers.items[2].pixels.get(1, 1).green);
        try std.testing.expectEqual(@as(u8, 0), session.editor.document.layers.items[2].pixels.get(2, 1).alpha);
        try std.testing.expectEqual(@as(usize, 1), session.editor.undoCount());
    }
}

test "layer import preserves pixels and text brought into view by negative offsets" {
    var source = try core.Document.init(std.testing.allocator, 40, 6);
    defer source.deinit();
    source.layers.items[0].group = true;
    source.layers.items[0].offset_x = -16;
    try source.addLayer("Visible pixel");
    try source.setParent(source.active, source.layers.items[0].id);
    source.layers.items[source.active].offset_x = -16;
    try source.activePixels().set(32, 2, .{ .red = 230, .green = 70, .blue = 40, .alpha = 255 });
    try source.addLayer("Editable text");
    try source.setParent(source.active, source.layers.items[0].id);
    source.layers.items[source.active].offset_x = -16;
    var text = try core.Text.initStyled(std.testing.allocator, "Visible", 32, 1, 7, .white, .{ .font_family = .monospace, .bold = true });
    defer text.deinit(std.testing.allocator);
    try source.setText(text, null);
    const bytes = try core.project.encode(std.testing.allocator, source);
    defer std.testing.allocator.free(bytes);

    var session = try Session.init(std.testing.allocator, 8, 6);
    defer session.deinit();
    try session.importLayers(bytes);

    const document = &session.editor.document;
    try std.testing.expectEqual(@as(i32, -16), document.layers.items[1].offset_x);
    try std.testing.expectEqual(@as(u8, 230), document.layers.items[2].pixels.get(0, 2).red);
    try std.testing.expectEqual(@as(u8, 0), document.layers.items[2].pixels.get(8, 2).alpha);
    try std.testing.expectEqual(@as(i32, 16), document.layers.items[2].offset_x);
    try std.testing.expectEqual(@as(i32, 16), document.layers.items[3].offset_x);
    try std.testing.expectEqual(@as(i32, 0), document.layers.items[3].text.?.horizontal);
    try std.testing.expectEqual(@as(i32, 1), document.layers.items[3].text.?.vertical);
    try std.testing.expectEqual(core.FontFamily.monospace, document.layers.items[3].text.?.font_family);
    try std.testing.expect(document.layers.items[3].text.?.bold);
    try std.testing.expectEqual(@as(usize, 1), session.editor.undoCount());
    try std.testing.expect(try session.editor.undo());
    try std.testing.expectEqual(@as(usize, 1), session.editor.document.layers.items.len);
}

test "move overlapping pixels uses snapshot and selection follows crop" {
    var session = try Session.init(std.testing.allocator, 8, 6);
    defer session.deinit();
    try session.editor.document.activePixels().set(1, 1, .white);
    try session.apply(.{ .op = .select_rectangle, .horizontal = 1, .vertical = 1, .right = 3, .bottom = 3 }, &.{});
    try session.apply(.{ .op = .move_pixels, .horizontal = 1 }, &.{});
    try std.testing.expectEqual(0, session.editor.document.activePixels().get(1, 1).alpha);
    try std.testing.expectEqual(255, session.editor.document.activePixels().get(2, 1).alpha);
    try session.apply(.{ .op = .crop_selection }, &.{});
    try std.testing.expectEqual(2, session.editor.document.width);
    try std.testing.expectEqual(2, session.editor.document.height);
    try std.testing.expectEqual(255, session.editor.document.activePixels().get(0, 0).alpha);
}

test "selection feather, grow and effect pipeline" {
    var session = try Session.init(std.testing.allocator, 12, 12);
    defer session.deinit();
    try std.testing.expectError(error.NoSelection, session.apply(.{ .op = .select_grow, .radius = 1 }, &.{}));
    try session.apply(.{ .op = .select_rectangle, .horizontal = 4, .vertical = 4, .right = 8, .bottom = 8 }, &.{});
    try session.apply(.{ .op = .select_grow, .radius = 1 }, &.{});
    try std.testing.expectEqual(255, session.editor.document.selection.?.coverage(3, 4));
    try session.apply(.{ .op = .select_feather, .radius = 1 }, &.{});
    const edge = session.editor.document.selection.?.coverage(3, 4);
    try std.testing.expect(edge > 0 and edge < 255);
    try session.apply(.{ .op = .rectangle, .right = 12, .bottom = 12, .filled = true, .color = "#336699" }, &.{});
    try session.apply(.{ .op = .effect, .stages = &.{ .{ .kind = .grayscale }, .{ .kind = .invert } } }, &.{});
    const pixel = session.editor.document.activePixels().get(6, 6);
    try std.testing.expect(pixel.red > 0x90 and pixel.red == pixel.green and pixel.green == pixel.blue);
}

test "gradient command passes the requested kind through the session" {
    var session = try Session.init(std.testing.allocator, 17, 17);
    defer session.deinit();
    try session.apply(.{ .op = .gradient, .horizontal = 8, .vertical = 8, .right = 16, .bottom = 8, .color = "#ffffff", .secondary = "#000000", .gradient_kind = .radial }, &.{});
    const pixels = session.editor.document.activePixels();
    try std.testing.expect(pixels.get(8, 8).red > pixels.get(12, 8).red);
    try std.testing.expect(pixels.get(12, 8).red > pixels.get(16, 8).red);
    try session.apply(.{ .op = .undo }, &.{});
    try session.apply(.{ .op = .gradient, .horizontal = 0, .vertical = 0, .right = 16, .bottom = 0, .color = "#ffffff", .secondary = "#000000" }, &.{});
    try std.testing.expect(session.editor.document.activePixels().get(0, 0).red > session.editor.document.activePixels().get(8, 0).red);
}

test "two-colour gradients honour repeat and dither without explicit stops" {
    var session = try Session.init(std.testing.allocator, 9, 1);
    defer session.deinit();
    var command: Command = .{ .op = .gradient, .right = 4, .bottom = 0, .color = "#000000", .secondary = "#ffffff", .gradient_repeat = .mirror };
    try session.apply(command, &.{});
    try std.testing.expectEqual(32, session.editor.document.activePixels().get(0, 0).red);
    try std.testing.expectEqual(32, session.editor.document.activePixels().get(7, 0).red);
    command.gradient_dither = true;
    try session.apply(command, &.{});
    try std.testing.expectEqual(31, session.editor.document.activePixels().get(0, 0).red);
}

test "gradient command passes colour stops and dithering through the session" {
    var session = try Session.init(std.testing.allocator, 16, 1);
    defer session.deinit();
    const stops = [_]core.tools.GradientStop{
        .{ .position = 0, .color = .black },
        .{ .position = 0.5, .color = core.Color.rgba(255, 0, 0, 255) },
        .{ .position = 1, .color = .white },
    };
    try session.apply(.{ .op = .gradient, .horizontal = 0, .right = 16, .gradient_stops = &stops, .gradient_dither = true }, &.{});
    const pixels = session.editor.document.activePixels();
    try std.testing.expectEqual(255, pixels.get(8, 0).red);
    try std.testing.expect(pixels.get(8, 0).green < pixels.get(15, 0).green);
}

test "move pixels scales a selection and history can jump" {
    var session = try Session.init(std.testing.allocator, 16, 16);
    defer session.deinit();
    try session.editor.document.activePixels().set(2, 2, .white);
    try session.apply(.{ .op = .select_rectangle, .horizontal = 2, .vertical = 2, .right = 4, .bottom = 4 }, &.{});
    try session.apply(.{ .op = .move_pixels, .scale_x = 2, .scale_y = 2, .filter = .nearest }, &.{});
    try std.testing.expectEqual(255, session.editor.document.activePixels().get(2, 2).alpha);
    try std.testing.expect(session.editor.document.selection.?.bounds().?.right >= 4);
    const undo = session.editor.undoCount();
    try std.testing.expect(undo >= 2);
    try session.apply(.{ .op = .history_jump, .history = 1 }, &.{});
    try std.testing.expectEqual(1, session.editor.undoCount());
    const json = try session.state(std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"history_position\":1") != null);
    try std.testing.expectError(error.InvalidHistoryPosition, session.apply(.{ .op = .history_jump, .history = 99 }, &.{}));
}

test "branching history keeps abandoned states reachable by id" {
    var session = try Session.init(std.testing.allocator, 8, 8);
    defer session.deinit();
    try session.apply(.{ .op = .select_all }, &.{});
    try session.apply(.{ .op = .rectangle, .right = 4, .bottom = 4, .filled = true, .color = "#ff0000" }, &.{});
    const abandoned = session.editor.nodes.items[session.editor.current].id;
    try session.apply(.{ .op = .undo }, &.{});
    try session.apply(.{ .op = .rectangle, .right = 2, .bottom = 2, .filled = true, .color = "#00ff00" }, &.{});
    try std.testing.expectEqual(2, session.editor.nodes.items[1].children.items.len);
    try session.apply(.{ .op = .history_jump, .history_id = abandoned }, &.{});
    try std.testing.expectEqual(255, session.editor.document.activePixels().get(3, 3).red);
    try std.testing.expectEqual(0, session.editor.document.activePixels().get(1, 1).green);
}

test "history thumbnails render each node's own state" {
    var session = try Session.init(std.testing.allocator, 8, 8);
    defer session.deinit();
    try session.apply(.{ .op = .rectangle, .right = 8, .bottom = 8, .filled = true, .color = "#ff0000" }, &.{});
    const painted = session.editor.nodes.items[session.editor.current].id;
    const open = session.editor.nodes.items[0].id;
    const painted_pixels = try session.historyThumbnail(std.testing.allocator, painted);
    defer std.testing.allocator.free(painted_pixels);
    const open_pixels = try session.historyThumbnail(std.testing.allocator, open);
    defer std.testing.allocator.free(open_pixels);
    try std.testing.expectEqual(painted_pixels.len, open_pixels.len);
    var painted_red: u8 = 0;
    for (0..painted_pixels.len / 4) |index| painted_red = @max(painted_red, painted_pixels[index * 4]);
    try std.testing.expectEqual(@as(u8, 255), painted_red);
    for (0..open_pixels.len / 4) |index| try std.testing.expectEqual(@as(u8, 0), open_pixels[index * 4 + 3]);
    try std.testing.expectError(error.InvalidHistoryPosition, session.historyThumbnail(std.testing.allocator, 9999));
}

test "mask grips keep locked pixels fixed while pixel grips reject locks" {
    var session = try Session.init(std.testing.allocator, 16, 16);
    defer session.deinit();
    try session.apply(.{ .op = .rectangle, .right = 4, .bottom = 4, .filled = true, .color = "#ff0000" }, &.{});
    try session.apply(.{ .op = .select_rectangle, .right = 4, .bottom = 4 }, &.{});
    try session.apply(.{ .op = .layer, .locked = true }, &.{});
    const grip: core.transform.Handle = .{ .edge = .{ .side = .right, .position = 2 } };
    try session.apply(.{ .op = .move_selection, .grip = grip, .drag = .{ .horizontal = 8, .vertical = 2 }, .filter = .nearest }, &.{});
    try std.testing.expectEqual(8, session.editor.document.selection.?.bounds().?.right);
    try std.testing.expectEqual(0, session.editor.document.activePixels().get(6, 2).alpha);
    try std.testing.expectError(error.LayerLocked, session.apply(.{ .op = .move_pixels, .horizontal = 2 }, &.{}));
}

test "layer edits without select keep the active layer while toggling visibility" {
    var session = try Session.init(std.testing.allocator, 8, 8);
    defer session.deinit();
    try session.apply(.{ .op = .rectangle, .right = 8, .bottom = 8, .filled = true, .color = "#ff0000" }, &.{});
    try session.apply(.{ .op = .add_layer, .name = "Top" }, &.{});
    try session.apply(.{ .op = .rectangle, .right = 4, .bottom = 4, .filled = true, .color = "#00ff00" }, &.{});
    try std.testing.expectEqual(@as(usize, 1), session.editor.document.active);
    const rendered = try session.render(std.testing.allocator);
    defer std.testing.allocator.free(rendered);
    const bottom_pixel = (7 * 8 + 7) * 4;
    try std.testing.expectEqual(@as(u8, 255), rendered[bottom_pixel]);
    try std.testing.expectEqual(@as(u8, 0), rendered[bottom_pixel + 1]);
    try std.testing.expectEqual(@as(u8, 255), rendered[bottom_pixel + 3]);

    try session.apply(.{ .op = .layer, .index = 0, .name = "Base", .select = false }, &.{});
    try std.testing.expectEqual(@as(usize, 1), session.editor.document.active);
    try std.testing.expectEqualStrings("Base", session.editor.document.layers.items[0].name);

    const history = session.editor.undoCount();
    try session.apply(.{ .op = .layer, .index = 0, .visible = false, .select = false }, &.{});
    try std.testing.expectEqual(@as(usize, 1), session.editor.document.active);
    try std.testing.expect(!session.editor.document.layers.items[0].visible);
    try std.testing.expectEqual(history + 1, session.editor.undoCount());
    try std.testing.expectEqual(true, session.editor.document.layers.items[1].visible);
    const toggled = try session.render(std.testing.allocator);
    defer std.testing.allocator.free(toggled);
    try std.testing.expectEqual(@as(u8, 0), toggled[bottom_pixel + 3]);
    try std.testing.expectEqual(@as(u8, 255), toggled[1]);
    try std.testing.expectEqual(@as(u8, 255), toggled[3]);

    try std.testing.expectError(error.InvalidLayer, session.apply(.{ .op = .layer, .index = 9, .select = false }, &.{}));

    try session.apply(.{ .op = .layer, .index = 0 }, &.{});
    try std.testing.expectEqual(@as(usize, 0), session.editor.document.active);
    const selected = try session.render(std.testing.allocator);
    defer std.testing.allocator.free(selected);
    try std.testing.expectEqual(@as(u8, 0), selected[bottom_pixel + 3]);
}
