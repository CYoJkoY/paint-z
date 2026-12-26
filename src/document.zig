const std = @import("std");
const surface = @import("surface.zig");
const Surface = surface.Surface;
const tile_side = surface.tile_side;
const Color = @import("color.zig").Color;
const blend = @import("blend.zig");
const Allocator = std.mem.Allocator;
const Selection = @import("selection.zig").Selection;
const Rect = @import("tools.zig").Rect;

pub const Layer = struct {
    name: []u8,
    pixels: Surface,
    visible: bool = true,
    opacity: u8 = 255,
    mode: blend.Mode = .normal,
    text: ?@import("text.zig").Text = null,
    locked: bool = false,
    id: u32 = 0,
    parent: ?u32 = null,
    group: bool = false,
    joined: bool = false,
    frame: u8 = 0,
    clipping: bool = false,
    offset_x: i32 = 0,
    offset_y: i32 = 0,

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
        var result = self;
        result.name = name;
        result.pixels = pixels;
        result.text = if (self.text) |text| try text.clone(allocator) else null;
        return result;
    }
};

pub const Offset = struct { horizontal: i32, vertical: i32 };
pub const max_frames = 256;
pub const default_delay = 10;

pub const VectorSource = struct {
    bytes: []const u8,
    layer_id: u32,
    references: usize = 1,

    fn release(self: *VectorSource, allocator: Allocator) void {
        if (@atomicRmw(usize, &self.references, .Sub, 1, .acq_rel) == 1) {
            allocator.free(self.bytes);
            allocator.destroy(self);
        }
    }
};

pub const Document = struct {
    allocator: Allocator,
    width: u32,
    height: u32,
    layers: std.ArrayList(Layer) = .empty,
    active: usize = 0,
    selection: ?Selection = null,
    next_layer_id: u32 = 1,
    profile: @import("profile.zig").Profile = .srgb,
    icc: ?[]u8 = null,
    vector: ?*VectorSource = null,
    frame_count: u16 = 1,
    frame_delays: [max_frames]u16 = @splat(default_delay),

    pub fn init(allocator: Allocator, width: u32, height: u32) !Document {
        try @import("surface.zig").validateDimensions(width, height);
        var self: Document = .{ .allocator = allocator, .width = width, .height = height };
        errdefer self.deinit();
        try self.addLayer("Background");
        return self;
    }

    pub fn deinit(self: *Document) void {
        if (self.vector) |source| source.release(self.allocator);
        if (self.icc) |bytes| self.allocator.free(bytes);
        if (self.selection) |*selection| selection.deinit();
        for (self.layers.items) |*layer| layer.deinit(self.allocator);
        self.layers.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clone(self: Document) !Document {
        var result: Document = .{ .allocator = self.allocator, .width = self.width, .height = self.height, .active = self.active, .next_layer_id = self.next_layer_id, .profile = self.profile, .frame_count = self.frame_count, .frame_delays = self.frame_delays };
        errdefer result.deinit();
        if (self.vector) |source| {
            _ = @atomicRmw(usize, &source.references, .Add, 1, .monotonic);
            result.vector = source;
        }
        if (self.icc) |bytes| result.icc = try self.allocator.dupe(u8, bytes);
        if (self.selection) |selection| result.selection = try selection.clone();
        try result.layers.ensureTotalCapacity(self.allocator, self.layers.items.len);
        for (self.layers.items) |layer| result.layers.appendAssumeCapacity(try layer.clone(self.allocator));
        return result;
    }

    pub fn setVector(self: *Document, layer_id: u32, bytes: []const u8) !void {
        const source = try self.allocator.create(VectorSource);
        errdefer self.allocator.destroy(source);
        source.* = .{ .layer_id = layer_id, .bytes = try self.allocator.dupe(u8, bytes) };
        if (self.vector) |previous| previous.release(self.allocator);
        self.vector = source;
    }

    pub fn activePixels(self: *Document) *Surface {
        return &self.layers.items[self.active].pixels;
    }

    pub fn activeFrame(self: Document) u8 {
        return self.layers.items[self.active].frame;
    }

    pub fn selectFrame(self: *Document, frame: usize) !void {
        if (frame >= self.frame_count) return error.InvalidFrame;
        if (frame == self.activeFrame()) return;
        var index = self.layers.items.len;
        while (index > 0) {
            index -= 1;
            const layer = self.layers.items[index];
            if (layer.frame == frame and layer.parent == null) {
                self.active = index;
                return;
            }
        }
        return error.InvalidFrame;
    }

    pub fn insertFrame(self: *Document, duplicate: bool) !void {
        const source = self.activeFrame();
        const frame = @as(usize, source) + 1;
        const layers = self.layers.items.len;
        var count: usize = 0;
        for (self.layers.items) |layer| if (layer.frame == source) {
            count += 1;
        };
        if (!duplicate) count = 1;
        if (self.frame_count >= max_frames) return error.TooManyFrames;
        if (layers + count > 256 or self.next_layer_id > std.math.maxInt(u32) - count) return error.TooManyLayers;
        try self.layers.ensureUnusedCapacity(self.allocator, count);
        var selected = layers;
        if (duplicate) {
            var ids: [256]u32 = @splat(0);
            errdefer {
                for (self.layers.items[layers..]) |*layer| layer.deinit(self.allocator);
                self.layers.shrinkRetainingCapacity(layers);
            }
            for (self.layers.items[0..layers], 0..) |layer, index| {
                if (layer.frame != source) continue;
                var copy = try layer.clone(self.allocator);
                copy.id = self.next_layer_id + @as(u32, @intCast(self.layers.items.len - layers));
                ids[index] = copy.id;
                if (index == self.active) selected = self.layers.items.len;
                self.layers.appendAssumeCapacity(copy);
            }
            for (self.layers.items[layers..]) |*copy| if (copy.parent) |parent| {
                copy.parent = ids[self.layerIndex(parent).?];
            };
            self.next_layer_id += @intCast(count);
        } else try self.addLayer("Layer");
        for (self.layers.items[0..layers]) |*layer| if (layer.frame >= frame) {
            layer.frame += 1;
        };
        for (self.layers.items[layers..]) |*layer| layer.frame = @intCast(frame);
        std.mem.copyBackwards(u16, self.frame_delays[frame + 1 .. self.frame_count + 1], self.frame_delays[frame..self.frame_count]);
        self.frame_delays[frame] = if (duplicate) self.frame_delays[source] else default_delay;
        self.frame_count += 1;
        self.active = selected;
    }

    pub fn deleteFrame(self: *Document) !void {
        if (self.frame_count == 1) return error.LastFrame;
        const frame = self.activeFrame();
        var index = self.layers.items.len;
        while (index > 0) {
            index -= 1;
            const layer = &self.layers.items[index];
            if (layer.frame == frame) {
                var removed = self.layers.orderedRemove(index);
                removed.deinit(self.allocator);
            } else if (layer.frame > frame) layer.frame -= 1;
        }
        const previous = frame -| 1;
        for (self.layers.items, 0..) |layer, slot| if (layer.frame == previous and layer.parent == null) {
            self.active = slot;
        };
        const start: usize = frame;
        std.mem.copyForwards(u16, self.frame_delays[start .. self.frame_count - 1], self.frame_delays[start + 1 .. self.frame_count]);
        self.frame_count -= 1;
    }

    pub fn keepActiveFrame(self: *Document) void {
        const frame = self.activeFrame();
        var index = self.layers.items.len;
        while (index > 0) {
            index -= 1;
            if (self.layers.items[index].frame != frame) {
                var removed = self.layers.orderedRemove(index);
                removed.deinit(self.allocator);
                if (index < self.active) self.active -= 1;
            } else self.layers.items[index].frame = 0;
        }
        self.frame_count = 1;
        self.frame_delays[0] = default_delay;
    }

    pub fn adjacentLayer(self: Document, index: usize, higher: bool) ?usize {
        const layer = self.layers.items[index];
        var cursor = index;
        while (true) {
            if (higher) {
                cursor += 1;
                if (cursor >= self.layers.items.len) return null;
            } else {
                if (cursor == 0) return null;
                cursor -= 1;
            }
            const other = self.layers.items[cursor];
            if (other.parent == layer.parent and other.frame == layer.frame) return cursor;
        }
    }

    pub fn joinLayers(self: *Document, higher: bool) !void {
        const neighbor = self.adjacentLayer(self.active, higher) orelse return error.IncompatibleMerge;
        const lower = @min(neighbor, self.active);
        const upper = @max(neighbor, self.active);
        const first = self.layers.items[lower];
        const second = self.layers.items[upper];
        if (first.locked or second.locked) return error.LayerLocked;
        for (self.layers.items, 0..) |layer, index| {
            if (layer.frame != first.frame) continue;
            var parent = layer.parent;
            var depth: usize = 0;
            var nested = false;
            while (parent) |id| {
                if (id == first.id or id == second.id) nested = true;
                depth += 1;
                parent = self.layers.items[self.layerIndex(id).?].parent;
            }
            if ((nested or index == lower or index == upper) and depth >= 32) return error.InvalidParent;
        }
        try self.addLayer(second.name);
        var group = self.layers.pop().?;
        group.group = true;
        group.joined = true;
        group.parent = first.parent;
        self.layers.items[lower].parent = group.id;
        self.layers.items[upper].parent = group.id;
        self.layers.insertAssumeCapacity(lower, group);
        self.active = lower;
    }

    pub fn splitLayer(self: *Document) !void {
        const group = self.layers.items[self.active];
        if (!group.joined) return error.NotJoinedLayer;
        if (group.locked) return error.LayerLocked;
        var children: [256]Layer = undefined;
        var count: usize = 0;
        for (self.layers.items) |layer| {
            if (layer.parent != group.id) continue;
            children[count] = layer;
            children[count].parent = group.parent;
            count += 1;
        }
        if (count == 0) return self.removeLayer(self.active);
        var output: [256]Layer = undefined;
        var length: usize = 0;
        for (self.layers.items) |layer| {
            if (layer.id == group.id) {
                @memcpy(output[length..][0..count], children[0..count]);
                length += count;
                self.active = length - 1;
            } else if (layer.parent != group.id) {
                output[length] = layer;
                length += 1;
            }
        }
        var removed = group;
        removed.deinit(self.allocator);
        self.layers.shrinkRetainingCapacity(length);
        @memcpy(self.layers.items, output[0..length]);
    }

    pub fn editablePixels(self: *Document) !*Surface {
        const layer = &self.layers.items[self.active];
        if (layer.group) return error.GroupHasNoPixels;
        var ancestor = layer.parent;
        while (ancestor) |id| {
            const parent = self.layers.items[self.layerIndex(id) orelse return error.InvalidParent];
            if (parent.locked) return error.LayerLocked;
            ancestor = parent.parent;
        }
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
        const lower_index = self.adjacentLayer(self.active, false) orelse return error.NoLayerBelow;
        const lower = &self.layers.items[lower_index];
        const upper = &self.layers.items[self.active];
        if (lower.group or upper.group or lower.parent != upper.parent or lower.clipping != upper.clipping or lower.offset_x != upper.offset_x or lower.offset_y != upper.offset_y) return error.IncompatibleMerge;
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
        self.active = lower_index;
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
        if (self.next_layer_id == std.math.maxInt(u32)) return error.TooManyLayers;
        const frame = if (self.layers.items.len == 0) 0 else self.activeFrame();
        try self.layers.append(self.allocator, .{ .name = owned_name, .pixels = pixels, .id = self.next_layer_id, .frame = frame });
        self.next_layer_id += 1;
        self.active = self.layers.items.len - 1;
    }

    pub fn duplicateLayer(self: *Document, index: usize) !void {
        if (index >= self.layers.items.len) return error.InvalidLayer;
        var indices: [256]usize = undefined;
        indices[0] = index;
        var count: usize = 1;
        for (self.layers.items, 0..) |layer, slot| {
            var parent = layer.parent;
            while (parent) |id| {
                if (id == self.layers.items[index].id) {
                    indices[count] = slot;
                    count += 1;
                    break;
                }
                parent = self.layers.items[self.layerIndex(id).?].parent;
            }
        }
        if (self.layers.items.len + count > 256 or self.next_layer_id > std.math.maxInt(u32) - count) return error.TooManyLayers;
        var copies: [256]Layer = undefined;
        var initialized: usize = 0;
        errdefer for (copies[0..initialized]) |*copy| copy.deinit(self.allocator);
        for (indices[0..count], 0..) |slot, position| {
            copies[position] = try self.layers.items[slot].clone(self.allocator);
            initialized += 1;
            copies[position].id = self.next_layer_id + @as(u32, @intCast(position));
            if (position != 0) {
                const parent = self.layerIndex(copies[position].parent.?).?;
                const parent_slot = std.mem.findScalar(usize, indices[0..count], parent).?;
                copies[position].parent = self.next_layer_id + @as(u32, @intCast(parent_slot));
            }
        }
        try self.layers.insertSlice(self.allocator, index + 1, copies[0..count]);
        self.next_layer_id += @intCast(count);
        self.active = index + 1;
    }

    pub fn removeLayer(self: *Document, index: usize) !void {
        if (index >= self.layers.items.len) return error.InvalidLayer;
        const frame = self.layers.items[index].frame;
        const sibling = self.adjacentLayer(index, true) orelse self.adjacentLayer(index, false);
        var replacement: ?u32 = if (sibling) |slot| self.layers.items[slot].id else null;
        if (replacement == null) for (self.layers.items, 0..) |layer, slot| if (slot != index and layer.frame == frame) {
            replacement = layer.id;
            if (slot > index) break;
        };
        if (replacement == null) return error.LastLayer;
        const removed_id = self.layers.items[index].id;
        for (self.layers.items) |*layer| if (layer.parent == removed_id) {
            layer.parent = self.layers.items[index].parent;
        };
        var removed = self.layers.orderedRemove(index);
        removed.deinit(self.allocator);
        if (self.active == index) self.active = self.layerIndex(replacement.?).? else if (self.active > index) self.active -= 1;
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

    pub fn layerIndex(self: Document, id: u32) ?usize {
        for (self.layers.items, 0..) |layer, index| if (layer.id == id) return index;
        return null;
    }

    pub fn setParent(self: *Document, index: usize, parent: ?u32) !void {
        if (index >= self.layers.items.len) return error.InvalidLayer;
        var ancestor = parent;
        var depth: usize = 0;
        while (ancestor) |id| {
            if (id == self.layers.items[index].id or depth >= 32) return error.InvalidParent;
            const item = self.layers.items[self.layerIndex(id) orelse return error.InvalidParent];
            if (!item.group or item.frame != self.layers.items[index].frame) return error.InvalidParent;
            ancestor = item.parent;
            depth += 1;
        }
        self.layers.items[index].parent = parent;
    }

    pub fn offset(self: Document, index: usize) Offset {
        var result: Offset = .{ .horizontal = self.layers.items[index].offset_x, .vertical = self.layers.items[index].offset_y };
        var parent = self.layers.items[index].parent;
        while (parent) |id| {
            const layer = self.layers.items[self.layerIndex(id).?];
            result.horizontal +|= layer.offset_x;
            result.vertical +|= layer.offset_y;
            parent = layer.parent;
        }
        return result;
    }

    pub fn assignIcc(self: *Document, bytes: []const u8) !void {
        try @import("profile.zig").validate(bytes);
        const owned = try self.allocator.dupe(u8, bytes);
        if (self.icc) |old| self.allocator.free(old);
        self.icc = owned;
    }

    pub fn convertProfile(self: *Document, destination: @import("profile.zig").Profile) !void {
        if (self.icc != null) return error.CustomIccConversionUnsupported;
        for (self.layers.items) |*layer| {
            for (0..self.height) |row| for (0..self.width) |column| {
                const horizontal: i32 = @intCast(column);
                const vertical: i32 = @intCast(row);
                try layer.pixels.set(horizontal, vertical, @import("profile.zig").convert(layer.pixels.get(horizontal, vertical), self.profile, destination));
            };
        }
        self.profile = destination;
    }

    pub fn composite(self: Document) !Surface {
        return self.compositeRegion(.{ .left = 0, .top = 0, .right = @intCast(self.width), .bottom = @intCast(self.height) });
    }

    pub fn samplingSurface(self: Document, merged: bool) !Surface {
        if (merged) return self.composite();
        const layer = self.layers.items[self.active];
        if (layer.group) return self.compositeGroupContents(self.active);
        const origin = self.offset(self.active);
        if (origin.horizontal == 0 and origin.vertical == 0) return layer.pixels.clone();
        var pixels = try Surface.init(self.allocator, self.width, self.height);
        errdefer pixels.deinit();
        try compositeSurface(&pixels, layer.pixels, origin.horizontal, origin.vertical, .normal, 255, null, self.fullRegion());
        return pixels;
    }

    pub fn compositeFrame(self: Document, frame: usize) !Surface {
        return self.compositeFrameRegion(frame, self.fullRegion());
    }

    pub fn compositeFrameRegion(self: Document, frame: usize, region: Rect) !Surface {
        if (frame >= self.frame_count) return error.InvalidFrame;
        if (region.left < 0 or region.top < 0 or region.right > self.width or region.bottom > self.height or region.left >= region.right or region.top >= region.bottom) return error.InvalidRegion;
        return self.compositeChildren(@intCast(frame), null, 0, 0, 0, region);
    }

    fn fullRegion(self: Document) Rect {
        return .{ .left = 0, .top = 0, .right = @intCast(self.width), .bottom = @intCast(self.height) };
    }

    pub fn compositeRegion(self: Document, region: Rect) !Surface {
        if (region.left < 0 or region.top < 0 or region.right < region.left or region.bottom < region.top or region.right > self.width or region.bottom > self.height) return error.InvalidRegion;
        return self.compositeChildren(self.activeFrame(), null, 0, 0, 0, region);
    }

    pub fn compositeGroupContents(self: Document, index: usize) !Surface {
        if (index >= self.layers.items.len) return error.InvalidLayer;
        const group = self.layers.items[index];
        if (!group.group) return error.InvalidLayer;
        return self.compositeChildren(group.frame, group.id, group.offset_x, group.offset_y, 1, self.fullRegion());
    }

    /// Alpha coverage taken from the layer a clipping layer is attached to.
    const Clip = struct { pixels: Surface, offset_x: i32, offset_y: i32, opacity: u8 };

    fn compositeSurface(result: *Surface, source: Surface, offset_x: i32, offset_y: i32, mode: blend.Mode, opacity: u8, clip: ?Clip, region: Rect) !void {
        const left = @max(0, region.left -| offset_x);
        const top = @max(0, region.top -| offset_y);
        const right = @min(@as(i32, @intCast(source.width)), region.right -| offset_x);
        const bottom = @min(@as(i32, @intCast(source.height)), region.bottom -| offset_y);
        if (right <= left or bottom <= top) return;
        const start_x: usize = @intCast(left);
        const start_y: usize = @intCast(top);
        const end_x: usize = @intCast(right);
        const end_y: usize = @intCast(bottom);
        const result_width: i32 = @intCast(result.width);
        const result_height: i32 = @intCast(result.height);
        for (start_y / tile_side..(end_y - 1) / tile_side + 1) |tile_row| for (start_x / tile_side..(end_x - 1) / tile_side + 1) |tile_column| {
            const tile_index = tile_row * source.columns + tile_column;
            if (!source.hasAllocatedTile(tile_index)) continue;
            const source_pixels = source.tiles[tile_index].?.pixels;
            const source_left = tile_column * tile_side;
            const source_top = tile_row * tile_side;
            const tile_width = @min(tile_side, end_x - source_left);
            const tile_height = @min(tile_side, end_y - source_top);
            for (@max(start_y, source_top) - source_top..tile_height) |row| {
                const source_y: i32 = @intCast(source_top + row);
                const destination_y = source_y +| offset_y;
                if (destination_y < 0 or destination_y >= result_height) continue;
                var cached_index: usize = std.math.maxInt(usize);
                var destination_pixels: []Color = undefined;
                const source_row = source_pixels[row * tile_side ..][0..tile_width];
                const replaces = mode == .normal and opacity == 255 and clip == null;
                var column = @max(start_x, source_left) - source_left;
                while (column < tile_width) : (column += 1) {
                    // An opaque normal layer replaces the backdrop wherever it
                    // is fully covered, so a run of opaque source pixels is
                    // copied segment by segment at destination tile edges
                    // without reading or blending what is underneath.
                    if (replaces and source_row[column].alpha == 255) {
                        var run: usize = 0;
                        while (column + run < tile_width and source_row[column + run].alpha == 255) run += 1;
                        const destination_start: i32 = @as(i32, @intCast(source_left + column)) +| offset_x;
                        // Pixels of the run that fall outside the canvas are
                        // dropped exactly as the general path would drop them.
                        const visible_start = @max(destination_start, 0);
                        const visible_end = @min(destination_start + @as(i32, @intCast(run)), result_width);
                        if (visible_start < visible_end) {
                            const destination_row: usize = @intCast(destination_y);
                            var source_column = column + @as(usize, @intCast(visible_start - destination_start));
                            var destination_column: usize = @intCast(visible_start);
                            var remaining: usize = @intCast(visible_end - visible_start);
                            while (remaining > 0) {
                                const tile_start = destination_column % tile_side;
                                const in_tile = @min(remaining, tile_side - tile_start);
                                const run_pixels = try result.writableTile((destination_row / tile_side) * result.columns + destination_column / tile_side);
                                const destination_offset = (destination_row % tile_side) * tile_side + tile_start;
                                @memcpy(run_pixels[destination_offset..][0..in_tile], source_row[source_column..][0..in_tile]);
                                source_column += in_tile;
                                destination_column += in_tile;
                                remaining -= in_tile;
                            }
                        }
                        // The loop's continue expression advances past the run.
                        column += run - 1;
                        continue;
                    }
                    const source_x: i32 = @intCast(source_left + column);
                    const destination_x = source_x +| offset_x;
                    if (destination_x < 0 or destination_x >= result_width) continue;
                    const destination_column: usize = @intCast(destination_x);
                    const destination_row: usize = @intCast(destination_y);
                    const destination_index = (destination_row / tile_side) * result.columns + destination_column / tile_side;
                    if (destination_index != cached_index) {
                        destination_pixels = try result.writableTile(destination_index);
                        cached_index = destination_index;
                    }
                    const destination_offset = (destination_row % tile_side) * tile_side + destination_column % tile_side;
                    var foreground = source_pixels[row * tile_side + column];
                    if (clip) |coverage| {
                        const mask = coverage.pixels.get(destination_x - coverage.offset_x, destination_y - coverage.offset_y);
                        foreground.alpha = @intCast((@as(u32, foreground.alpha) * @as(u32, @import("color.zig").scale(mask.alpha, coverage.opacity)) + 127) / 255);
                    }
                    if (foreground.alpha == 0) continue;
                    if (mode == .normal and opacity == 255 and foreground.alpha == 255) {
                        destination_pixels[destination_offset] = foreground;
                        continue;
                    }
                    destination_pixels[destination_offset] = blend.composite(destination_pixels[destination_offset], foreground, mode, opacity);
                }
            }
        };
    }

    pub fn mergedSamplePixels(self: Document) !Surface {
        if (self.active >= self.layers.items.len or self.layers.items[self.active].group) return error.InvalidLayer;
        var composite_pixels = try self.composite();
        defer composite_pixels.deinit();
        var sampled = try Surface.init(self.allocator, self.width, self.height);
        errdefer sampled.deinit();
        const layer_offset = self.offset(self.active);
        for (0..self.height) |row| for (0..self.width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            try sampled.set(horizontal, vertical, composite_pixels.get(horizontal +| layer_offset.horizontal, vertical +| layer_offset.vertical));
        };
        return sampled;
    }

    fn compositeChildren(self: Document, frame: u8, parent: ?u32, offset_x: i32, offset_y: i32, depth: usize, region: Rect) anyerror!Surface {
        var result = try Surface.init(self.allocator, self.width, self.height);
        errdefer result.deinit();
        var clipping: ClipState = .{};
        defer clipping.deinit();
        try self.compositeInto(&result, &clipping, frame, parent, offset_x, offset_y, depth, region);
        return result;
    }

    const ClipState = struct {
        base: ?Clip = null,
        owned: ?Surface = null,

        fn deinit(self: *ClipState) void {
            if (self.owned) |*pixels| pixels.deinit();
            self.owned = null;
        }
    };

    fn compositeInto(self: Document, result: *Surface, clipping: *ClipState, frame: u8, parent: ?u32, offset_x: i32, offset_y: i32, depth: usize, region: Rect) anyerror!void {
        if (depth > 32) return error.InvalidParent;
        for (self.layers.items) |layer| {
            if (layer.parent != parent or layer.frame != frame) continue;
            const horizontal_offset = offset_x +| layer.offset_x;
            const vertical_offset = offset_y +| layer.offset_y;
            if (layer.joined and layer.visible and layer.opacity == 255 and layer.mode == .normal and !layer.clipping) {
                try self.compositeInto(result, clipping, frame, layer.id, horizontal_offset, vertical_offset, depth + 1, region);
                continue;
            }
            var children: ?Surface = if (layer.group) try self.compositeChildren(frame, layer.id, horizontal_offset, vertical_offset, depth + 1, region) else null;
            var kept = false;
            defer if (children) |*pixels| if (!kept) pixels.deinit();
            if (layer.visible and layer.opacity != 0) {
                const clip: ?Clip = if (layer.clipping) clipping.base else null;
                if (children) |pixels| {
                    try compositeSurface(result, pixels, 0, 0, layer.mode, layer.opacity, clip, region);
                } else {
                    try compositeSurface(result, layer.pixels, horizontal_offset, vertical_offset, layer.mode, layer.opacity, clip, region);
                }
            }
            if (layer.clipping) continue;
            clipping.deinit();
            if (children) |pixels| {
                clipping.owned = pixels;
                clipping.base = .{ .pixels = pixels, .offset_x = 0, .offset_y = 0, .opacity = if (layer.visible) layer.opacity else 0 };
                kept = true;
            } else {
                clipping.base = .{ .pixels = layer.pixels, .offset_x = horizontal_offset, .offset_y = vertical_offset, .opacity = if (layer.visible) layer.opacity else 0 };
            }
        }
    }

    pub fn flatten(self: *Document) !void {
        if (self.next_layer_id == std.math.maxInt(u32)) return error.TooManyLayers;
        const frame = self.activeFrame();
        var flattened = try self.composite();
        errdefer flattened.deinit();
        const name = try self.allocator.dupe(u8, "Flattened");
        self.clearSelection();
        var index = self.layers.items.len;
        while (index > 0) {
            index -= 1;
            if (self.layers.items[index].frame == frame) {
                var removed = self.layers.orderedRemove(index);
                removed.deinit(self.allocator);
            }
        }
        self.active = self.layers.items.len;
        self.layers.appendAssumeCapacity(.{ .name = name, .pixels = flattened, .id = self.next_layer_id, .frame = frame });
        self.next_layer_id += 1;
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

test "sparse compositing preserves transparent pixels and clips offset tiles" {
    var doc = try Document.init(std.testing.allocator, 65, 40);
    defer doc.deinit();
    try doc.activePixels().set(0, 0, .white);
    try doc.activePixels().set(1, 0, .white);
    try doc.activePixels().set(32, 31, Color.rgba(255, 0, 0, 128));
    try doc.activePixels().set(64, 38, .black);
    try doc.activePixels().set(64, 39, .black);
    doc.layers.items[0].offset_x = -1;
    doc.layers.items[0].offset_y = 1;

    var composite_pixels = try doc.composite();
    defer composite_pixels.deinit();
    try std.testing.expectEqual(Color.transparent, composite_pixels.get(0, 0));
    try std.testing.expectEqual(Color.rgba(255, 255, 255, 255), composite_pixels.get(0, 1));
    try std.testing.expectEqual(Color.rgba(255, 0, 0, 128), composite_pixels.get(31, 32));
    try std.testing.expectEqual(Color.rgba(0, 0, 0, 255), composite_pixels.get(63, 39));
    try std.testing.expectEqual(Color.transparent, composite_pixels.get(64, 39));
}

test "opaque normal layer replaces destination pixels exactly" {
    var doc = try Document.init(std.testing.allocator, 2, 1);
    defer doc.deinit();
    try doc.activePixels().set(0, 0, Color.rgba(20, 30, 40, 100));
    try doc.addLayer("Opaque");
    try doc.activePixels().set(0, 0, Color.rgba(200, 100, 50, 255));
    var composite_pixels = try doc.composite();
    defer composite_pixels.deinit();
    try std.testing.expectEqual(Color.rgba(200, 100, 50, 255), composite_pixels.get(0, 0));
    try std.testing.expectEqual(Color.transparent, composite_pixels.get(1, 0));
}

test "opaque normal runs match per-pixel compositing across tile edges" {
    const width = 140;
    const height = 70;
    var doc = try Document.init(std.testing.allocator, width, height);
    defer doc.deinit();
    // A patterned backdrop makes a missed or shifted copy visible, and the
    // offsets move the run across tile boundaries and past both canvas edges.
    for (0..height) |row| for (0..width) |column| {
        try doc.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@truncate(column * 7), @truncate(row * 5), 90, 255));
    };
    try doc.addLayer("Opaque");
    for (0..height) |row| for (0..width) |column| {
        if ((column + row) % 37 == 0) continue;
        try doc.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@truncate(column), @truncate(row * 3), 200, 255));
    };
    const offsets = [_]struct { horizontal: i32, vertical: i32 }{
        .{ .horizontal = -3, .vertical = 2 },
        .{ .horizontal = -37, .vertical = -5 },
        .{ .horizontal = 131, .vertical = 61 },
    };
    for (offsets) |offset| {
        doc.layers.items[1].offset_x = offset.horizontal;
        doc.layers.items[1].offset_y = offset.vertical;
        var actual = try doc.composite();
        defer actual.deinit();
        for (0..height) |row| for (0..width) |column| {
            const horizontal: i32 = @intCast(column);
            const vertical: i32 = @intCast(row);
            const foreground = doc.layers.items[1].pixels.get(horizontal - offset.horizontal, vertical - offset.vertical);
            const expected = if (foreground.alpha == 255) foreground else blend.composite(doc.layers.items[0].pixels.get(horizontal, vertical), foreground, .normal, 255);
            try std.testing.expectEqual(expected, actual.get(horizontal, vertical));
        };
    }
}

test "groups composite child offsets and inherit edit locks" {
    var doc = try Document.init(std.testing.allocator, 8, 4);
    defer doc.deinit();
    try doc.addLayer("Group");
    const group_id = doc.layers.items[doc.active].id;
    doc.layers.items[doc.active].group = true;
    doc.layers.items[doc.active].offset_x = 1;
    try doc.addLayer("Child");
    try doc.setParent(doc.active, group_id);
    doc.layers.items[doc.active].offset_x = 2;
    try doc.activePixels().set(0, 1, .{ .red = 255, .alpha = 255 });
    doc.layers.items[1].locked = true;
    try std.testing.expectError(error.LayerLocked, doc.editablePixels());
    doc.layers.items[1].locked = false;
    var output = try doc.composite();
    defer output.deinit();
    try std.testing.expectEqual(@as(u8, 255), output.get(3, 1).red);
    try std.testing.expectEqual(@as(u8, 0), output.get(0, 1).alpha);
}

test "clipping layers are masked by the base layer alpha" {
    var doc = try Document.init(std.testing.allocator, 2, 1);
    defer doc.deinit();
    try doc.activePixels().set(0, 0, .white);
    try doc.addLayer("Ink");
    doc.layers.items[doc.active].clipping = true;
    try doc.activePixels().fill(.black);
    var output = try doc.composite();
    defer output.deinit();
    try std.testing.expectEqual(@as(u8, 255), output.get(0, 0).alpha);
    try std.testing.expectEqual(@as(u8, 0), output.get(0, 0).red);
    try std.testing.expectEqual(@as(u8, 0), output.get(1, 0).alpha);
    doc.layers.items[1].clipping = false;
    var unclipped = try doc.composite();
    defer unclipped.deinit();
    try std.testing.expectEqual(@as(u8, 255), unclipped.get(1, 0).alpha);
}

test "merged sampling maps the visible composite into the active layer coordinates" {
    var doc = try Document.init(std.testing.allocator, 8, 4);
    defer doc.deinit();
    try doc.activePixels().set(3, 1, .{ .red = 255, .alpha = 255 });
    try doc.addLayer("Offset target");
    doc.layers.items[doc.active].offset_x = 2;
    doc.layers.items[doc.active].offset_y = -1;

    var sampled = try doc.mergedSamplePixels();
    defer sampled.deinit();
    try std.testing.expectEqual(@as(u8, 255), sampled.get(1, 2).red);
    try std.testing.expectEqual(@as(u8, 0), sampled.get(3, 1).alpha);
}

test "region composite matches the cropped full composite" {
    var doc = try Document.init(std.testing.allocator, 80, 55);
    defer doc.deinit();
    for (0..55) |row| for (0..80) |column| {
        try doc.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@truncate(column * 3), @truncate(row * 4), 40, 255));
    };
    try doc.addLayer("Offset ink");
    doc.layers.items[doc.active].offset_x = -5;
    doc.layers.items[doc.active].offset_y = 3;
    doc.layers.items[doc.active].opacity = 160;
    doc.layers.items[doc.active].mode = .multiply;
    for (0..55) |row| for (0..80) |column| {
        if ((column * 5 + row) % 7 != 0) try doc.activePixels().set(@intCast(column), @intCast(row), Color.rgba(@truncate(column * 9), 120, @truncate(row * 6), 200));
    };
    try doc.addLayer("Group");
    const group = doc.layers.items[doc.active].id;
    doc.layers.items[doc.active].group = true;
    doc.layers.items[doc.active].offset_x = 2;
    doc.layers.items[doc.active].offset_y = -1;
    doc.layers.items[doc.active].opacity = 200;
    try doc.addLayer("Group child");
    try doc.setParent(doc.active, group);
    doc.layers.items[doc.active].offset_x = -3;
    for (0..55) |row| for (0..80) |column| {
        if ((column + row * 3) % 5 == 0) try doc.activePixels().set(@intCast(column), @intCast(row), Color.rgba(220, @truncate(row * 4), @truncate(column * 2), 170));
    };
    try doc.addLayer("Clipped");
    doc.layers.items[doc.active].clipping = true;
    doc.layers.items[doc.active].mode = .overlay;
    try doc.activePixels().fill(Color.rgba(180, 60, 240, 230));

    var full = try doc.composite();
    defer full.deinit();
    const regions = [_]Rect{
        .{ .left = 0, .top = 0, .right = 80, .bottom = 55 },
        .{ .left = 3, .top = 2, .right = 40, .bottom = 31 },
        .{ .left = 31, .top = 30, .right = 79, .bottom = 55 },
        .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
        .{ .left = 79, .top = 54, .right = 80, .bottom = 55 },
    };
    for (regions) |region| {
        var cropped = try doc.compositeRegion(region);
        defer cropped.deinit();
        const width: usize = @intCast(region.right - region.left);
        const height: usize = @intCast(region.bottom - region.top);
        for (0..height) |row| for (0..width) |column| {
            const horizontal = region.left + @as(i32, @intCast(column));
            const vertical = region.top + @as(i32, @intCast(row));
            try std.testing.expectEqual(full.get(horizontal, vertical), cropped.get(horizontal, vertical));
        };
    }
    try std.testing.expectError(error.InvalidRegion, doc.compositeRegion(.{ .left = -1, .top = 0, .right = 4, .bottom = 4 }));
    try std.testing.expectError(error.InvalidRegion, doc.compositeRegion(.{ .left = 0, .top = 0, .right = 81, .bottom = 4 }));
    try std.testing.expectError(error.InvalidRegion, doc.compositeRegion(.{ .left = 5, .top = 0, .right = 4, .bottom = 4 }));
}
