const std = @import("std");
const Surface = @import("surface.zig").Surface;
const blend = @import("blend.zig");
const Allocator = std.mem.Allocator;
const Selection = @import("selection.zig").Selection;

pub const Layer = struct {
    name: []u8,
    pixels: Surface,
    visible: bool = true,
    opacity: u8 = 255,
    mode: blend.Mode = .normal,
    text: ?@import("text.zig").Text = null,
    locked: bool = false,

    fn deinit(self: *Layer, allocator: Allocator) void {
        allocator.free(self.name);
        self.pixels.deinit();
        if (self.text) |*text| text.deinit(allocator);
    }

    fn clone(self: Layer, allocator: Allocator) !Layer {
        const name = try allocator.dupe(u8, self.name);
        errdefer allocator.free(name);
        var pixels = try self.pixels.clone();
        errdefer pixels.deinit();
        return .{ .name = name, .pixels = pixels, .visible = self.visible, .opacity = self.opacity, .mode = self.mode, .locked = self.locked, .text = if (self.text) |text| try text.clone(allocator) else null };
    }
};

pub const Document = struct {
    allocator: Allocator,
    width: u32,
    height: u32,
    layers: std.ArrayList(Layer) = .empty,
    active: usize = 0,
    selection: ?Selection = null,

    pub fn init(allocator: Allocator, width: u32, height: u32) !Document {
        try @import("surface.zig").validateDimensions(width, height);
        var self: Document = .{ .allocator = allocator, .width = width, .height = height };
        errdefer self.deinit();
        try self.addLayer("Background");
        return self;
    }

    pub fn deinit(self: *Document) void {
        if (self.selection) |*selection| selection.deinit();
        for (self.layers.items) |*layer| layer.deinit(self.allocator);
        self.layers.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clone(self: Document) !Document {
        var result: Document = .{ .allocator = self.allocator, .width = self.width, .height = self.height, .active = self.active };
        errdefer result.deinit();
        if (self.selection) |selection| result.selection = try selection.clone();
        try result.layers.ensureTotalCapacity(self.allocator, self.layers.items.len);
        for (self.layers.items) |layer| result.layers.appendAssumeCapacity(try layer.clone(self.allocator));
        return result;
    }

    pub fn activePixels(self: *Document) *Surface {
        return &self.layers.items[self.active].pixels;
    }

    pub fn editablePixels(self: *Document) !*Surface {
        const layer = &self.layers.items[self.active];
        if (layer.locked) return error.LayerLocked;
        if (layer.text != null) return error.RasterizeTextFirst;
        return &layer.pixels;
    }

    pub fn setText(self: *Document, text: @import("text.zig").Text, rendered: ?Surface) !void {
        const layer = &self.layers.items[self.active];
        if (layer.locked) return error.LayerLocked;
        var replacement = if (rendered) |pixels| try pixels.clone() else try text.render(self.allocator, self.width, self.height);
        errdefer replacement.deinit();
        const owned = try text.clone(self.allocator);
        if (layer.text) |*old| old.deinit(self.allocator);
        layer.pixels.deinit();
        layer.pixels = replacement;
        layer.text = owned;
    }

    pub fn rasterizeText(self: *Document) !void {
        const layer = &self.layers.items[self.active];
        if (layer.locked) return error.LayerLocked;
        if (layer.text) |*text| text.deinit(self.allocator);
        layer.text = null;
    }

    pub fn mergeDown(self: *Document) !void {
        if (self.active == 0) return error.NoLayerBelow;
        const lower = &self.layers.items[self.active - 1];
        const upper = &self.layers.items[self.active];
        if (lower.locked or upper.locked) return error.LayerLocked;
        if (!lower.visible or !upper.visible or lower.mode != .normal or lower.opacity != 255) return error.IncompatibleMerge;
        var merged = try lower.pixels.clone();
        errdefer merged.deinit();
        for (0..self.height) |row| for (0..self.width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            try merged.set(horizontal, vertical, blend.composite(merged.get(horizontal, vertical), upper.pixels.get(horizontal, vertical), upper.mode, upper.opacity));
        };
        if (lower.text) |*text| text.deinit(self.allocator);
        lower.text = null;
        lower.pixels.deinit();
        lower.pixels = merged;
        try self.removeLayer(self.active);
    }

    pub fn clearSelection(self: *Document) void {
        if (self.selection) |*selection| selection.deinit();
        self.selection = null;
    }

    pub fn setSelection(self: *Document, selection: Selection) !void {
        if (selection.mask.width != self.width or selection.mask.height != self.height) return error.DimensionMismatch;
        const replacement = try selection.clone();
        self.clearSelection();
        self.selection = replacement;
    }

    pub fn addLayer(self: *Document, name: []const u8) !void {
        if (self.layers.items.len >= 256) return error.TooManyLayers;
        if (name.len == 0 or name.len > 4096 or !std.unicode.utf8ValidateSlice(name)) return error.InvalidLayerName;
        var pixels = try Surface.init(self.allocator, self.width, self.height);
        errdefer pixels.deinit();
        const owned_name = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(owned_name);
        try self.layers.append(self.allocator, .{ .name = owned_name, .pixels = pixels });
        self.active = self.layers.items.len - 1;
    }

    pub fn duplicateLayer(self: *Document, index: usize) !void {
        if (index >= self.layers.items.len) return error.InvalidLayer;
        if (self.layers.items.len >= 256) return error.TooManyLayers;
        var duplicate = try self.layers.items[index].clone(self.allocator);
        errdefer duplicate.deinit(self.allocator);
        try self.layers.insert(self.allocator, index + 1, duplicate);
        self.active = index + 1;
    }

    pub fn removeLayer(self: *Document, index: usize) !void {
        if (index >= self.layers.items.len) return error.InvalidLayer;
        if (self.layers.items.len == 1) return error.LastLayer;
        var removed = self.layers.orderedRemove(index);
        removed.deinit(self.allocator);
        if (self.active > index) self.active -= 1;
        self.active = @min(self.active, self.layers.items.len - 1);
    }

    pub fn moveLayer(self: *Document, source: usize, destination: usize) !void {
        if (source >= self.layers.items.len or destination >= self.layers.items.len) return error.InvalidLayer;
        const moved = self.layers.items[source];
        if (source < destination) {
            std.mem.copyForwards(Layer, self.layers.items[source..destination], self.layers.items[source + 1 .. destination + 1]);
        } else {
            std.mem.copyBackwards(Layer, self.layers.items[destination + 1 .. source + 1], self.layers.items[destination..source]);
        }
        self.layers.items[destination] = moved;
        if (self.active == source) self.active = destination else if (source < self.active and self.active <= destination) self.active -= 1 else if (destination <= self.active and self.active < source) self.active += 1;
    }

    pub fn renameLayer(self: *Document, index: usize, name: []const u8) !void {
        if (index >= self.layers.items.len) return error.InvalidLayer;
        if (name.len == 0 or name.len > 4096 or !std.unicode.utf8ValidateSlice(name)) return error.InvalidLayerName;
        const replacement = try self.allocator.dupe(u8, name);
        self.allocator.free(self.layers.items[index].name);
        self.layers.items[index].name = replacement;
    }

    pub fn composite(self: Document) !Surface {
        var result = try Surface.init(self.allocator, self.width, self.height);
        errdefer result.deinit();
        for (self.layers.items) |layer| {
            if (!layer.visible or layer.opacity == 0) continue;
            for (0..self.height) |row| for (0..self.width) |column| {
                const horizontal: i32 = @intCast(column);
                const vertical: i32 = @intCast(row);
                try result.set(horizontal, vertical, blend.composite(result.get(horizontal, vertical), layer.pixels.get(horizontal, vertical), layer.mode, layer.opacity));
            };
        }
        return result;
    }

    pub fn flatten(self: *Document) !void {
        var flattened = try self.composite();
        errdefer flattened.deinit();
        const name = try self.allocator.dupe(u8, "Flattened");
        self.clearSelection();
        for (self.layers.items) |*layer| layer.deinit(self.allocator);
        self.layers.clearRetainingCapacity();
        self.layers.appendAssumeCapacity(.{ .name = name, .pixels = flattened });
        self.active = 0;
    }
};

test "layer ordering, visibility, opacity and flatten" {
    var doc = try Document.init(std.testing.allocator, 3, 2);
    defer doc.deinit();
    try doc.activePixels().fill(.white);
    try doc.addLayer("Ink");
    try doc.activePixels().set(1, 1, .black);
    doc.layers.items[1].opacity = 128;
    var output = try doc.composite();
    defer output.deinit();
    try std.testing.expectEqual(127, output.get(1, 1).red);
    try doc.moveLayer(1, 0);
    try std.testing.expectEqual(0, doc.active);
    try doc.flatten();
    try std.testing.expect(doc.activePixels().get(1, 1).eql(.white));
    try std.testing.expectError(error.LastLayer, doc.removeLayer(0));
}
