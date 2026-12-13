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
}

test "transaction allocation failures release all partial ownership" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, allocationScenario, .{});
}
