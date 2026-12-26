const std = @import("std");
const builtin = @import("builtin");
const abi = @import("plugin_abi");
const paintz = @import("paintz");
const frontend = @import("frontend");

const WindowsLibrary = struct {
    const Windows = std.os.windows;
    const search_plugin_directory = 0x100;
    const search_system32 = 0x800;

    extern "kernel32" fn LoadLibraryExW([*:0]const u16, ?Windows.HANDLE, u32) callconv(.winapi) ?Windows.HMODULE;
    extern "kernel32" fn GetProcAddress(Windows.HMODULE, [*:0]const u8) callconv(.winapi) ?abi.Query;
    extern "kernel32" fn FreeLibrary(Windows.HMODULE) callconv(.winapi) c_int;

    handle: Windows.HMODULE,

    fn open(allocator: std.mem.Allocator, path: []const u8) !WindowsLibrary {
        const wide = try std.unicode.wtf8ToWtf16LeAllocZ(allocator, path);
        defer allocator.free(wide);
        return .{ .handle = LoadLibraryExW(wide, null, search_plugin_directory | search_system32) orelse return error.PluginLoadFailed };
    }

    fn query(self: *WindowsLibrary) ?abi.Query {
        return GetProcAddress(self.handle, abi.query_symbol);
    }

    fn queryExtension(self: *WindowsLibrary) ?abi.ExtensionQuery {
        return @ptrCast(GetProcAddress(self.handle, abi.extension_query_symbol));
    }

    fn close(self: *WindowsLibrary) void {
        _ = FreeLibrary(self.handle);
    }
};

const LinuxLibrary = struct {
    handle: std.DynLib,

    fn open(_: std.mem.Allocator, path: []const u8) !LinuxLibrary {
        return .{ .handle = std.DynLib.open(path) catch return error.PluginLoadFailed };
    }

    fn query(self: *LinuxLibrary) ?abi.Query {
        return self.handle.lookup(abi.Query, abi.query_symbol);
    }

    fn queryExtension(self: *LinuxLibrary) ?abi.ExtensionQuery {
        return self.handle.lookup(abi.ExtensionQuery, abi.extension_query_symbol);
    }

    fn close(self: *LinuxLibrary) void {
        self.handle.close();
    }
};

const Library = if (builtin.os.tag == .windows) WindowsLibrary else LinuxLibrary;

pub const LoadedExtension = struct {
    library: Library,
    descriptor: abi.Extension,

    pub fn deinit(self: *LoadedExtension) void {
        if (self.descriptor.shutdown) |shutdown| shutdown(self.descriptor.context);
        self.library.close();
    }

    pub fn invoke(self: LoadedExtension, request: []const u8, response: []u8) ![]u8 {
        var response_length: usize = 0;
        const callback = self.descriptor.invoke orelse return error.PluginMissingCallback;
        if (callback(self.descriptor.context, request.ptr, request.len, response.ptr, response.len, &response_length) != abi.success) return error.PluginCallFailed;
        if (response_length > response.len) return error.PluginResponseTooLarge;
        return response[0..response_length];
    }

    pub fn brushSample(self: LoadedExtension, sample: abi.BrushSample) !abi.BrushCoverage {
        try self.requireKind(.brush);
        if (!abi.validBrushSample(sample)) return error.InvalidBrushSample;
        const result = try self.invokeValue(abi.BrushSample, sample, abi.BrushCoverage);
        if (!abi.validBrushCoverage(result)) return error.InvalidPluginBrushOutput;
        return result;
    }

    pub fn themePalette(self: LoadedExtension, request: abi.ThemeRequest) !abi.ThemePalette {
        try self.requireKind(.theme);
        if (!abi.validThemeRequest(request)) return error.InvalidThemeRequest;
        const result = try self.invokeValue(abi.ThemeRequest, request, abi.ThemePalette);
        if (!abi.validThemePalette(result)) return error.InvalidPluginThemeOutput;
        return result;
    }

    pub fn layoutInsets(self: LoadedExtension, request: abi.LayoutRequest) !abi.LayoutInsets {
        try self.requireKind(.layout);
        const result = try self.invokeValue(abi.LayoutRequest, request, abi.LayoutInsets);
        if (!abi.validLayoutInsets(request, result)) return error.InvalidPluginLayoutOutput;
        return result;
    }

    pub fn radialMenu(self: LoadedExtension) !abi.RadialMenu {
        try self.requireKind(.radial_menu);
        const result = try self.invokeValue(u32, 0, abi.RadialMenu);
        if (!abi.validRadialMenu(result)) return error.InvalidPluginRadialOutput;
        return result;
    }

    pub fn commandSpec(self: LoadedExtension) !abi.CommandSpec {
        try self.requireKind(.command);
        const label = self.descriptor.name.?[0..self.descriptor.name_length];
        if (!std.unicode.utf8ValidateSlice(label)) return error.InvalidCommandName;
        for (label) |byte| if (std.ascii.isControl(byte)) return error.InvalidCommandName;
        const spec = try self.invokeValue(abi.CommandRequest, .{ .execute = 0 }, abi.CommandSpec);
        if (!spec.valid()) return error.InvalidCommandSpec;
        return spec;
    }

    pub fn runCommand(self: LoadedExtension, value: u32) !abi.CommandResult {
        const spec = try self.commandSpec();
        if (value < spec.minimum or value > spec.maximum) return error.InvalidCommandValue;
        const result = try self.invokeValue(abi.CommandRequest, .{ .execute = 1, .value = value }, abi.CommandResult);
        if (std.enums.fromInt(abi.CommandOp, result.operation) == null or result.value > 255) return error.InvalidCommandResult;
        return result;
    }

    pub fn imageFormat(self: LoadedExtension) !abi.ImageFormat {
        try self.requireKind(.image_format);
        const format = try self.invokeValue(abi.ImageRequest, .{ .operation = .describe }, abi.ImageFormat);
        if (!format.valid()) return error.InvalidImageFormat;
        return format;
    }

    pub fn convertImage(self: LoadedExtension, memory: std.mem.Allocator, encode: bool, bytes: []const u8) ![]u8 {
        try self.requireKind(.image_format);
        const signature = "\x89PNG\r\n\x1a\n";
        if (encode and !std.mem.startsWith(u8, bytes, signature)) return error.InvalidImagePayload;
        var request: abi.ImageRequest = .{ .operation = if (encode) .encode_size else .decode_size, .data = bytes.ptr, .length = bytes.len };
        const count = try self.invokeValue(abi.ImageRequest, request, usize);
        if (count == 0 or count > 512 * 1024 * 1024) return error.InvalidImageSize;
        const output = try memory.alloc(u8, count);
        errdefer memory.free(output);
        request.operation = if (encode) .encode else .decode;
        const result = try self.invoke(std.mem.asBytes(&request), output);
        if (result.len != count or (!encode and !std.mem.startsWith(u8, result, signature))) return error.InvalidImagePayload;
        return output;
    }

    pub fn filterStroke(self: LoadedExtension, request: abi.StrokeRequest) !abi.StrokePoint {
        try self.requireKind(.stroke_filter);
        if (!abi.validStrokeRequest(request)) return error.InvalidStrokeRequest;
        const result = try self.invokeValue(abi.StrokeRequest, request, abi.StrokePoint);
        if (!abi.validStrokeOutput(request, result)) return error.InvalidPluginStrokeOutput;
        return result;
    }

    pub fn fontStyle(self: LoadedExtension, request: abi.FontRequest) !abi.FontStyle {
        try self.requireKind(.typography);
        if (!abi.validFontRequest(request)) return error.InvalidFontRequest;
        const result = try self.invokeValue(abi.FontRequest, request, abi.FontStyle);
        if (!abi.validFontStyle(request, result)) return error.InvalidPluginFontOutput;
        return result;
    }

    pub fn controlStyle(self: LoadedExtension, request: abi.ControlRequest) !abi.ControlStyle {
        try self.requireKind(.controls);
        if (!abi.validControlRequest(request)) return error.InvalidControlRequest;
        const result = try self.invokeValue(abi.ControlRequest, request, abi.ControlStyle);
        if (!abi.validControlStyle(request, result)) return error.InvalidPluginControlOutput;
        return result;
    }

    pub fn encoderMessage(self: LoadedExtension, message: abi.EncoderMessage, payload: []const u8, response: []u8) ![]u8 {
        try self.requireKind(.video_encoder);
        if (!abi.validEncoderMessage(message, payload.len)) return error.InvalidEncoderMessage;
        const allocator = std.heap.page_allocator;
        const request = try allocator.alloc(u8, @sizeOf(abi.EncoderMessage) + payload.len);
        defer allocator.free(request);
        @memcpy(request[0..@sizeOf(abi.EncoderMessage)], std.mem.asBytes(&message));
        @memcpy(request[@sizeOf(abi.EncoderMessage)..], payload);
        return self.invoke(request, response);
    }

    fn invokeValue(self: LoadedExtension, comptime Input: type, input: Input, comptime Output: type) !Output {
        var response: [@sizeOf(Output)]u8 = undefined;
        const bytes = try self.invoke(std.mem.asBytes(&input), &response);
        if (bytes.len != @sizeOf(Output)) return error.InvalidPluginPayloadSize;
        var output: Output = undefined;
        @memcpy(std.mem.asBytes(&output), bytes);
        return output;
    }

    fn requireKind(self: LoadedExtension, kind: abi.ExtensionKind) !void {
        if (self.descriptor.kind != kind) return error.PluginAbiMismatch;
    }
};

pub fn loadExtension(io: std.Io, allocator: std.mem.Allocator, path: []const u8, expected_kind: abi.ExtensionKind) !LoadedExtension {
    if (path.len == 0 or std.mem.findScalar(u8, path, 0) != null) return error.InvalidPluginPath;
    const absolute = try std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator);
    defer allocator.free(absolute);
    var library = try Library.open(allocator, absolute);
    errdefer library.close();
    const query = library.queryExtension() orelse return error.PluginMissingEntry;
    var descriptor: abi.Extension = .{ .abi_version = 0, .struct_size = 0, .kind = expected_kind };
    if (query(abi.version, @sizeOf(abi.Extension), &descriptor) != abi.success) return error.PluginAbiRejected;
    if (!abi.validExtension(descriptor) or descriptor.kind != expected_kind) return error.PluginAbiMismatch;
    return .{ .library = library, .descriptor = descriptor };
}

fn negotiate(query: abi.Query) !abi.Render {
    var effect: abi.Effect = .{ .abi_version = 0, .struct_size = 0 };
    if (query(abi.version, @sizeOf(abi.Effect), &effect) != abi.success) return error.PluginAbiRejected;
    if (effect.abi_version != abi.version or effect.struct_size != @sizeOf(abi.Effect)) return error.PluginAbiMismatch;
    return effect.render orelse error.PluginMissingRender;
}

pub fn apply(io: std.Io, editor: *paintz.Editor, path: []const u8) !void {
    var edit = try editor.begin("Native plugin effect");
    defer edit.deinit();
    const document = &edit.document;
    const pixels = try document.editablePixels();
    var local_selection: ?paintz.Selection = null;
    defer if (local_selection) |*mask| mask.deinit();
    if (document.selection) |*mask| {
        const offset = document.offset(document.active);
        if (offset.horizontal != 0 or offset.vertical != 0) {
            local_selection = try mask.inLayer(document.allocator, offset.horizontal, offset.vertical);
        }
    }
    const selection: ?*const paintz.Selection = if (local_selection) |*mask| mask else if (document.selection) |*mask| mask else null;
    if (selection) |mask| if (mask.bounds() == null) return;

    if (path.len == 0 or std.mem.findScalar(u8, path, 0) != null) return error.InvalidPluginPath;
    const allocator = document.allocator;
    const absolute = try std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator);
    defer allocator.free(absolute);
    var library = try Library.open(allocator, absolute);
    defer library.close();
    const render = try negotiate(library.query() orelse return error.PluginMissingEntry);
    const replacement = try renderPixels(allocator, render, pixels.*, selection);
    pixels.deinit();
    pixels.* = replacement;
    try edit.commit();
}

fn renderPixels(allocator: std.mem.Allocator, render: abi.Render, source: paintz.Surface, selection: ?*const paintz.Selection) !paintz.Surface {
    const input = try frontend.surfaceToRgba(allocator, source);
    defer allocator.free(input);
    const destination = try allocator.dupe(u8, input);
    defer allocator.free(destination);
    if (render(source.width, source.height, input.ptr, destination.ptr, destination.len) != abi.success) return error.PluginRenderFailed;
    if (selection) |mask| {
        for (0..source.height) |row| for (0..source.width) |column| {
            const coverage = mask.coverage(@intCast(column), @intCast(row));
            if (coverage == 255) continue;
            const offset = (row * source.width + column) * 4;
            const pixel = destination[offset..][0..4];
            const original = input[offset..][0..4];
            const color = paintz.effects.mix(paintz.Color.rgba(original[0], original[1], original[2], original[3]), paintz.Color.rgba(pixel[0], pixel[1], pixel[2], pixel[3]), coverage);
            pixel.* = .{ color.red, color.green, color.blue, color.alpha };
        };
    }
    return frontend.surfaceFromRgba(allocator, source.width, source.height, destination);
}

const Probe = struct {
    fn reject(_: u32, _: u32, _: *abi.Effect) callconv(.c) u32 {
        return 0;
    }

    fn describe(comptime effect: abi.Effect) abi.Query {
        return &struct {
            fn query(version: u32, size: u32, output: *abi.Effect) callconv(.c) u32 {
                if (version != abi.version or size != @sizeOf(abi.Effect)) return 0;
                output.* = effect;
                return abi.success;
            }
        }.query;
    }

    fn paint(width: u32, height: u32, input: [*]const u8, output: [*]u8, length: usize) callconv(.c) u32 {
        if (width != 2 or height != 1 or length != 8 or input == @as([*]const u8, output)) return 0;
        output[0] = 200;
        output[4] = 200;
        return abi.success;
    }

    fn fail(_: u32, _: u32, _: [*]const u8, output: [*]u8, _: usize) callconv(.c) u32 {
        output[0] = 200;
        return 0;
    }
};

test "plugin ABI rejects refusal, wrong versions or sizes, and absent callbacks" {
    try std.testing.expectError(error.PluginAbiRejected, negotiate(Probe.reject));
    try std.testing.expectError(error.PluginAbiMismatch, negotiate(Probe.describe(.{ .abi_version = abi.version + 1, .render = Probe.paint })));
    try std.testing.expectError(error.PluginAbiMismatch, negotiate(Probe.describe(.{ .struct_size = 0, .render = Probe.paint })));
    try std.testing.expectError(error.PluginMissingRender, negotiate(Probe.describe(.{})));
    try std.testing.expectEqual(@as(abi.Render, Probe.paint), try negotiate(Probe.describe(.{ .render = Probe.paint })));
}

test "extension callbacks return borrowed host-owned response buffers" {
    var extension = LoadedExtension{
        .library = undefined,
        .descriptor = .{ .kind = .theme, .name = "test", .name_length = 4, .invoke = ExtensionProbe.copy },
    };
    var response: [8]u8 = undefined;
    const result = try extension.invoke("paint-z", &response);
    try std.testing.expectEqualStrings("paint-z", result);
    extension.descriptor.invoke = ExtensionProbe.oversized;
    try std.testing.expectError(error.PluginResponseTooLarge, extension.invoke("", &response));
}

test "typed extension host methods validate and consume category payloads" {
    var brush = testExtension(.brush, CategoryProbe.brush);
    const coverage = try brush.brushSample(.{ .x = 4, .y = 8, .pressure = 0.75, .diameter = 12, .hardness = 0.8 });
    try std.testing.expectApproxEqAbs(@as(f32, 0.75), coverage.coverage, 0.0001);
    try std.testing.expectError(error.InvalidBrushSample, brush.brushSample(.{ .x = 0, .y = 0, .pressure = 2, .diameter = 8, .hardness = 1 }));

    var theme = testExtension(.theme, CategoryProbe.theme);
    try std.testing.expectEqual(@as(u32, 0x123456), (try theme.themePalette(.{ .dark = 1, .high_contrast = 0 })).accent);

    var layout = testExtension(.layout, CategoryProbe.layout);
    try std.testing.expectEqual(@as(u16, 100), (try layout.layoutInsets(.{ .width = 1000, .height = 800 })).left);
    try std.testing.expectError(error.PluginAbiMismatch, layout.radialMenu());

    var radial = testExtension(.radial_menu, CategoryProbe.radial);
    const menu = try radial.radialMenu();
    try std.testing.expectEqual(@as(u8, 1), menu.count);
    try std.testing.expectEqualStrings("Brush", menu.items[0].label[0..menu.items[0].label_length]);

    var encoder = testExtension(.video_encoder, CategoryProbe.encoder);
    const payload = [_]u8{ 0, 1, 2, 3, 4, 5, 6, 7 };
    var encoded: [32]u8 = undefined;
    const result = try encoder.encoderMessage(.{ .operation = .frame, .width = 2, .height = 1, .frame_index = 0, .delay_centiseconds = 8, .payload_length = payload.len }, &payload, &encoded);
    try std.testing.expectEqualSlices(u8, &payload, result);
    try std.testing.expectError(error.InvalidEncoderMessage, encoder.encoderMessage(.{ .operation = .frame, .width = 2, .height = 1, .frame_index = 0, .delay_centiseconds = 8, .payload_length = 1 }, "x", &encoded));
}

test "style and stroke slots reject mismatched, malformed and out-of-range data" {
    const font = testExtension(.typography, ExtensionProbe.invalidStyle);
    const controls = testExtension(.controls, ExtensionProbe.invalidStyle);
    const filter = testExtension(.stroke_filter, ExtensionProbe.invalidStyle);
    try std.testing.expectError(error.PluginAbiMismatch, controls.fontStyle(.{ .platform = .linux }));
    try std.testing.expectError(error.InvalidFontRequest, font.fontStyle(.{ .platform = .linux, .maximum_height = 17 }));
    try std.testing.expectError(error.InvalidPluginFontOutput, font.fontStyle(.{ .platform = .windows }));
    var button: abi.ControlRequest = .{ .role = .tool, .state = 9, .width = 100, .height = 28, .surface = 0, .outline = 0, .foreground = 0 };
    try std.testing.expectError(error.InvalidPluginControlOutput, controls.controlStyle(button));
    button.state = 16;
    try std.testing.expectError(error.InvalidControlRequest, controls.controlStyle(button));
    const point: abi.StrokePoint = .{ .x = 1, .y = 2, .pressure = 1 };
    try std.testing.expectError(error.InvalidPluginStrokeOutput, filter.filterStroke(.{ .point = point, .previous = point, .first = 1 }));
    try std.testing.expectError(error.InvalidStrokeRequest, filter.filterStroke(.{ .point = point, .previous = point, .first = 2 }));
}

test "commands and codecs reject unknown operations, reserved suffixes and unsafe sizes" {
    const command = testExtension(.command, ExtensionProbe.invalidCommand);
    try std.testing.expectError(error.InvalidCommandResult, command.runCommand(50));
    try std.testing.expect(!((abi.CommandSpec{ .step = 0 }).valid()));
    try std.testing.expect(!((abi.CommandSpec{ .initial = 101 }).valid()));
    const codec = testExtension(.image_format, ExtensionProbe.invalidCodec);
    try std.testing.expectError(error.InvalidImageFormat, codec.imageFormat());
    try std.testing.expectError(error.InvalidImageSize, codec.convertImage(std.testing.allocator, false, "large"));
    try std.testing.expectError(error.InvalidImagePayload, codec.convertImage(std.testing.allocator, false, "short"));
    try std.testing.expectError(error.InvalidImagePayload, codec.convertImage(std.testing.allocator, true, "not PNG"));
}

fn testExtension(kind: abi.ExtensionKind, callback: abi.ExtensionCall) LoadedExtension {
    return .{ .library = undefined, .descriptor = .{ .kind = kind, .name = "contract-test", .name_length = 13, .invoke = callback } };
}

const ExtensionProbe = struct {
    const input = CategoryProbe.input;
    const copyOutput = CategoryProbe.copyOutput;

    fn invalidCommand(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        const query = input(abi.CommandRequest, request, length) orelse return 0;
        const ok = if (query.execute == 0) copyOutput(abi.CommandSpec, .{}, response, capacity, response_length) else copyOutput(abi.CommandResult, .{ .operation = 0, .value = 10 }, response, capacity, response_length);
        return if (ok) abi.success else 0;
    }

    fn invalidCodec(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        const query = input(abi.ImageRequest, request, length) orelse return 0;
        var format = abi.ImageFormat{ .length = 5 };
        @memcpy(format.suffix[0..5], "PzDoc");
        const ok = switch (query.operation) {
            .describe => copyOutput(abi.ImageFormat, format, response, capacity, response_length),
            .decode_size => copyOutput(usize, if (query.data.?[0] == 'l') std.math.maxInt(usize) else 64, response, capacity, response_length),
            .decode => copyOutput(u8, 0, response, capacity, response_length),
            else => false,
        };
        return if (ok) abi.success else 0;
    }

    fn invalidStyle(_: ?*anyopaque, _: [*]const u8, _: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        @memset(response[0..capacity], 0xff);
        response_length.* = capacity;
        return abi.success;
    }

    fn copy(_: ?*anyopaque, request: [*]const u8, request_length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        if (request_length > capacity) return 0;
        @memcpy(response[0..request_length], request[0..request_length]);
        response_length.* = request_length;
        return abi.success;
    }

    fn oversized(_: ?*anyopaque, _: [*]const u8, _: usize, _: [*]u8, _: usize, response_length: *usize) callconv(.c) u32 {
        response_length.* = 9;
        return abi.success;
    }
};

const CategoryProbe = struct {
    fn copyOutput(comptime Output: type, value: Output, response: [*]u8, capacity: usize, response_length: *usize) bool {
        if (capacity < @sizeOf(Output)) return false;
        @memcpy(response[0..@sizeOf(Output)], std.mem.asBytes(&value));
        response_length.* = @sizeOf(Output);
        return true;
    }

    fn input(comptime Input: type, request: [*]const u8, request_length: usize) ?Input {
        if (request_length != @sizeOf(Input)) return null;
        var value: Input = undefined;
        @memcpy(std.mem.asBytes(&value), request[0..request_length]);
        return value;
    }

    fn brush(_: ?*anyopaque, request: [*]const u8, request_length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        const sample = input(abi.BrushSample, request, request_length) orelse return 0;
        return if (copyOutput(abi.BrushCoverage, .{ .coverage = sample.pressure }, response, capacity, response_length)) abi.success else 0;
    }

    fn theme(_: ?*anyopaque, _: [*]const u8, _: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        const palette: abi.ThemePalette = .{ .backdrop = 1, .rail = 2, .surface = 3, .hover = 4, .outline = 5, .divider = 6, .text = 7, .muted = 8, .accent = 0x123456, .warning = 10, .active = 11, .active_outline = 12 };
        return if (copyOutput(abi.ThemePalette, palette, response, capacity, response_length)) abi.success else 0;
    }

    fn layout(_: ?*anyopaque, request: [*]const u8, request_length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        if (input(abi.LayoutRequest, request, request_length) == null) return 0;
        return if (copyOutput(abi.LayoutInsets, .{ .left = 100, .top = 20, .right = 100, .bottom = 30 }, response, capacity, response_length)) abi.success else 0;
    }

    fn radial(_: ?*anyopaque, _: [*]const u8, _: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        var label: [abi.radial_label_capacity]u8 = @splat(0);
        @memcpy(label[0..5], "Brush");
        var menu: abi.RadialMenu = undefined;
        menu.count = 1;
        menu.items[0] = .{ .action_id = 1, .icon_id = 2, .label_length = 5, .label = label };
        return if (copyOutput(abi.RadialMenu, menu, response, capacity, response_length)) abi.success else 0;
    }

    fn encoder(_: ?*anyopaque, request: [*]const u8, request_length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
        if (request_length < @sizeOf(abi.EncoderMessage)) return 0;
        var message: abi.EncoderMessage = undefined;
        @memcpy(std.mem.asBytes(&message), request[0..@sizeOf(abi.EncoderMessage)]);
        const payload = request[@sizeOf(abi.EncoderMessage)..request_length];
        if (message.operation != .frame or message.payload_length != payload.len or payload.len > capacity) return 0;
        @memcpy(response[0..payload.len], payload);
        response_length.* = payload.len;
        return abi.success;
    }
};

test "plugin receives independent borrowed buffers and only successful selected pixels survive" {
    const allocator = std.testing.allocator;
    const original = paintz.Color.rgba(20, 40, 60, 255);
    var source = try paintz.Surface.init(allocator, 2, 1);
    defer source.deinit();
    try source.set(0, 0, original);
    try source.set(1, 0, original);
    var selection = try paintz.Selection.init(allocator, 2, 1);
    defer selection.deinit();
    try selection.mask.set(0, 0, paintz.Color.rgba(0, 0, 0, 128));
    var rendered = try renderPixels(allocator, Probe.paint, source, &selection);
    defer rendered.deinit();
    try std.testing.expectEqual(paintz.effects.mix(original, paintz.Color.rgba(200, 40, 60, 255), 128), rendered.get(0, 0));
    try std.testing.expectEqual(original, rendered.get(1, 0));
    try std.testing.expectError(error.PluginRenderFailed, renderPixels(allocator, Probe.fail, source, null));
    try std.testing.expectEqual(original, source.get(0, 0));
}
