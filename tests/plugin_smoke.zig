const std = @import("std");
const paintz = @import("paintz");
const host = @import("plugin_host");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3) return error.InvalidArguments;
    const original = paintz.Color.rgba(20, 40, 60, 128);
    var document = try paintz.Document.init(init.gpa, 2, 1);
    document.activePixels().set(0, 0, original) catch |err| {
        document.deinit();
        return err;
    };
    var editor = try paintz.Editor.initWithDocument(document);
    defer editor.deinit();

    if (host.apply(init.io, &editor, args[2])) |_| {
        return error.IncompatibleLibraryAccepted;
    } else |err| if (err != error.PluginMissingEntry) return err;
    if (editor.undoCount() != 0 or !editor.document.activePixels().get(0, 0).eql(original)) return error.FailedPluginChangedDocument;

    try host.apply(init.io, &editor, args[1]);
    const expected = paintz.Color.rgba(235, 215, 195, 128);
    if (editor.undoCount() != 1 or !editor.document.activePixels().get(0, 0).eql(expected)) return error.UnexpectedPluginOutput;
    if (!try editor.undo() or !editor.document.activePixels().get(0, 0).eql(original)) return error.PluginUndoFailed;
}
