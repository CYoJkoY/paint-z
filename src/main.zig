const std = @import("std");
const paintz = @import("paintz");
const Color = paintz.Color;
const Io = std.Io;

const usage =
    \\paint-z - a small raster editor core
    \\
    \\Usage:
    \\  paint-z info <file.pzdoc>
    \\  paint-z export <file.pzdoc> <output.png|output.ppm>
    \\  paint-z script <commands.txt> [output.png]
    \\  paint-z demo [output.png]
    \\
    \\Script commands (one per line, a line starting with '#' is a comment):
    \\  new <width> <height>
    \\  open <file.pzdoc>
    \\  save <file.pzdoc>
    \\  add-layer <name>
    \\  duplicate-layer <index>
    \\  remove-layer <index>
    \\  move-layer <from> <to>
    \\  select-layer <index>
    \\  rename-layer <index> <name>
    \\  layer-opacity <index> <0-255>
    \\  layer-blend <index> <mode>
    \\  layer-visible <index> <true|false>
    \\  fill <#rrggbb[aa]>
    \\  stroke <#rrggbb[aa]> <diameter> <x1> <y1> [<x2> <y2> ...]
    \\  rect <#rrggbb[aa]> <left> <top> <right> <bottom> [filled]
    \\  ellipse <#rrggbb[aa]> <left> <top> <right> <bottom> [filled]
    \\  flood <x> <y> <#rrggbb[aa]> [tolerance]
    \\  gradient <#rrggbb[aa]> <#rrggbb[aa]> <x1> <y1> <x2> <y2>
    \\  resize <width> <height> [nearest|bilinear]
    \\  crop <left> <top> <right> <bottom>
    \\  flip-h | flip-v | rotate
    \\  undo | redo
    \\  flatten
    \\
;

fn fail(writer: *Io.Writer, comptime format: []const u8, arguments: anytype) !void {
    try writer.print("error: " ++ format ++ "\n", arguments);
    try writer.flush();
    std.process.exit(1);
}

fn readFile(init: std.process.Init, path: []const u8, limit: usize) ![]u8 {
    return Io.Dir.cwd().readFileAlloc(init.io, path, init.gpa, .limited(limit));
}

fn writeFile(init: std.process.Init, path: []const u8, bytes: []const u8) !void {
    try Io.Dir.cwd().writeFile(init.io, .{ .sub_path = path, .data = bytes });
}

fn exportSurface(init: std.process.Init, output: []const u8, surface: *const paintz.Surface) !void {
    if (std.mem.endsWith(u8, output, ".ppm")) {
        const bytes = try paintz.codec.encodePpm(init.gpa, surface.*);
        defer init.gpa.free(bytes);
        return writeFile(init, output, bytes);
    }
    if (!std.mem.endsWith(u8, output, ".png")) return error.UnsupportedOutput;
    const bytes = try paintz.codec.encodePng(init.gpa, surface.*);
    defer init.gpa.free(bytes);
    return writeFile(init, output, bytes);
}

fn exportDocument(init: std.process.Init, output: []const u8, document: paintz.Document) !void {
    var flattened = try document.composite();
    defer flattened.deinit();
    try exportSurface(init, output, &flattened);
}

fn saveProject(init: std.process.Init, path: []const u8, document: paintz.Document) !void {
    const bytes = try paintz.project.encode(init.gpa, document);
    defer init.gpa.free(bytes);
    try writeFile(init, path, bytes);
}

fn parseColor(text: []const u8) !Color {
    return Color.parse(text);
}

fn parseNumber(comptime Number: type, text: []const u8) !Number {
    return std.fmt.parseInt(Number, text, 0);
}

fn parseFloat(text: []const u8) !f64 {
    return std.fmt.parseFloat(f64, text);
}

fn parseMode(text: []const u8) !paintz.blend.Mode {
    return std.meta.stringToEnum(paintz.blend.Mode, text) orelse error.InvalidMode;
}

fn parseIndex(text: []const u8, count: usize) !usize {
    const index = try parseNumber(usize, text);
    if (index >= count) return error.InvalidLayer;
    return index;
}

fn runScript(init: std.process.Init, editor: *paintz.Editor, commands: []const u8, errors: *Io.Writer) !void {
    var lines = std.mem.splitScalar(u8, commands, '\n');
    var line_number: usize = 0;
    while (lines.next()) |raw| {
        line_number += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        var tokens: std.ArrayList([]const u8) = .empty;
        defer tokens.deinit(init.gpa);
        var words = std.mem.tokenizeAny(u8, line, " \t");
        while (words.next()) |word| try tokens.append(init.gpa, word);
        applyLine(init, editor, line, tokens.items) catch |err| {
            try errors.print("line {d}: '{s}': {s}\n", .{ line_number, line, @errorName(err) });
            return err;
        };
    }
}

fn requireArguments(comptime minimum: usize, count: usize) !void {
    if (count < minimum) return error.MissingArgument;
}

fn applyLine(init: std.process.Init, editor: *paintz.Editor, line: []const u8, arguments: []const []const u8) !void {
    const command = arguments[0];
    const count = arguments.len - 1;
    if (std.mem.eql(u8, command, "new")) {
        try requireArguments(2, count);
        var document = try paintz.Document.init(editor.document.allocator, try parseNumber(u32, arguments[1]), try parseNumber(u32, arguments[2]));
        errdefer document.deinit();
        editor.document.deinit();
        editor.document = document;
        return;
    }
    if (std.mem.eql(u8, command, "open")) {
        try requireArguments(1, count);
        var document = try openProject(init, arguments[1]);
        errdefer document.deinit();
        editor.document.deinit();
        editor.document = document;
        return;
    }
    if (std.mem.eql(u8, command, "save")) {
        try requireArguments(1, count);
        return saveProject(init, arguments[1], editor.document);
    }
    if (std.mem.eql(u8, command, "undo")) {
        if (!try editor.undo()) return error.NothingToUndo;
        return;
    }
    if (std.mem.eql(u8, command, "redo")) {
        if (!try editor.redo()) return error.NothingToRedo;
        return;
    }
    var edit = try editor.begin(line);
    defer edit.deinit();
    const document = &edit.document;
    if (std.mem.eql(u8, command, "add-layer")) {
        try requireArguments(1, count);
        try document.addLayer(arguments[1]);
    } else if (std.mem.eql(u8, command, "duplicate-layer")) {
        try requireArguments(1, count);
        try document.duplicateLayer(try parseIndex(arguments[1], document.layers.items.len));
    } else if (std.mem.eql(u8, command, "remove-layer")) {
        try requireArguments(1, count);
        try document.removeLayer(try parseIndex(arguments[1], document.layers.items.len));
    } else if (std.mem.eql(u8, command, "move-layer")) {
        try requireArguments(2, count);
        try document.moveLayer(try parseIndex(arguments[1], document.layers.items.len), try parseIndex(arguments[2], document.layers.items.len));
    } else if (std.mem.eql(u8, command, "select-layer")) {
        try requireArguments(1, count);
        document.active = try parseIndex(arguments[1], document.layers.items.len);
    } else if (std.mem.eql(u8, command, "rename-layer")) {
        try requireArguments(2, count);
        const name = std.mem.trim(u8, line[std.mem.indexOf(u8, line, arguments[2]).?..], " \t\r");
        try document.renameLayer(try parseIndex(arguments[1], document.layers.items.len), name);
    } else if (std.mem.eql(u8, command, "layer-opacity")) {
        try requireArguments(2, count);
        const index = try parseIndex(arguments[1], document.layers.items.len);
        document.layers.items[index].opacity = try parseNumber(u8, arguments[2]);
    } else if (std.mem.eql(u8, command, "layer-blend")) {
        try requireArguments(2, count);
        const index = try parseIndex(arguments[1], document.layers.items.len);
        document.layers.items[index].mode = try parseMode(arguments[2]);
    } else if (std.mem.eql(u8, command, "layer-visible")) {
        try requireArguments(2, count);
        const index = try parseIndex(arguments[1], document.layers.items.len);
        document.layers.items[index].visible = std.mem.eql(u8, arguments[2], "true");
    } else if (std.mem.eql(u8, command, "fill")) {
        try requireArguments(1, count);
        try document.activePixels().fill(try parseColor(arguments[1]));
    } else if (std.mem.eql(u8, command, "stroke") or std.mem.eql(u8, command, "brush")) {
        try requireArguments(3, count);
        if ((count - 2) % 2 != 0) return error.MissingArgument;
        const points = try init.gpa.alloc(paintz.tools.Point, (count - 2) / 2);
        defer init.gpa.free(points);
        for (points, 0..) |*point, index| point.* = .{
            .horizontal = try parseFloat(arguments[3 + index * 2]),
            .vertical = try parseFloat(arguments[4 + index * 2]),
        };
        try paintz.tools.stroke(document.activePixels(), points, .{ .color = try parseColor(arguments[1]), .diameter = try parseFloat(arguments[2]) });
    } else if (std.mem.eql(u8, command, "rect") or std.mem.eql(u8, command, "ellipse")) {
        try requireArguments(5, count);
        const filled = count >= 6 and std.mem.eql(u8, arguments[6], "filled");
        try paintz.tools.shape(document.activePixels(), .{
            .left = try parseNumber(i32, arguments[2]),
            .top = try parseNumber(i32, arguments[3]),
            .right = try parseNumber(i32, arguments[4]),
            .bottom = try parseNumber(i32, arguments[5]),
        }, if (std.mem.eql(u8, command, "rect")) .rectangle else .ellipse, filled, .{ .color = try parseColor(arguments[1]), .diameter = 1 });
    } else if (std.mem.eql(u8, command, "flood")) {
        try requireArguments(3, count);
        _ = try paintz.tools.floodFill(document.activePixels(), try parseNumber(i32, arguments[1]), try parseNumber(i32, arguments[2]), .{ .color = try parseColor(arguments[3]) }, if (count >= 4) try parseNumber(u8, arguments[4]) else 0);
    } else if (std.mem.eql(u8, command, "gradient")) {
        try requireArguments(6, count);
        try paintz.tools.gradient(document.activePixels(), .{
            .horizontal = try parseFloat(arguments[3]),
            .vertical = try parseFloat(arguments[4]),
        }, .{
            .horizontal = try parseFloat(arguments[5]),
            .vertical = try parseFloat(arguments[6]),
        }, try parseColor(arguments[1]), try parseColor(arguments[2]), null);
    } else if (std.mem.eql(u8, command, "resize")) {
        try requireArguments(2, count);
        try paintz.transform.document(document, .{ .resize = .{
            .width = try parseNumber(u32, arguments[1]),
            .height = try parseNumber(u32, arguments[2]),
            .filter = if (count >= 3 and std.mem.eql(u8, arguments[3], "nearest")) .nearest else .bilinear,
        } });
    } else if (std.mem.eql(u8, command, "crop")) {
        try requireArguments(4, count);
        try paintz.transform.document(document, .{ .crop = .{
            .left = try parseNumber(i32, arguments[1]),
            .top = try parseNumber(i32, arguments[2]),
            .right = try parseNumber(i32, arguments[3]),
            .bottom = try parseNumber(i32, arguments[4]),
        } });
    } else if (std.mem.eql(u8, command, "flip-h")) {
        try paintz.transform.document(document, .flip_horizontal);
    } else if (std.mem.eql(u8, command, "flip-v")) {
        try paintz.transform.document(document, .flip_vertical);
    } else if (std.mem.eql(u8, command, "rotate")) {
        try paintz.transform.document(document, .rotate_clockwise);
    } else if (std.mem.eql(u8, command, "flatten")) {
        try document.flatten();
    } else {
        return error.UnknownCommand;
    }
    try edit.commit();
}

fn openProject(init: std.process.Init, path: []const u8) !paintz.Document {
    const bytes = try readFile(init, path, paintz.project.max_file_size);
    defer init.gpa.free(bytes);
    return paintz.project.decode(init.gpa, bytes);
}

fn editorFromProject(init: std.process.Init, path: []const u8) !paintz.Editor {
    var document = try openProject(init, path);
    errdefer document.deinit();
    return .{ .document = document };
}

fn demo(init: std.process.Init, output: ?[]const u8) !void {
    var editor = try paintz.Editor.init(init.gpa, 256, 160);
    defer editor.deinit();
    const script =
        \\gradient #f8f8ff #dfe6ff 0 0 256 160
        \\add-layer Sky
        \\ellipse #ffcf5c 84 20 172 108 filled
        \\ellipse #ff9d3d 108 44 148 84 filled
        \\add-layer Hills
        \\rect #2f6f4f 0 110 256 160 filled
        \\rect #1f4f3a 0 134 256 160 filled
        \\add-layer Ink
        \\stroke #1b1b1b 3 12 148 60 120 120 116 200 130
        \\stroke #1b1b1b 3 12 148 60 120 120 116 200 130
        \\undo
        \\redo
    ;
    var errors_buffer: [4096]u8 = undefined;
    var errors_file: Io.File.Writer = .init(.stderr(), init.io, &errors_buffer);
    defer errors_file.interface.flush() catch {};
    try runScript(init, &editor, script, &errors_file.interface);
    try exportDocument(init, output orelse "demo.png", editor.document);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    var stdout_buffer: [4096]u8 = undefined;
    var stdout_file: Io.File.Writer = .init(.stdout(), init.io, &stdout_buffer);
    const stdout = &stdout_file.interface;
    var stderr_buffer: [4096]u8 = undefined;
    var stderr_file: Io.File.Writer = .init(.stderr(), init.io, &stderr_buffer);
    const stderr = &stderr_file.interface;

    if (arguments.len < 2) {
        try stdout.writeAll(usage);
        try stdout.flush();
        return;
    }
    const command = arguments[1];
    const result = result: {
        if (std.mem.eql(u8, command, "info")) {
            if (arguments.len != 3) break :result error.InvalidArguments;
            var document = openProject(init, arguments[2]) catch |err| break :result err;
            defer document.deinit();
            try stdout.print("{s}: {d}x{d}, {d} layer(s), active {d}\n", .{ arguments[2], document.width, document.height, document.layers.items.len, document.active });
            for (document.layers.items, 0..) |layer, index| {
                try stdout.print("  [{d}] {s} visible={} opacity={d} blend={s}\n", .{ index, layer.name, layer.visible, layer.opacity, @tagName(layer.mode) });
            }
            break :result {};
        } else if (std.mem.eql(u8, command, "export")) {
            if (arguments.len != 4) break :result error.InvalidArguments;
            var document = openProject(init, arguments[2]) catch |err| break :result err;
            defer document.deinit();
            exportDocument(init, arguments[3], document) catch |err| break :result err;
            break :result {};
        } else if (std.mem.eql(u8, command, "script")) {
            if (arguments.len != 3 and arguments.len != 4) break :result error.InvalidArguments;
            const text = readFile(init, arguments[2], 8 * 1024 * 1024) catch |err| break :result err;
            defer init.gpa.free(text);
            var editor = paintz.Editor.init(init.gpa, 64, 64) catch |err| break :result err;
            defer editor.deinit();
            runScript(init, &editor, text, stderr) catch |err| break :result err;
            if (arguments.len == 4) exportDocument(init, arguments[3], editor.document) catch |err| break :result err;
            break :result {};
        } else if (std.mem.eql(u8, command, "demo")) {
            if (arguments.len > 3) break :result error.InvalidArguments;
            demo(init, if (arguments.len == 3) arguments[2] else null) catch |err| break :result err;
            break :result {};
        } else if (std.mem.eql(u8, command, "help") or std.mem.eql(u8, command, "--help") or std.mem.eql(u8, command, "-h")) {
            try stdout.writeAll(usage);
            break :result {};
        } else {
            break :result error.UnknownCommand;
        }
    };
    try stdout.flush();
    result catch |err| {
        fail(stderr, "{s}", .{@errorName(err)}) catch {};
    };
}

test "usage text lists every implemented subcommand" {
    inline for (.{ "info", "export", "script", "demo" }) |command| {
        try std.testing.expect(std.mem.indexOf(u8, usage, command) != null);
    }
}

test "colour and mode parsing helpers reject garbage" {
    try std.testing.expect((try parseColor("#102030")).eql(Color.rgba(16, 32, 48, 255)));
    try std.testing.expectError(error.InvalidColor, parseColor("nope"));
    try std.testing.expectEqual(paintz.blend.Mode.color_dodge, try parseMode("color_dodge"));
    try std.testing.expectError(error.InvalidMode, parseMode("sparkle"));
}
