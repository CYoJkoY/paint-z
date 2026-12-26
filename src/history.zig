const std = @import("std");
const Document = @import("document.zig").Document;
const Allocator = std.mem.Allocator;
const Surface = @import("surface.zig").Surface;
const Patch = @import("surface.zig").Patch;

/// One committed state in the history tree. Documents share their pixel tiles
/// through copy-on-write surfaces, so a node only costs layer metadata and the
/// tile pointer arrays, never a copy of unchanged pixels.
const Node = struct {
    document: Document,
    label: []u8,
    parent: ?usize,
    children: std.ArrayListUnmanaged(usize) = .empty,
    patches: []const []Patch = &.{},
    id: usize = 0,
};

pub const Branch = struct { id: usize, parent: ?usize, label: []const u8, tiles: usize, width: u32, height: u32 };

pub const Editor = struct {
    document: Document,
    /// Index 0 is the initial state; every later node is one committed edit.
    nodes: std.ArrayList(Node) = .empty,
    current: usize = 0,
    history_limit: usize = 64,
    editing: bool = false,
    next_id: usize = 1,

    pub fn init(allocator: Allocator, width: u32, height: u32) !Editor {
        const document = try Document.init(allocator, width, height);
        return initWithDocument(document);
    }

    pub fn initWithDocument(document: Document) !Editor {
        errdefer {
            var owned = document;
            owned.deinit();
        }
        const allocator = document.allocator;
        var snapshot = try document.clone();
        errdefer snapshot.deinit();
        var nodes: std.ArrayList(Node) = .empty;
        errdefer nodes.deinit(allocator);
        const label = try allocator.dupe(u8, "Open");
        errdefer allocator.free(label);
        try nodes.append(allocator, .{ .document = snapshot, .label = label, .parent = null });
        return .{ .document = document, .nodes = nodes };
    }

    pub fn deinit(self: *Editor) void {
        std.debug.assert(!self.editing);
        for (self.nodes.items) |*node| {
            for (node.patches) |patches| {
                for (patches) |patch| patch.deinit(self.document.allocator);
                self.document.allocator.free(patches);
            }
            self.document.allocator.free(node.patches);
            node.document.deinit();
            self.document.allocator.free(node.label);
            node.children.deinit(self.document.allocator);
        }
        self.nodes.deinit(self.document.allocator);
        self.document.deinit();
    }

    pub fn replaceDocument(self: *Editor, document: Document) !void {
        if (self.editing) return error.EditInProgress;
        var snapshot = try document.clone();
        errdefer snapshot.deinit();
        const label = try document.allocator.dupe(u8, "Open");
        errdefer document.allocator.free(label);
        var nodes: std.ArrayList(Node) = .empty;
        errdefer nodes.deinit(document.allocator);
        try nodes.append(document.allocator, .{ .document = snapshot, .label = label, .parent = null });
        self.deinit();
        self.* = .{ .document = document, .nodes = nodes };
    }

    pub fn begin(self: *Editor, label: []const u8) !Edit {
        if (self.editing) return error.EditInProgress;
        var working = try self.document.clone();
        errdefer working.deinit();
        const owned_label = try self.document.allocator.dupe(u8, label);
        self.editing = true;
        return .{ .editor = self, .document = working, .label = owned_label };
    }

    /// Current position as an index into `labels()`.
    pub fn position(self: *const Editor) usize {
        var depth: usize = 0;
        var index: ?usize = self.nodes.items[self.current].parent;
        while (index) |value| : (index = self.nodes.items[value].parent) depth += 1;
        return depth;
    }

    pub fn undoCount(self: *const Editor) usize {
        return self.position();
    }

    /// Number of retained nodes reachable from the current node by redo.
    pub fn redoCount(self: *const Editor) usize {
        var count: usize = 0;
        var index = self.current;
        while (self.nodes.items[index].children.items.len > 0) {
            index = self.nodes.items[index].children.items[self.nodes.items[index].children.items.len - 1];
            count += 1;
        }
        return count;
    }

    pub fn undo(self: *Editor) !bool {
        if (self.editing) return error.EditInProgress;
        const parent = self.nodes.items[self.current].parent orelse return false;
        var replacement = try self.materialize(parent);
        errdefer replacement.deinit();
        self.document.deinit();
        self.current = parent;
        self.document = replacement;
        return true;
    }

    pub fn redo(self: *Editor) !bool {
        if (self.editing) return error.EditInProgress;
        const children = self.nodes.items[self.current].children.items;
        if (children.len == 0) return false;
        const next = children[children.len - 1];
        var replacement = try self.materialize(next);
        errdefer replacement.deinit();
        self.document.deinit();
        self.current = next;
        self.document = replacement;
        return true;
    }

    /// Moves to the node at `target` on the current path, where 0 is the
    /// initial state and `position()` is the current one.
    pub fn jump(self: *Editor, target: usize) !void {
        if (self.editing) return error.EditInProgress;
        const depth = self.position();
        if (target == depth) return;
        if (target > depth + self.redoCount()) return error.InvalidHistoryPosition;
        var index = self.current;
        if (target < depth) {
            var remaining = depth - target;
            while (remaining > 0) : (remaining -= 1) index = self.nodes.items[index].parent.?;
        } else {
            var remaining = target - depth;
            while (remaining > 0) : (remaining -= 1) {
                const children = self.nodes.items[index].children.items;
                index = children[children.len - 1];
            }
        }
        try self.seek(self.nodes.items[index].id);
    }

    pub fn seek(self: *Editor, id: usize) !void {
        if (self.editing) return error.EditInProgress;
        var target: ?usize = null;
        for (self.nodes.items, 0..) |node, index| if (node.id == id) {
            target = index;
            break;
        };
        const index = target orelse return error.InvalidHistoryPosition;
        const replacement = try self.materialize(index);
        self.document.deinit();
        self.document = replacement;
        self.current = index;
        var child = index;
        while (self.nodes.items[child].parent) |parent| {
            const siblings = self.nodes.items[parent].children.items;
            for (siblings, 0..) |value, slot| if (value == child) {
                std.mem.swap(usize, &siblings[slot], &siblings[siblings.len - 1]);
                break;
            };
            child = parent;
        }
    }

    fn materialize(self: *const Editor, index: usize) !Document {
        const node = self.nodes.items[index];
        var result = try node.document.clone();
        errdefer result.deinit();
        if (node.parent) |parent| {
            var previous = try self.materialize(parent);
            defer previous.deinit();
            for (result.layers.items, 0..) |*layer, slot| {
                if (previous.layerIndex(layer.id)) |previous_slot| {
                    const old = previous.layers.items[previous_slot].pixels;
                    if (old.width == layer.pixels.width and old.height == layer.pixels.height) {
                        const pixels = try old.clone();
                        layer.pixels.deinit();
                        layer.pixels = pixels;
                    }
                }
                layer.pixels.applyPatches(node.patches[slot]);
            }
        }
        return result;
    }

    pub fn branches(self: *const Editor, allocator: Allocator) ![]Branch {
        const result = try allocator.alloc(Branch, self.nodes.items.len);
        for (self.nodes.items, result) |node, *branch| {
            var tiles: usize = 0;
            for (node.patches) |patches| tiles += patches.len;
            branch.* = .{
                .id = node.id,
                .parent = if (node.parent) |parent| self.nodes.items[parent].id else null,
                .label = node.label,
                .tiles = tiles,
                .width = node.document.width,
                .height = node.document.height,
            };
        }
        return result;
    }

    /// Materializes the full document state of a history node by id.
    pub fn materializedDocument(self: *const Editor, id: usize) !Document {
        for (self.nodes.items, 0..) |node, index| if (node.id == id) return self.materialize(index);
        return error.InvalidHistoryPosition;
    }

    /// Labels along the current path, oldest first; index `position()` is the
    /// current state.
    pub fn labels(self: *const Editor) !std.ArrayListUnmanaged([]const u8) {
        const allocator = self.document.allocator;
        var result: std.ArrayListUnmanaged([]const u8) = .empty;
        errdefer result.deinit(allocator);
        try result.ensureTotalCapacity(allocator, self.position() + self.redoCount() + 1);
        var index: ?usize = self.current;
        var slot = self.position() + 1;
        while (index) |value| {
            slot -= 1;
            result.items.len = @max(result.items.len, slot + 1);
            result.items[slot] = self.nodes.items[value].label;
            index = self.nodes.items[value].parent;
        }
        var next = self.current;
        while (self.nodes.items[next].children.items.len > 0) {
            const children = self.nodes.items[next].children.items;
            next = children[children.len - 1];
            result.appendAssumeCapacity(self.nodes.items[next].label);
        }
        return result;
    }

    fn prune(self: *Editor) void {
        while (self.nodes.items.len > @max(2, self.history_limit + 1)) {
            var candidate: ?usize = null;
            var seen: usize = 0;
            while (seen < self.nodes.items.len) : (seen += 1) {
                if (seen == 0 or seen == self.current) continue;
                if (self.nodes.items[seen].children.items.len != 0) continue;
                if (candidate == null or seen < candidate.?) candidate = seen;
            }
            const index = candidate orelse {
                const child = self.nodes.items[0].children.items[0];
                const snapshot = self.materialize(child) catch return;
                self.nodes.items[child].document.deinit();
                self.nodes.items[child].document = snapshot;
                self.freePatches(child);
                self.nodes.items[child].parent = null;
                self.detach(0);
                continue;
            };
            self.detach(index);
        }
    }

    fn freePatches(self: *Editor, index: usize) void {
        const allocator = self.document.allocator;
        for (self.nodes.items[index].patches) |patches| {
            for (patches) |patch| patch.deinit(allocator);
            allocator.free(patches);
        }
        allocator.free(self.nodes.items[index].patches);
        self.nodes.items[index].patches = &.{};
    }

    fn detach(self: *Editor, index: usize) void {
        const allocator = self.document.allocator;
        const node = &self.nodes.items[index];
        if (node.parent) |parent| {
            const siblings = &self.nodes.items[parent].children;
            for (siblings.items, 0..) |child, sibling_index| {
                if (child == index) {
                    _ = siblings.orderedRemove(sibling_index);
                    break;
                }
            }
        }
        node.document.deinit();
        self.freePatches(index);
        allocator.free(node.label);
        node.children.deinit(allocator);
        _ = self.nodes.orderedRemove(index);
        if (self.current > index) self.current -= 1;
        for (self.nodes.items) |*remaining| {
            if (remaining.parent) |*parent| {
                if (parent.* > index) parent.* -= 1;
            }
            for (remaining.children.items) |*child| {
                if (child.* > index) child.* -= 1;
            }
        }
    }
};

pub const Edit = struct {
    editor: *Editor,
    document: Document,
    label: []u8,
    finished: bool = false,

    pub fn deinit(self: *Edit) void {
        if (self.finished) return;
        self.document.deinit();
        self.editor.document.allocator.free(self.label);
        self.editor.editing = false;
        self.finished = true;
    }

    /// Appends the edited document as a child of the current node. Previous
    /// redo branches stay in the tree instead of being discarded.
    pub fn commit(self: *Edit) !void {
        if (self.finished) return error.EditFinished;
        const editor = self.editor;
        const allocator = editor.document.allocator;
        var snapshot = try self.document.clone();
        errdefer snapshot.deinit();
        const patches = try allocator.alloc([]Patch, snapshot.layers.items.len);
        var initialized: usize = 0;
        errdefer {
            for (patches[0..initialized]) |layer_patches| {
                for (layer_patches) |patch| patch.deinit(allocator);
                allocator.free(layer_patches);
            }
            allocator.free(patches);
        }
        for (snapshot.layers.items, 0..) |*layer, slot| {
            const previous_slot = editor.document.layerIndex(layer.id);
            patches[slot] = try layer.pixels.changes(if (previous_slot) |index| editor.document.layers.items[index].pixels else null);
            initialized += 1;
            layer.pixels.clearTiles();
        }
        try editor.nodes.ensureUnusedCapacity(allocator, 1);
        try editor.nodes.items[editor.current].children.ensureUnusedCapacity(allocator, 1);
        const index = editor.nodes.items.len;
        editor.nodes.appendAssumeCapacity(.{ .document = snapshot, .label = self.label, .parent = editor.current, .patches = patches, .id = editor.next_id });
        editor.next_id += 1;
        editor.nodes.items[editor.current].children.appendAssumeCapacity(index);
        editor.current = index;
        editor.document.deinit();
        editor.document = self.document;
        editor.editing = false;
        self.finished = true;
        editor.prune();
    }
};

test "transactions roll back and branching keeps abandoned redo nodes" {
    var editor = try Editor.init(std.testing.allocator, 8, 8);
    defer editor.deinit();
    {
        var edit = try editor.begin("Cancelled stroke");
        defer edit.deinit();
        try edit.document.activePixels().set(0, 0, .black);
        try std.testing.expectError(error.EditInProgress, editor.undo());
    }
    try std.testing.expect(editor.document.activePixels().get(0, 0).eql(.transparent));
    {
        var edit = try editor.begin("Add layer and draw");
        defer edit.deinit();
        try edit.document.addLayer("Ink");
        try edit.document.activePixels().set(0, 0, .black);
        try edit.commit();
    }
    try std.testing.expect(try editor.undo());
    try std.testing.expectEqual(1, editor.document.layers.items.len);
    try std.testing.expect(try editor.redo());
    try std.testing.expectEqual(2, editor.document.layers.items.len);
    try std.testing.expect(try editor.undo());
    {
        var edit = try editor.begin("New branch");
        defer edit.deinit();
        try edit.document.renameLayer(0, "Paper");
        try edit.commit();
    }
    try std.testing.expect(!try editor.redo());
    try std.testing.expectEqual(3, editor.nodes.items.len);
    try std.testing.expectEqual(2, editor.nodes.items[0].children.items.len);
}

test "history jumps along the current path and rejects invalid positions" {
    var editor = try Editor.init(std.testing.allocator, 4, 4);
    defer editor.deinit();
    for ([_][]const u8{ "one", "two", "three" }) |label| {
        var edit = try editor.begin(label);
        defer edit.deinit();
        try edit.document.addLayer(label);
        try edit.commit();
    }
    var names = try editor.labels();
    defer names.deinit(std.testing.allocator);
    try std.testing.expectEqual(4, names.items.len);
    try std.testing.expectEqualStrings("one", names.items[1]);
    try std.testing.expectEqualStrings("three", names.items[3]);
    try std.testing.expectEqual(3, editor.position());
    try editor.jump(1);
    try std.testing.expectEqual(2, editor.document.layers.items.len);
    try std.testing.expectEqual(2, editor.redoCount());
    try editor.jump(3);
    try std.testing.expectEqual(4, editor.document.layers.items.len);
    try std.testing.expectError(error.InvalidHistoryPosition, editor.jump(9));
}

test "history keeps edits within the branch budget" {
    var editor = try Editor.init(std.testing.allocator, 4, 4);
    defer editor.deinit();
    editor.history_limit = 4;
    for ([_][]const u8{ "one", "two", "three", "four" }) |label| {
        var edit = try editor.begin(label);
        defer edit.deinit();
        try edit.document.addLayer(label);
        try edit.commit();
    }
    try std.testing.expectEqual(5, editor.nodes.items.len);
    try std.testing.expectEqual(4, editor.position());
    try std.testing.expect(try editor.undo());
    try std.testing.expectEqualStrings("three", editor.nodes.items[editor.current].label);
}

test "history prunes old roots and abandoned leaves while retaining tile contents" {
    var editor = try Editor.init(std.testing.allocator, 16, 4);
    defer editor.deinit();
    editor.history_limit = 3;
    for (0..8) |column| {
        var edit = try editor.begin("stroke");
        defer edit.deinit();
        try edit.document.activePixels().set(@intCast(column), 0, .black);
        try edit.commit();
        try std.testing.expect(editor.nodes.items.len <= 4);
    }
    try std.testing.expectEqual(5, editor.nodes.items[0].id);
    try std.testing.expectError(error.InvalidHistoryPosition, editor.seek(4));
    for (5..9) |id| {
        try editor.seek(id);
        for (0..8) |column| {
            try std.testing.expectEqual(@as(u8, if (column < id) 255 else 0), editor.document.activePixels().get(@intCast(column), 0).alpha);
        }
    }
    try std.testing.expect(try editor.undo());
    var branch = try editor.begin("alternate stroke");
    defer branch.deinit();
    try branch.document.activePixels().set(12, 1, .white);
    try branch.commit();
    try std.testing.expectEqual(4, editor.nodes.items.len);
    try std.testing.expectError(error.InvalidHistoryPosition, editor.seek(8));
    const branch_id = editor.nodes.items[editor.current].id;
    try editor.seek(7);
    try std.testing.expectEqual(0, editor.document.activePixels().get(12, 1).alpha);
    try editor.seek(branch_id);
    try std.testing.expectEqual(255, editor.document.activePixels().get(12, 1).alpha);
    try std.testing.expectEqual(255, editor.document.activePixels().get(0, 0).alpha);
}

test "patches record only affected tiles and seek restores abandoned branches" {
    var editor = try Editor.init(std.testing.allocator, 96, 64);
    defer editor.deinit();
    var edit = try editor.begin("Corner");
    defer edit.deinit();
    try edit.document.activePixels().set(2, 3, .black);
    try edit.commit();
    try std.testing.expectEqual(1, editor.nodes.items[1].patches[0].len);

    var second = try editor.begin("Other corner");
    defer second.deinit();
    try second.document.activePixels().set(70, 40, .white);
    try second.commit();
    const branch_id = editor.nodes.items[2].id;
    try editor.seek(editor.nodes.items[1].id);
    try std.testing.expectEqual(0, editor.document.activePixels().get(70, 40).alpha);
    try std.testing.expectEqual(255, editor.document.activePixels().get(2, 3).alpha);
    const branches = try editor.branches(std.testing.allocator);
    defer std.testing.allocator.free(branches);
    try std.testing.expectEqual(3, branches.len);
    try editor.seek(branch_id);
    try std.testing.expectEqual(255, editor.document.activePixels().get(70, 40).alpha);
    try std.testing.expectEqual(255, editor.document.activePixels().get(2, 3).alpha);
    try std.testing.expectError(error.InvalidHistoryPosition, editor.seek(999));
}

fn allocationScenario(allocator: Allocator) !void {
    var editor = try Editor.init(allocator, 40, 40);
    defer editor.deinit();
    var edit = try editor.begin("Allocation test");
    defer edit.deinit();
    try edit.document.addLayer("Ink");
    try edit.document.activePixels().set(1, 1, .black);
    try edit.commit();
    _ = try editor.undo();
    _ = try editor.redo();
    try editor.jump(0);
    try editor.jump(1);
}

test "transaction allocation failures release all partial ownership" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationScenario, .{});
}
