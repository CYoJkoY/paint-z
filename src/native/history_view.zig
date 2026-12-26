const std = @import("std");
const Key = @import("localization.zig").Key;
const Rect = @import("ui.zig").Rect;
const History = @This();

pub const Node = struct { id: usize, parent: ?usize, label: []const u8, width: u32, height: u32 };
pub const Step = struct {
    id: usize,
    parent: ?usize,
    fork: bool,
    indent: i32,
    portrait: bool,
    label: ?Key,
    fallback: [48]u8 = @splat(0),
};

pub const pitch = 32;
pub const capacity = 6;
pub const chrome = 86;
pub const Preview = struct {
    id: ?usize = null,
    width: u32 = 0,
    height: u32 = 0,
    pixels: [24 * 24]u32 = undefined,
};

steps: [65]Step = undefined,
count: usize = 0,
current: usize = 0,
offset: usize = 0,
delta: i32 = 0,
stale: bool = true,
previews: [capacity]Preview = @splat(.{}),

pub fn list(bounds: Rect) Rect {
    return .{ .left = bounds.left + 12, .top = bounds.top + 80, .width = bounds.width - 24, .height = @max(0, bounds.height - chrome) };
}

pub fn visible(self: *const History, bounds: Rect) usize {
    return @min(self.count, capacity, @as(usize, @intCast(@divTrunc(list(bounds).height, pitch))));
}

pub fn first(self: *const History, bounds: Rect) usize {
    return @min(self.offset, self.count - self.visible(bounds));
}

pub fn update(self: *History, nodes: []const Node, active: usize, bounds: ?Rect) void {
    const follow = self.count == 0 or self.steps[self.current].id != active;
    self.count = 0;
    self.current = 0;
    self.stale = false;
    self.appendChildren(nodes, null, 0, active);
    if (follow) {
        const rows = if (bounds) |area| self.visible(area) else capacity;
        if (self.current < self.offset) self.offset = self.current;
        if (self.current >= self.offset + rows) self.offset = self.current + 1 -| rows;
    }
    if (bounds) |area| self.offset = self.first(area);
}

pub fn reveal(self: *History, bounds: Rect) void {
    const rows = self.visible(bounds);
    if (self.current < self.offset) self.offset = self.current;
    if (self.current >= self.offset + rows) self.offset = self.current + 1 -| rows;
    self.offset = self.first(bounds);
}

fn appendChildren(self: *History, nodes: []const Node, parent: ?usize, depth: i32, active: usize) void {
    var children: usize = 0;
    for (nodes) |node| if (node.parent == parent) {
        children += 1;
    };
    const indent = @min(4, depth + @as(i32, @intFromBool(children > 1)));
    for (nodes) |node| {
        if (node.parent != parent or self.count == self.steps.len) continue;
        const step = &self.steps[self.count];
        step.* = .{ .id = node.id, .parent = parent, .fork = children > 1, .indent = indent, .portrait = node.height > node.width, .label = labels.get(node.label) };
        if (step.label == null) {
            const length = @min(node.label.len, step.fallback.len);
            for (node.label[0..length], 0..) |byte, index| step.fallback[index] = if (byte == '_') ' ' else byte;
        }
        if (node.id == active) self.current = self.count;
        self.count += 1;
        self.appendChildren(nodes, node.id, indent, active);
    }
}

pub fn preview(self: *const History, id: usize) ?*const Preview {
    for (&self.previews) |*item| if (item.id == id) return item;
    return null;
}

pub fn reserve(self: *History, bounds: Rect) *Preview {
    const start = self.first(bounds);
    outer: for (&self.previews) |*item| {
        for (self.steps[start..][0..self.visible(bounds)]) |step| if (item.id == step.id) continue :outer;
        return item;
    }
    unreachable;
}

const labels = std.StaticStringMap(Key).initComptime(.{
    .{ "Open", .history_start },          .{ "stroke", .tool_brush },               .{ "pencil", .tool_pencil },              .{ "erase", .tool_eraser },
    .{ "dodge", .history_dodge },         .{ "burn", .history_burn },               .{ "auto_light", .action_auto_light },    .{ "line", .tool_line },
    .{ "rectangle", .tool_rectangle },    .{ "ellipse", .tool_ellipse },            .{ "flood", .tool_fill },                 .{ "select_wand", .tool_wand },
    .{ "select_none", .action_deselect }, .{ "paste", .status_pasted },             .{ "layer", .history_layer },             .{ "add_layer", .action_add_layer },
    .{ "delete_layer", .layer_delete },   .{ "duplicate_layer", .layer_duplicate }, .{ "join_up", .layer_merge_up },          .{ "join_down", .layer_merge_down },
    .{ "split_layer", .layer_split },     .{ "add_frame", .frame_new },             .{ "duplicate_frame", .frame_duplicate }, .{ "delete_frame", .frame_delete },
    .{ "frame_delay", .frame_duration },
});
