const std = @import("std");
const paintz = @import("paintz");
const frontend = @import("frontend");
const build_options = @import("build_options");
const Color = paintz.Color;
const Io = std.Io;

const usage =
    \\paint-z - a layered raster editor
    \\
    \\Usage:
    \\  paint-z --version
    \\  paint-z info <input>
    \\  paint-z export <input> <output>
    \\  paint-z script <commands.txt> [output.png]
    \\  paint-z demo [output.png]
    \\  paint-z convert <input> <output> [--rasterize-groups]
    \\  paint-z pdn-effect <input> <output> <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <type-name> [name=value|name:=json ...]
    \\  paint-z pdn-list <dotnet> <host.dll> <paint.net-dir> <plugin.dll>
    \\  paint-z pdn-describe <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <type-name>
    \\  paint-z pdn-filetype-list <dotnet> <host.dll> <paint.net-dir> <plugin.dll>
    \\  paint-z pdn-filetype-load <input> <output.pzdoc> <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <factory-type> <filetype-name>
    \\  paint-z pdn-filetype-options <output.json> <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <factory-type> <filetype-name> [save-options.json]
    \\  paint-z pdn-filetype-save <input.pzdoc> <output> <dotnet> <host.dll> <paint.net-dir> <plugin.dll> <factory-type> <filetype-name> [save-options.json]
    \\  paint-z effects
    \\  Image formats: PZDOC, ORA, PDN, PSD, PNG, PPM, BMP, TGA, JPEG, GIF, lossless WebP.
    \\  Import only: TIFF (baseline), DDS (masked RGB and DXT1/3/5). TIFF exports as 8-bit RGBA and DDS as 32-bit BGRA.
    \\
    \\Script commands (one per line, a line starting with '#' is a comment):
    \\  new <width> <height>
    \\  open <input>
    \\  import-layers <input-project> <layers-file> <output-project>
    \\  save <file.pzdoc|ora|pdn|psd>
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
    \\  pencil | erase <#rrggbb[aa]> <diameter> <x1> <y1> [<x2> <y2> ...]
    \\  rect <#rrggbb[aa]> <left> <top> <right> <bottom> [filled]
    \\  ellipse <#rrggbb[aa]> <left> <top> <right> <bottom> [filled]
    \\  flood <x> <y> <#rrggbb[aa]> [tolerance]
    \\  gradient <#rrggbb[aa]> <#rrggbb[aa]> <x1> <y1> <x2> <y2> [linear|radial|reflected|conic|diamond|spiral_cw|spiral_ccw] [repeat:none|wrap|mirror] [dither] [stops:<position>:<#rrggbb[aa]>,...]
    \\  resize <width> <height> [nearest|bilinear|bicubic]
    \\  crop <left> <top> <right> <bottom>
    \\  flip-h | flip-v | rotate
    \\  undo | redo | history <position>
    \\  move-pixels <dx> <dy> [scale-x scale-y angle filter]
    \\  move-selection <dx> <dy> [scale-x scale-y angle filter]
    \\  perspective <x1> <y1> <x2> <y2> <x3> <y3> <x4> <y4> [filter]
    \\  flatten
    \\  select-rect <l> <t> <r> <b> [ellipse] [replace|add|subtract|intersect|xor]
    \\  select-lasso <x1> <y1> <x2> <y2> ... [replace|add|subtract|intersect|xor]
    \\  select-wand <x> <y> [tolerance] [global]
    \\  select-invert | select-clear
    \\  select-feather <radius> | select-grow <radius>
    \\  text <x> <y> <size> <#rrggbb[aa]> <content...>
    \\  edit-text <x> <y> <size> <#rrggbb[aa]> <content...>
    \\  rasterize-text | merge-down | lock-layer <true|false>
    \\  effect <name> [amount=<n>] [radius=<n>] [seed=<n>]
    \\  effect-pipeline <name> [amount=<n>] [radius=<n>] [seed=<n>] ; <name> ...
    \\  clone-stamp <x1> <y1> [<x2> <y2> ...] <offset-x> <offset-y> <diameter> [image|layer=<id>]
    \\  dodge | burn <x1> <y1> [<x2> <y2> ...] <diameter> [strength] [all|shadows|midtones|highlights]
    \\  liquify <x1> <y1> [<x2> <y2> ...] <diameter> [strength] [push|pinch|bloat|twirl|smooth]
    \\  json <shared frontend command JSON; supports all architecture features>
    \\  icc <profile.icc>
    \\  history-id <stable-node-id>
    \\
;
const effect_names = "invert grayscale sepia brightness contrast saturation hue gamma levels threshold posterize noise vignette box_blur gaussian_blur sharpen emboss edge pixelate";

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

fn exportDocument(init: std.process.Init, output: []const u8, document: paintz.Document) !void {
    const bytes = try paintz.formats.encode(init.gpa, document, output);
    defer init.gpa.free(bytes);
    return writeFile(init, output, bytes);
}

fn saveProject(init: std.process.Init, path: []const u8, document: paintz.Document) !void {
    const extension = std.fs.path.extension(path);
    if (!paintz.openraster.isPath(path) and !std.ascii.eqlIgnoreCase(extension, ".pzdoc") and !std.ascii.eqlIgnoreCase(extension, ".pdn") and !std.ascii.eqlIgnoreCase(extension, ".psd")) return error.UnsupportedOutput;
    try exportDocument(init, path, document);
}

fn parseColor(text: []const u8) !Color {
    return Color.parse(text);
}

fn parseNumber(comptime Number: type, text: []const u8) !Number {
    return std.fmt.parseInt(Number, text, 0);
}

const ParsedGradientStops = struct { values: [16]paintz.tools.GradientStop, count: usize };

fn parseGradientStops(text: []const u8) !ParsedGradientStops {
    var result: ParsedGradientStops = .{ .values = undefined, .count = 0 };
    var count: usize = 0;
    var iterator = std.mem.splitScalar(u8, text, ',');
    while (iterator.next()) |item| {
        if (count == result.values.len) return error.TooManyGradientStops;
        const separator = std.mem.indexOfScalar(u8, item, ':') orelse return error.InvalidGradientStop;
        result.values[count] = .{ .position = try std.fmt.parseFloat(f64, item[0..separator]), .color = try parseColor(item[separator + 1 ..]) };
        count += 1;
    }
    if (count < 2) return error.InvalidGradientStops;
    result.count = count;
    return result;
}

fn applyGradient(document: *paintz.Document, arguments: []const []const u8) !void {
    try requireArguments(6, arguments.len);
    var options: paintz.tools.GradientOptions = .{};
    var stops: ParsedGradientStops = .{ .values = undefined, .count = 2 };
    stops.values[0] = .{ .position = 0, .color = try parseColor(arguments[0]) };
    stops.values[1] = .{ .position = 1, .color = try parseColor(arguments[1]) };
    var has_stops = false;
    var has_repeat = false;
    for (arguments[6..], 0..) |token, index| {
        if (std.mem.eql(u8, token, "dither")) {
            if (options.dither) return error.InvalidGradientOption;
            options.dither = true;
        } else if (std.mem.eql(u8, token, "transparency")) {
            if (options.transparency) return error.InvalidGradientOption;
            options.transparency = true;
        } else if (std.mem.eql(u8, token, "reverse")) {
            if (options.reverse) return error.InvalidGradientOption;
            options.reverse = true;
        } else if (std.mem.startsWith(u8, token, "stops:")) {
            if (has_stops) return error.InvalidGradientOption;
            stops = try parseGradientStops(token["stops:".len..]);
            has_stops = true;
        } else if (std.mem.startsWith(u8, token, "repeat:")) {
            if (has_repeat) return error.InvalidGradientOption;
            options.repeat = std.meta.stringToEnum(paintz.tools.GradientRepeat, token["repeat:".len..]) orelse return error.InvalidGradientOption;
            has_repeat = true;
        } else if (index == 0) {
            options.kind = std.meta.stringToEnum(paintz.tools.GradientKind, token) orelse return error.InvalidGradientKind;
        } else return error.InvalidGradientOption;
    }
    const offset = document.offset(document.active);
    const shift_horizontal: f64 = @floatFromInt(offset.horizontal);
    const shift_vertical: f64 = @floatFromInt(offset.vertical);
    var local_selection: ?paintz.Selection = null;
    defer if (local_selection) |*selection| selection.deinit();
    if (document.selection) |selection| {
        if (offset.horizontal != 0 or offset.vertical != 0) local_selection = try selection.inLayer(document.allocator, offset.horizontal, offset.vertical);
    }
    const mask = if (local_selection) |*local| local else if (document.selection) |*selection| selection else null;
    try paintz.tools.gradientWithOptions(try document.editablePixels(), .{
        .horizontal = try parseFloat(arguments[2]) - shift_horizontal,
        .vertical = try parseFloat(arguments[3]) - shift_vertical,
    }, .{
        .horizontal = try parseFloat(arguments[4]) - shift_horizontal,
        .vertical = try parseFloat(arguments[5]) - shift_vertical,
    }, stops.values[0..stops.count], null, mask, options);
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

fn parseCombine(text: []const u8) !paintz.SelectionCombine {
    return std.meta.stringToEnum(paintz.SelectionCombine, text) orelse error.InvalidCombine;
}

fn parseEffect(text: []const u8) !paintz.effects.Kind {
    return std.meta.stringToEnum(paintz.effects.Kind, text) orelse error.InvalidEffect;
}

fn effectOptions(arguments: []const []const u8, start: usize) !paintz.effects.Options {
    var options: paintz.effects.Options = .{};
    for (arguments[start..]) |argument| {
        const separator = std.mem.indexOfScalar(u8, argument, '=') orelse return error.InvalidEffectOption;
        const key = argument[0..separator];
        const value = argument[separator + 1 ..];
        if (std.mem.eql(u8, key, "amount")) options.amount = try parseFloat(value) else if (std.mem.eql(u8, key, "radius")) options.radius = try parseNumber(u8, value) else if (std.mem.eql(u8, key, "seed")) options.seed = try parseNumber(u64, value) else if (std.mem.eql(u8, key, "black")) options.black = try parseNumber(u8, value) else if (std.mem.eql(u8, key, "white")) options.white = try parseNumber(u8, value) else if (std.mem.eql(u8, key, "gamma")) options.gamma = try parseFloat(value) else return error.InvalidEffectOption;
    }
    return options;
}

fn combineSelection(document: *paintz.Document, next: paintz.Selection, mode: paintz.SelectionCombine) !void {
    var combined = if (document.selection) |existing| try existing.clone() else try paintz.Selection.init(document.allocator, document.width, document.height);
    defer combined.deinit();
    try combined.combine(next, mode);
    try document.setSelection(combined);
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

fn applyCloneStamp(editor: *paintz.Editor, arguments: []const []const u8) !void {
    if (arguments.len < 5) return error.MissingArgument;
    const last = arguments[arguments.len - 1];
    const sample_merged = std.mem.eql(u8, last, "image");
    const sample_layer = if (std.mem.startsWith(u8, last, "layer=")) try parseNumber(u32, last["layer=".len..]) else null;
    const value_count = arguments.len - @intFromBool(sample_merged or sample_layer != null);
    const point_count = @divTrunc(value_count - 3, 2);
    if (value_count - 3 != point_count * 2 or point_count == 0) return error.MissingArgument;
    const points = try editor.document.allocator.alloc(paintz.tools.Point, point_count);
    defer editor.document.allocator.free(points);
    for (points, 0..) |*point, index| point.* = .{ .horizontal = try parseFloat(arguments[index * 2]), .vertical = try parseFloat(arguments[index * 2 + 1]) };
    var session: frontend.Session = .{ .editor = editor.* };
    defer editor.* = session.editor;
    try session.apply(.{ .op = .clone_stamp, .points = points, .horizontal = try parseNumber(i32, arguments[point_count * 2]), .vertical = try parseNumber(i32, arguments[point_count * 2 + 1]), .diameter = try parseFloat(arguments[point_count * 2 + 2]), .sample_merged = sample_merged, .sample_layer_id = sample_layer }, &.{});
}

fn applyDodgeBurn(document: *paintz.Document, mode: paintz.tools.DodgeBurn, arguments: []const []const u8) !void {
    if (arguments.len < 3) return error.MissingArgument;
    const range = std.meta.stringToEnum(paintz.tools.DodgeBurnRange, arguments[arguments.len - 1]);
    const numeric_count = arguments.len - @intFromBool(range != null);
    if (numeric_count < 3) return error.MissingArgument;
    const has_strength = numeric_count % 2 == 0;
    const value_count = numeric_count - @intFromBool(has_strength);
    const point_count = @divTrunc(value_count - 1, 2);
    if (point_count == 0) return error.MissingArgument;
    const points = try document.allocator.alloc(paintz.tools.Point, point_count);
    defer document.allocator.free(points);
    for (points, 0..) |*point, index| point.* = .{ .horizontal = try parseFloat(arguments[index * 2]), .vertical = try parseFloat(arguments[index * 2 + 1]) };
    try paintz.tools.dodgeBurn(try document.editablePixels(), points, mode, range orelse .all, if (has_strength) try parseFloat(arguments[numeric_count - 1]) else 0.5, .{ .diameter = try parseFloat(arguments[point_count * 2]), .mask = if (document.selection) |*selection| selection else null });
}

fn parseLiquifyMode(text: []const u8) !paintz.tools.LiquifyMode {
    return std.meta.stringToEnum(paintz.tools.LiquifyMode, text) orelse error.InvalidMode;
}

fn applyLiquify(document: *paintz.Document, arguments: []const []const u8) !void {
    if (arguments.len < 3) return error.MissingArgument;
    const maybe_mode: ?paintz.tools.LiquifyMode = parseLiquifyMode(arguments[arguments.len - 1]) catch null;
    const value_count = arguments.len - @intFromBool(maybe_mode != null);
    const has_strength = value_count % 2 == 0;
    const point_count = @divTrunc(value_count - 1 - @intFromBool(has_strength), 2);
    if (point_count == 0) return error.MissingArgument;
    const points = try document.allocator.alloc(paintz.tools.Point, point_count);
    defer document.allocator.free(points);
    for (points, 0..) |*point, index| point.* = .{ .horizontal = try parseFloat(arguments[index * 2]), .vertical = try parseFloat(arguments[index * 2 + 1]) };
    try paintz.tools.liquify(try document.editablePixels(), points, maybe_mode orelse .push, if (has_strength) try parseFloat(arguments[value_count - 1]) else 0.5, .{ .diameter = try parseFloat(arguments[point_count * 2]), .mask = if (document.selection) |*selection| selection else null });
}
fn applyLine(init: std.process.Init, editor: *paintz.Editor, line: []const u8, arguments: []const []const u8) !void {
    const command = arguments[0];
    const count = arguments.len - 1;
    if (std.mem.eql(u8, command, "json") or std.mem.eql(u8, command, "icc")) {
        try requireArguments(1, count);
        var session: frontend.Session = .{ .editor = editor.* };
        defer editor.* = session.editor;
        if (std.mem.eql(u8, command, "icc")) {
            const bytes = try readFile(init, arguments[1], 4 * 1024 * 1024);
            defer init.gpa.free(bytes);
            try session.apply(.{ .op = .color_profile }, bytes);
        } else {
            try session.applyJson(std.mem.trimStart(u8, line[4..], " \t"), &.{});
        }
        if (session.clipboard) |*clipboard| clipboard.deinit();
        return;
    }
    if (std.mem.eql(u8, command, "history-id")) {
        try requireArguments(1, count);
        return editor.seek(try parseNumber(usize, arguments[1]));
    }
    if (std.mem.eql(u8, command, "new")) {
        try requireArguments(2, count);
        var document = try paintz.Document.init(editor.document.allocator, try parseNumber(u32, arguments[1]), try parseNumber(u32, arguments[2]));
        errdefer document.deinit();
        try editor.replaceDocument(document);
        return;
    }
    if (std.mem.eql(u8, command, "open")) {
        try requireArguments(1, count);
        var document = try openProject(init, arguments[1]);
        errdefer document.deinit();
        try editor.replaceDocument(document);
        return;
    }
    if (std.mem.eql(u8, command, "layers")) {
        try requireArguments(1, count);
        const bytes = try readFile(init, arguments[1], paintz.project.max_file_size);
        defer init.gpa.free(bytes);
        var session: frontend.Session = .{ .editor = editor.* };
        defer editor.* = session.editor;
        try session.importLayers(bytes);
        if (session.clipboard) |*clipboard| clipboard.deinit();
        session.clipboard = null;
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
    if (std.mem.eql(u8, command, "history")) {
        try requireArguments(1, count);
        return editor.jump(try parseNumber(usize, arguments[1]));
    }
    if (std.mem.eql(u8, command, "clone-stamp")) {
        try requireArguments(5, count);
        return applyCloneStamp(editor, arguments[1..]);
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
        try paintz.tools.fill(try document.editablePixels(), .{ .color = try parseColor(arguments[1]), .mask = if (document.selection) |*selection| selection else null });
    } else if (std.mem.eql(u8, command, "stroke") or std.mem.eql(u8, command, "brush") or std.mem.eql(u8, command, "pencil") or std.mem.eql(u8, command, "erase")) {
        try requireArguments(4, count);
        if ((count - 2) % 2 != 0) return error.MissingArgument;
        const points = try init.gpa.alloc(paintz.tools.Point, (count - 2) / 2);
        defer init.gpa.free(points);
        for (points, 0..) |*point, index| point.* = .{
            .horizontal = try parseFloat(arguments[3 + index * 2]),
            .vertical = try parseFloat(arguments[4 + index * 2]),
        };
        try paintz.tools.stroke(try document.editablePixels(), points, .{ .color = try parseColor(arguments[1]), .diameter = try parseFloat(arguments[2]), .erase = std.mem.eql(u8, command, "erase"), .pixelated = std.mem.eql(u8, command, "pencil"), .mask = if (document.selection) |*selection| selection else null });
    } else if (std.mem.eql(u8, command, "rect") or std.mem.eql(u8, command, "ellipse")) {
        try requireArguments(5, count);
        const filled = count >= 6 and std.mem.eql(u8, arguments[6], "filled");
        try paintz.tools.shape(try document.editablePixels(), .{
            .left = try parseNumber(i32, arguments[2]),
            .top = try parseNumber(i32, arguments[3]),
            .right = try parseNumber(i32, arguments[4]),
            .bottom = try parseNumber(i32, arguments[5]),
        }, if (std.mem.eql(u8, command, "rect")) .rectangle else .ellipse, filled, .{ .color = try parseColor(arguments[1]), .diameter = 1, .mask = if (document.selection) |*selection| selection else null });
    } else if (std.mem.eql(u8, command, "flood")) {
        try requireArguments(3, count);
        _ = try paintz.tools.floodFill(try document.editablePixels(), try parseNumber(i32, arguments[1]), try parseNumber(i32, arguments[2]), .{ .color = try parseColor(arguments[3]), .mask = if (document.selection) |*selection| selection else null }, if (count >= 4) try parseNumber(u8, arguments[4]) else 0);
    } else if (std.mem.eql(u8, command, "gradient")) {
        try applyGradient(document, arguments[1..]);
    } else if (std.mem.eql(u8, command, "resize")) {
        try requireArguments(2, count);
        try paintz.transform.document(document, .{ .resize = .{
            .width = try parseNumber(u32, arguments[1]),
            .height = try parseNumber(u32, arguments[2]),
            .filter = if (count >= 3) std.meta.stringToEnum(paintz.transform.Filter, arguments[3]) orelse return error.InvalidFilter else .bilinear,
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
    } else if (std.mem.eql(u8, command, "move-pixels") or std.mem.eql(u8, command, "move-selection")) {
        try requireArguments(2, count);
        try paintz.transform.selected(document, .{
            .horizontal = try parseFloat(arguments[1]),
            .vertical = try parseFloat(arguments[2]),
            .scale_x = if (count >= 3) try parseFloat(arguments[3]) else 1,
            .scale_y = if (count >= 4) try parseFloat(arguments[4]) else 1,
            .angle = if (count >= 5) try parseFloat(arguments[5]) else 0,
            .filter = if (count >= 6) std.meta.stringToEnum(paintz.transform.Filter, arguments[6]) orelse return error.InvalidFilter else .bilinear,
        }, std.mem.eql(u8, command, "move-selection"));
    } else if (std.mem.eql(u8, command, "perspective")) {
        if (count != 9 and count != 10) return error.MissingArgument;
        const corners: [4]paintz.tools.Point = .{
            .{ .horizontal = try parseFloat(arguments[1]), .vertical = try parseFloat(arguments[2]) },
            .{ .horizontal = try parseFloat(arguments[3]), .vertical = try parseFloat(arguments[4]) },
            .{ .horizontal = try parseFloat(arguments[5]), .vertical = try parseFloat(arguments[6]) },
            .{ .horizontal = try parseFloat(arguments[7]), .vertical = try parseFloat(arguments[8]) },
        };
        try paintz.transform.perspective(document, .{
            .corners = corners,
            .filter = if (count == 10) std.meta.stringToEnum(paintz.transform.Filter, arguments[9]) orelse return error.InvalidFilter else .bilinear,
        }, false);
    } else if (std.mem.eql(u8, command, "flatten")) {
        try document.flatten();
    } else if (std.mem.eql(u8, command, "select-rect")) {
        try requireArguments(4, count);
        var next = try paintz.Selection.init(document.allocator, document.width, document.height);
        defer next.deinit();
        try next.rectangle(.{ .left = try parseNumber(i32, arguments[1]), .top = try parseNumber(i32, arguments[2]), .right = try parseNumber(i32, arguments[3]), .bottom = try parseNumber(i32, arguments[4]) }, count >= 5 and std.mem.eql(u8, arguments[5], "ellipse"));
        const mode = if (count >= 6) try parseCombine(arguments[6]) else if (count >= 5 and !std.mem.eql(u8, arguments[5], "ellipse")) try parseCombine(arguments[5]) else paintz.SelectionCombine.replace;
        try combineSelection(document, next, mode);
    } else if (std.mem.eql(u8, command, "select-lasso")) {
        try requireArguments(6, count);
        const maybe_mode = std.meta.stringToEnum(paintz.SelectionCombine, arguments[count]);
        const point_count = count - @intFromBool(maybe_mode != null);
        if (point_count % 2 != 0 or point_count < 6) return error.MissingArgument;
        const points = try init.gpa.alloc(paintz.tools.Point, point_count / 2);
        defer init.gpa.free(points);
        for (points, 0..) |*point, index| point.* = .{ .horizontal = try parseFloat(arguments[1 + index * 2]), .vertical = try parseFloat(arguments[2 + index * 2]) };
        var next = try paintz.Selection.init(document.allocator, document.width, document.height);
        defer next.deinit();
        try next.polygon(points);
        try combineSelection(document, next, maybe_mode orelse .replace);
    } else if (std.mem.eql(u8, command, "select-wand")) {
        try requireArguments(2, count);
        var next = try paintz.Selection.init(document.allocator, document.width, document.height);
        defer next.deinit();
        try next.wand(document.layers.items[document.active].pixels, try parseNumber(i32, arguments[1]), try parseNumber(i32, arguments[2]), if (count >= 3) try parseNumber(u8, arguments[3]) else 0, !(count >= 4 and std.mem.eql(u8, arguments[4], "global")));
        try document.setSelection(next);
    } else if (std.mem.eql(u8, command, "select-invert")) {
        if (document.selection) |*selection| try selection.invert();
    } else if (std.mem.eql(u8, command, "select-feather") or std.mem.eql(u8, command, "select-grow")) {
        try requireArguments(1, count);
        const selection = if (document.selection) |*existing| existing else return error.NoSelection;
        if (std.mem.eql(u8, command, "select-feather")) try selection.feather(try parseNumber(u8, arguments[1])) else try selection.grow(try parseNumber(u8, arguments[1]));
    } else if (std.mem.eql(u8, command, "select-clear")) {
        document.clearSelection();
    } else if (std.mem.eql(u8, command, "text") or std.mem.eql(u8, command, "edit-text")) {
        try requireArguments(5, count);
        const content = std.mem.trim(u8, line[std.mem.indexOf(u8, line, arguments[5]).?..], " \t\r");
        var text = try paintz.Text.init(document.allocator, content, try parseNumber(i32, arguments[1]), try parseNumber(i32, arguments[2]), try parseNumber(u16, arguments[3]), try parseColor(arguments[4]));
        defer text.deinit(document.allocator);
        try document.setText(text, null);
    } else if (std.mem.eql(u8, command, "rasterize-text")) {
        try document.rasterizeText();
    } else if (std.mem.eql(u8, command, "merge-down")) {
        try document.mergeDown();
    } else if (std.mem.eql(u8, command, "lock-layer")) {
        try requireArguments(1, count);
        document.layers.items[document.active].locked = std.mem.eql(u8, arguments[1], "true");
    } else if (std.mem.eql(u8, command, "effect")) {
        try requireArguments(1, count);
        const layer = &document.layers.items[document.active];
        if (layer.locked) return error.LayerLocked;
        const replacement = try paintz.effects.apply(layer.pixels, try parseEffect(arguments[1]), try effectOptions(arguments, 2), if (document.selection) |*selection| selection else null);
        if (layer.text) |*text| text.deinit(document.allocator);
        layer.text = null;
        layer.pixels.deinit();
        layer.pixels = replacement;
    } else if (std.mem.eql(u8, command, "effect-pipeline")) {
        try requireArguments(1, count);
        const layer = &document.layers.items[document.active];
        if (layer.locked) return error.LayerLocked;
        var stages: std.ArrayList(paintz.effects.Stage) = .empty;
        defer stages.deinit(init.gpa);
        var pieces = std.mem.splitScalar(u8, line, ';');
        while (pieces.next()) |piece| {
            var words = std.mem.tokenizeAny(u8, piece, " \t\r");
            const first = words.next() orelse continue;
            const name = if (std.mem.eql(u8, first, "effect-pipeline")) words.next() orelse return error.MissingArgument else first;
            var options: paintz.effects.Options = .{};
            while (words.next()) |word| {
                const separator = std.mem.indexOfScalar(u8, word, '=') orelse return error.InvalidEffectOption;
                const key = word[0..separator];
                const value = word[separator + 1 ..];
                if (std.mem.eql(u8, key, "amount")) options.amount = try parseFloat(value) else if (std.mem.eql(u8, key, "radius")) options.radius = try parseNumber(u8, value) else if (std.mem.eql(u8, key, "seed")) options.seed = try parseNumber(u64, value) else if (std.mem.eql(u8, key, "black")) options.black = try parseNumber(u8, value) else if (std.mem.eql(u8, key, "white")) options.white = try parseNumber(u8, value) else if (std.mem.eql(u8, key, "gamma")) options.gamma = try parseFloat(value) else return error.InvalidEffectOption;
            }
            try stages.append(init.gpa, .{ .kind = try parseEffect(name), .options = options });
        }
        if (stages.items.len == 0) return error.MissingArgument;
        const replacement = try paintz.effects.pipeline(layer.pixels, stages.items, if (document.selection) |*selection| selection else null);
        if (layer.text) |*text| text.deinit(document.allocator);
        layer.text = null;
        layer.pixels.deinit();
        layer.pixels = replacement;
    } else if (std.mem.eql(u8, command, "dodge") or std.mem.eql(u8, command, "burn")) {
        try applyDodgeBurn(document, if (std.mem.eql(u8, command, "dodge")) .dodge else .burn, arguments[1..]);
    } else if (std.mem.eql(u8, command, "liquify")) {
        try applyLiquify(document, arguments[1..]);
    } else {
        return error.UnknownCommand;
    }
    try edit.commit();
}

fn openProject(init: std.process.Init, path: []const u8) !paintz.Document {
    const bytes = try readFile(init, path, paintz.project.max_file_size);
    defer init.gpa.free(bytes);
    return paintz.formats.decode(init.gpa, bytes);
}

fn editorFromProject(init: std.process.Init, path: []const u8) !paintz.Editor {
    var document = try openProject(init, path);
    errdefer document.deinit();
    var editor = try paintz.Editor.init(init.gpa, 1, 1);
    errdefer editor.deinit();
    try editor.replaceDocument(document);
    return editor;
}

fn applyPdnEffect(io: Io, editor: *paintz.Editor, options: paintz.pdn.Options) !void {
    var edit = try editor.begin("Paint.NET classic effect");
    defer edit.deinit();
    const document = &edit.document;
    var effect_options = options;
    var local_selection: ?paintz.Selection = null;
    defer if (local_selection) |*selection| selection.deinit();
    if (document.selection) |*selection| {
        const offset = document.offset(document.active);
        if (offset.horizontal != 0 or offset.vertical != 0) {
            local_selection = try selection.inLayer(document.allocator, offset.horizontal, offset.vertical);
        }
        effect_options.selection = if (local_selection) |*local| local else selection;
        if (effect_options.selection.?.bounds() == null) return;
    }
    const pixels = try document.editablePixels();
    const replacement = try paintz.pdn.render(document.allocator, io, effect_options, pixels.*);
    pixels.deinit();
    pixels.* = replacement;
    try edit.commit();
}

test "PDN selection is mapped from document coordinates into the active layer" {
    var selection = try paintz.Selection.init(std.testing.allocator, 5, 4);
    defer selection.deinit();
    try selection.mask.set(3, 1, .{ .alpha = 128 });
    var local = try selection.inLayer(std.testing.allocator, 2, -1);
    defer local.deinit();
    try std.testing.expectEqual(@as(u8, 128), local.coverage(1, 2));
    try std.testing.expectEqual(@as(u8, 0), local.coverage(3, 1));
}

test "PDN effects respect ancestor locks and skip non-overlapping selections without adding history" {
    var editor = try paintz.Editor.init(std.testing.allocator, 5, 4);
    defer editor.deinit();
    const document = &editor.document;
    document.layers.items[0].group = true;
    document.layers.items[0].locked = true;
    document.layers.items[0].offset_x = 1;
    const options: paintz.pdn.Options = .{ .dotnet = "missing", .host = "unused", .paint_net_directory = "unused", .plugin = "unused", .type_name = "Fixture" };
    try std.testing.expectError(error.GroupHasNoPixels, applyPdnEffect(std.testing.io, &editor, options));
    try document.addLayer("Child");
    try document.setParent(document.active, document.layers.items[0].id);
    try std.testing.expectError(error.LayerLocked, applyPdnEffect(std.testing.io, &editor, options));
    document.layers.items[0].locked = false;
    document.layers.items[document.active].offset_x = 1;
    document.selection = try paintz.Selection.init(std.testing.allocator, 5, 4);
    try document.selection.?.mask.set(1, 1, .{ .alpha = 255 });
    try applyPdnEffect(std.testing.io, &editor, options);
    try std.testing.expectEqual(1, editor.nodes.items.len);
    try std.testing.expectEqual(255, document.selection.?.coverage(1, 1));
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
    if (std.mem.eql(u8, command, "--version") or std.mem.eql(u8, command, "version")) {
        try stdout.print("paint-z {s}\n", .{build_options.version});
        try stdout.flush();
        return;
    }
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
        } else if (std.mem.eql(u8, command, "convert")) {
            const rasterize = arguments.len == 5 and std.mem.eql(u8, arguments[4], "--rasterize-groups") and std.ascii.eqlIgnoreCase(std.fs.path.extension(arguments[3]), ".pdn");
            if (arguments.len != 4 and !rasterize) break :result error.InvalidArguments;
            var document = openProject(init, arguments[2]) catch |err| break :result err;
            defer document.deinit();
            if (rasterize) {
                const bytes = paintz.pdn_format.encodeRasterizedGroups(init.gpa, document) catch |err| break :result err;
                defer init.gpa.free(bytes);
                writeFile(init, arguments[3], bytes) catch |err| break :result err;
                break :result {};
            }
            exportDocument(init, arguments[3], document) catch |err| break :result err;
            break :result {};
        } else if (std.mem.eql(u8, command, "import-layers")) {
            if (arguments.len != 5) break :result error.InvalidArguments;
            var editor = editorFromProject(init, arguments[2]) catch |err| break :result err;
            defer editor.deinit();
            const bytes = readFile(init, arguments[3], paintz.project.max_file_size) catch |err| break :result err;
            defer init.gpa.free(bytes);
            var session: frontend.Session = .{ .editor = editor };
            session.importLayers(bytes) catch |err| break :result err;
            editor = session.editor;
            exportDocument(init, arguments[4], editor.document) catch |err| break :result err;
            break :result {};
        } else if (std.mem.eql(u8, command, "pdn-effect")) {
            if (arguments.len < 9) break :result error.InvalidArguments;
            var editor = editorFromProject(init, arguments[2]) catch |err| break :result err;
            defer editor.deinit();
            const property_arguments = arguments[9..];
            const properties = init.gpa.alloc(paintz.pdn.PropertyValue, property_arguments.len) catch |err| break :result err;
            defer init.gpa.free(properties);
            for (property_arguments, properties) |text, *property| {
                const separator = std.mem.indexOfScalar(u8, text, '=') orelse break :result error.InvalidArguments;
                const value_text = text[separator + 1 ..];
                const explicit_json = separator > 0 and text[separator - 1] == ':';
                const value: std.json.Value = if (explicit_json)
                    std.json.parseFromSliceLeaky(std.json.Value, arena, value_text, .{}) catch break :result error.InvalidProperties
                else if (std.mem.eql(u8, value_text, "true"))
                    .{ .bool = true }
                else if (std.mem.eql(u8, value_text, "false"))
                    .{ .bool = false }
                else if (parseFloat(value_text)) |number|
                    .{ .float = number }
                else |_|
                    .{ .string = value_text };
                property.* = .{ .name = text[0 .. separator - @as(usize, @intFromBool(explicit_json))], .value = value };
            }
            applyPdnEffect(init.io, &editor, .{
                .dotnet = arguments[4],
                .host = arguments[5],
                .paint_net_directory = arguments[6],
                .plugin = arguments[7],
                .type_name = arguments[8],
                .properties = properties,
            }) catch |err| break :result err;
            exportDocument(init, arguments[3], editor.document) catch |err| break :result err;
            break :result {};
        } else if (std.mem.eql(u8, command, "effects")) {
            try stdout.writeAll(effect_names ++ "\n");
            break :result {};
        } else if (std.mem.eql(u8, command, "pdn-describe") or std.mem.eql(u8, command, "pdn-list")) {
            const listing = std.mem.eql(u8, command, "pdn-list");
            if (arguments.len != @as(usize, if (listing) 6 else 7)) break :result error.InvalidArguments;
            const options: paintz.pdn.Options = .{
                .dotnet = arguments[2],
                .host = arguments[3],
                .paint_net_directory = arguments[4],
                .plugin = arguments[5],
                .type_name = if (listing) "" else arguments[6],
            };
            const description = if (listing)
                paintz.pdn.listEffects(init.gpa, init.io, options) catch |err| break :result err
            else
                paintz.pdn.describe(init.gpa, init.io, options) catch |err| break :result err;
            defer init.gpa.free(description);
            try stdout.writeAll(description);
            try stdout.writeAll("\n");
            break :result {};
        } else if (std.mem.eql(u8, command, "pdn-filetype-list")) {
            if (arguments.len != 6) break :result error.InvalidArguments;
            const response = paintz.pdn.listFileTypes(init.gpa, init.io, .{
                .dotnet = arguments[2],
                .host = arguments[3],
                .paint_net_directory = arguments[4],
                .plugin = arguments[5],
                .type_name = "",
            }) catch |err| break :result err;
            defer init.gpa.free(response);
            try stdout.writeAll(response);
            try stdout.writeAll("\n");
            break :result {};
        } else if (std.mem.eql(u8, command, "pdn-filetype-load")) {
            if (arguments.len != 10) break :result error.InvalidArguments;
            const bytes = readFile(init, arguments[2], paintz.pdn.max_filetype_bytes) catch |err| break :result err;
            defer init.gpa.free(bytes);
            var document = paintz.pdn.loadFileType(init.gpa, init.io, .{
                .dotnet = arguments[4],
                .host = arguments[5],
                .paint_net_directory = arguments[6],
                .plugin = arguments[7],
                .type_name = arguments[8],
            }, arguments[9], bytes) catch |err| break :result err;
            defer document.deinit();
            const encoded = paintz.formats.encode(init.gpa, document, arguments[3]) catch |err| break :result err;
            defer init.gpa.free(encoded);
            writeFile(init, arguments[3], encoded) catch |err| break :result err;
            break :result {};
        } else if (std.mem.eql(u8, command, "pdn-filetype-save")) {
            if (arguments.len != 10 and arguments.len != 11) break :result error.InvalidArguments;
            var document = openProject(init, arguments[2]) catch |err| break :result err;
            defer document.deinit();
            const preset = if (arguments.len == 11) readFile(init, arguments[10], paintz.pdn.maximum_save_preset_bytes) catch |err| break :result err else null;
            defer if (preset) |bytes| init.gpa.free(bytes);
            const bytes = paintz.pdn.saveFileType(init.gpa, init.io, .{
                .dotnet = arguments[4],
                .host = arguments[5],
                .paint_net_directory = arguments[6],
                .plugin = arguments[7],
                .type_name = arguments[8],
                .filetype_save_preset = preset,
            }, arguments[9], document) catch |err| break :result err;
            defer init.gpa.free(bytes);
            writeFile(init, arguments[3], bytes) catch |err| break :result err;
            break :result {};
        } else if (std.mem.eql(u8, command, "pdn-filetype-options")) {
            if (arguments.len != 9 and arguments.len != 10) break :result error.InvalidArguments;
            const preset = if (arguments.len == 10) readFile(init, arguments[9], paintz.pdn.maximum_save_preset_bytes) catch |err| break :result err else null;
            defer if (preset) |bytes| init.gpa.free(bytes);
            const options = paintz.pdn.fileTypeSaveOptions(init.gpa, init.io, .{
                .dotnet = arguments[3],
                .host = arguments[4],
                .paint_net_directory = arguments[5],
                .plugin = arguments[6],
                .type_name = arguments[7],
                .filetype_save_preset = preset,
            }, arguments[8]) catch |err| break :result err;
            defer init.gpa.free(options);
            writeFile(init, arguments[2], options) catch |err| break :result err;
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
    inline for (.{ "info", "export", "script", "demo", "import-layers", "pdn-effect", "pdn-list", "pdn-describe", "pdn-filetype-list", "pdn-filetype-load", "pdn-filetype-options", "pdn-filetype-save" }) |command| {
        try std.testing.expect(std.mem.indexOf(u8, usage, command) != null);
    }
}

test "colour and mode parsing helpers reject garbage" {
    try std.testing.expect((try parseColor("#102030")).eql(Color.rgba(16, 32, 48, 255)));
    try std.testing.expectError(error.InvalidColor, parseColor("nope"));
    try std.testing.expectEqual(paintz.blend.Mode.color_dodge, try parseMode("color_dodge"));
    try std.testing.expectError(error.InvalidMode, parseMode("sparkle"));
}

test "CLI clone-stamp image suffix samples the composite into the active layer" {
    var editor = try paintz.Editor.init(std.testing.allocator, 5, 5);
    defer editor.deinit();
    try editor.document.activePixels().set(0, 0, Color.rgba(240, 40, 20, 255));
    try editor.document.addLayer("Stamp target");
    const arguments = [_][]const u8{ "2.5", "2.5", "-2", "-2", "1", "image" };
    try applyCloneStamp(&editor, &arguments);
    try std.testing.expect(editor.document.activePixels().get(2, 2).eql(Color.rgba(240, 40, 20, 255)));
}

test "CLI clone-stamp layer suffix follows the chosen layer through reordering and offsets" {
    var editor = try paintz.Editor.init(std.testing.allocator, 6, 4);
    defer editor.deinit();
    try editor.document.activePixels().set(2, 2, Color.rgba(250, 10, 10, 255));
    const reference = editor.document.layers.items[0].id;
    try editor.document.addLayer("Stamp target");
    editor.document.layers.items[1].offset_x = 2;
    try editor.document.moveLayer(1, 0);
    const arguments = [_][]const u8{ "2.5", "2.5", "0", "0", "1", try std.fmt.allocPrint(std.testing.allocator, "layer={d}", .{reference}) };
    defer std.testing.allocator.free(arguments[5]);
    try applyCloneStamp(&editor, &arguments);
    try std.testing.expect(editor.document.activePixels().get(0, 2).eql(Color.rgba(250, 10, 10, 255)));
    try std.testing.expectEqual(0, editor.document.activePixels().get(1, 2).alpha);
}

test "CLI gradient coordinates precede optional kind and modifiers" {
    var document = try paintz.Document.init(std.testing.allocator, 12, 4);
    defer document.deinit();
    document.layers.items[0].offset_x = 2;
    const axis = [_][]const u8{ "#000000", "#ffffff", "2.5", "1.5", "6.5", "1.5" };
    try applyGradient(&document, &axis);
    try std.testing.expectEqual(255, document.activePixels().get(5, 1).red);
    try applyGradient(&document, &(axis ++ [_][]const u8{"repeat:wrap"}));
    try std.testing.expectEqual(64, document.activePixels().get(5, 1).red);
    try applyGradient(&document, &(axis ++ [_][]const u8{ "diamond", "repeat:mirror", "stops:0:#000000,0.5:#ff0000,1:#ffffff", "dither" }));
    try std.testing.expect(document.activePixels().get(5, 2).eql(Color.rgba(255, 0, 0, 255)));
    try std.testing.expectError(error.InvalidGradientKind, applyGradient(&document, &(axis ++ [_][]const u8{"round"})));
    try std.testing.expectError(error.InvalidGradientOption, applyGradient(&document, &(axis ++ [_][]const u8{"repeat:invalid"})));
    try std.testing.expectError(error.InvalidGradientOption, applyGradient(&document, &(axis ++ [_][]const u8{ "repeat:wrap", "repeat:none" })));
    try std.testing.expectError(error.InvalidGradientOption, applyGradient(&document, &(axis ++ [_][]const u8{ "dither", "dither" })));
    try std.testing.expectError(error.InvalidGradientOption, applyGradient(&document, &(axis ++ [_][]const u8{ "transparency", "transparency" })));
    try std.testing.expectError(error.InvalidGradientStops, applyGradient(&document, &(axis ++ [_][]const u8{"stops:0:#ffffff"})));
}

test "CLI transparency gradient only fades alpha" {
    var document = try paintz.Document.init(std.testing.allocator, 16, 2);
    defer document.deinit();
    for (0..16) |column| try document.activePixels().set(@intCast(column), 0, Color.rgba(200, 100, 50, 255));
    const arguments = [_][]const u8{ "#000000ff", "#000000ff", "0", "0.5", "16", "0.5", "transparency" };
    try applyGradient(&document, &arguments);
    const left = document.activePixels().get(0, 0);
    const right = document.activePixels().get(15, 0);
    try std.testing.expectEqual(@as(u8, 200), left.red);
    try std.testing.expectEqual(@as(u8, 100), left.green);
    try std.testing.expectEqual(@as(u8, 50), left.blue);
    try std.testing.expect(left.alpha >= 240);
    try std.testing.expectEqual(@as(u8, 200), right.red);
    try std.testing.expect(right.alpha <= 16);
    try std.testing.expect(document.activePixels().get(8, 0).alpha < 255 and document.activePixels().get(8, 0).alpha > 0);
}

test "CLI dodge brightens and burn darkens a painted point" {
    var document = try paintz.Document.init(std.testing.allocator, 9, 9);
    defer document.deinit();
    const source = Color.rgba(90, 120, 60, 255);
    try document.activePixels().set(4, 4, source);
    const dab = [_][]const u8{ "4.5", "4.5", "3" };
    try applyDodgeBurn(&document, .dodge, &dab);
    const lightened = document.activePixels().get(4, 4);
    try std.testing.expect(lightened.red > source.red and lightened.green > source.green and lightened.blue > source.blue);
    const burn_dab = [_][]const u8{ "4.5", "4.5", "3", "1" };
    try applyDodgeBurn(&document, .burn, &burn_dab);
    try applyDodgeBurn(&document, .burn, &burn_dab);
    const darkened = document.activePixels().get(4, 4);
    try std.testing.expect(darkened.red < lightened.red and darkened.green < lightened.green and darkened.blue < lightened.blue);
}

test "CLI liquify pushes painted pixels with an optional mode" {
    var document = try paintz.Document.init(std.testing.allocator, 9, 9);
    defer document.deinit();
    try document.activePixels().set(4, 4, Color.white);
    const dab = [_][]const u8{ "4.5", "4.5", "6.5", "4.5", "5", "1" };
    try applyLiquify(&document, &dab);
    try std.testing.expectEqual(0, document.activePixels().get(4, 4).alpha);
    try std.testing.expectEqual(255, document.activePixels().get(6, 4).alpha);
    const twirl = [_][]const u8{ "4.5", "4.5", "4.5", "4.5", "5", "1", "twirl" };
    try applyLiquify(&document, &twirl);
    try std.testing.expectError(error.InvalidMode, parseLiquifyMode("melt"));
}
