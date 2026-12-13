const std = @import("std");
const Document = @import("document.zig").Document;
const Allocator = std.mem.Allocator;

const Entry = struct { document: Document, label: []u8 };

pub const Editor = struct {
    document: Document,
    undo_stack: std.ArrayList(Entry) = .empty,
    redo_stack: std.ArrayList(Entry) = .empty,
    history_limit: usize = 64,
    editing: bool = false,

    pub fn init(allocator: Allocator, width: u32, height: u32) !Editor {
        return .{ .document = try Document.init(allocator, width, height) };
    }

    pub fn deinit(self: *Editor) void {
        std.debug.assert(!self.editing);
        self.clearStack(&self.undo_stack);
        self.clearStack(&self.redo_stack);
        self.undo_stack.deinit(self.document.allocator);
        self.redo_stack.deinit(self.document.allocator);
        self.document.deinit();
    }

    pub fn replaceDocument(self: *Editor, document: Document) !void {
        if (self.editing) return error.EditInProgress;
        self.deinit();
        self.* = .{ .document = document };
    }

    fn clearStack(self: *Editor, stack: *std.ArrayList(Entry)) void {
        for (stack.items) |*entry| {
            entry.document.deinit();
            self.document.allocator.free(entry.label);
        }
        stack.clearRetainingCapacity();
    }

    pub fn begin(self: *Editor, label: []const u8) !Edit {
        if (self.editing) return error.EditInProgress;
        var working = try self.document.clone();
        errdefer working.deinit();
        const owned_label = try self.document.allocator.dupe(u8, label);
        self.editing = true;
        return .{ .editor = self, .document = working, .label = owned_label };
    }

    pub fn undo(self: *Editor) !bool {
        return self.transfer(&self.undo_stack, &self.redo_stack);
    }

    pub fn redo(self: *Editor) !bool {
        return self.transfer(&self.redo_stack, &self.undo_stack);
    }

    /// Moves the document to `target` past edits, where 0 is the oldest retained
    /// state and `undo_stack.items.len` is the current one.
    pub fn jump(self: *Editor, target: usize) !void {
        if (self.editing) return error.EditInProgress;
        const total = self.undo_stack.items.len;
        if (target > total + self.redo_stack.items.len) return error.InvalidHistoryPosition;
        const allocator = self.document.allocator;
        if (target < total) {
            const count = total - target;
            try self.redo_stack.ensureUnusedCapacity(allocator, count);
            var index: usize = 0;
            while (index < count) : (index += 1) {
                const previous = self.undo_stack.pop().?;
                self.redo_stack.appendAssumeCapacity(.{ .document = self.document, .label = previous.label });
                self.document = previous.document;
            }
        } else if (target > total) {
            const count = target - total;
            try self.undo_stack.ensureTotalCapacity(allocator, target);
            var index: usize = 0;
            while (index < count) : (index += 1) {
                const next = self.redo_stack.pop().?;
                self.undo_stack.appendAssumeCapacity(.{ .document = self.document, .label = next.label });
                self.document = next.document;
            }
        }
    }

    pub fn labels(self: Editor) !std.ArrayListUnmanaged([]const u8) {
        var result: std.ArrayListUnmanaged([]const u8) = .empty;
        errdefer result.deinit(self.document.allocator);
        try result.ensureTotalCapacity(self.document.allocator, self.undo_stack.items.len + self.redo_stack.items.len);
        for (self.undo_stack.items) |entry| result.appendAssumeCapacity(entry.label);
        var index = self.redo_stack.items.len;
        while (index > 0) {
            index -= 1;
            result.appendAssumeCapacity(self.redo_stack.items[index].label);
        }
        return result;
    }

    fn transfer(self: *Editor, source: *std.ArrayList(Entry), destination: *std.ArrayList(Entry)) !bool {
        if (self.editing) return error.EditInProgress;
        if (source.items.len == 0) return false;
        try destination.ensureUnusedCapacity(self.document.allocator, 1);
        const previous = source.pop().?;
        destination.appendAssumeCapacity(.{ .document = self.document, .label = previous.label });
        self.document = previous.document;
        return true;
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

    pub fn commit(self: *Edit) !void {
        if (self.finished) return error.EditFinished;
        const editor = self.editor;
        const allocator = editor.document.allocator;
        try editor.undo_stack.ensureUnusedCapacity(allocator, 1);
        editor.clearStack(&editor.redo_stack);
        editor.undo_stack.appendAssumeCapacity(.{ .document = editor.document, .label = self.label });
        editor.document = self.document;
        editor.editing = false;
        self.finished = true;
        while (editor.undo_stack.items.len > editor.history_limit) {
            var oldest = editor.undo_stack.orderedRemove(0);
            oldest.document.deinit();
            allocator.free(oldest.label);
        }
    }
};

test "transactions roll back, undo metadata and invalidate redo on branching" {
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
    var edit = try editor.begin("New branch");
    defer edit.deinit();
    try edit.document.renameLayer(0, "Paper");
    try edit.commit();
    try std.testing.expect(!try editor.redo());
}

test "history jumps in both directions preserving order" {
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
    try std.testing.expectEqualStrings("one", names.items[0]);
    try std.testing.expectEqualStrings("three", names.items[2]);
    try editor.jump(1);
    try std.testing.expectEqual(2, editor.document.layers.items.len);
    try std.testing.expectEqual(2, editor.redo_stack.items.len);
    try editor.jump(3);
    try std.testing.expectEqual(4, editor.document.layers.items.len);
    try std.testing.expectError(error.InvalidHistoryPosition, editor.jump(9));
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
