const abi = @import("plugin_abi");

const names = [_][]const u8{ "Sample brush", "Warm theme", "Inset layout", "Tool wheel", "Grayscale Y4M encoder", "Compact type", "Quiet controls", "Gentle stabilizer", "Layer opacity %", "PZ image" };
const EncoderState = struct { delay: u16 = 0 };

export fn paintz_extension_query(host_version: u32, output_size: u32, output: *abi.Extension) callconv(.c) u32 {
    if (host_version != abi.version or output_size != @sizeOf(abi.Extension)) return 0;
    const raw_kind = @backingInt(output.kind);
    if (raw_kind == 0 or raw_kind > names.len) return 0;
    const index: usize = raw_kind - 1;
    const kind = output.kind;
    const state = if (kind == .video_encoder) std.heap.page_allocator.create(EncoderState) catch return 0 else null;
    if (state) |instance| instance.* = .{};
    output.* = .{
        .kind = kind,
        .name = names[index].ptr,
        .name_length = names[index].len,
        .invoke = callbackFor(kind),
        .context = state,
        .shutdown = if (state != null) shutdownEncoder else null,
    };
    return abi.success;
}

fn callbackFor(kind: abi.ExtensionKind) abi.ExtensionCall {
    return switch (kind) {
        .brush => brush,
        .theme => theme,
        .layout => layout,
        .radial_menu => radial,
        .video_encoder => encoder,
        .typography => typography,
        .controls => controls,
        .stroke_filter => filterStroke,
        .command => opacityCommand,
        .image_format => imageFormat,
    };
}

fn opacityCommand(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const input = readValue(abi.CommandRequest, request, length) orelse return 0;
    if (input.execute == 0) return if (writeValue(abi.CommandSpec, .{}, response, capacity, response_length)) abi.success else 0;
    if (input.execute != 1 or input.value > 100) return 0;
    const result = abi.CommandResult{ .operation = @backingInt(abi.CommandOp.layer_opacity), .value = (input.value * 255 + 50) / 100 };
    return if (writeValue(abi.CommandResult, result, response, capacity, response_length)) abi.success else 0;
}

fn imageFormat(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const input = readValue(abi.ImageRequest, request, length) orelse return 0;
    if (input.operation == .describe) {
        var format = abi.ImageFormat{ .length = 5 };
        @memcpy(format.suffix[0..5], "pzimg");
        return if (writeValue(abi.ImageFormat, format, response, capacity, response_length)) abi.success else 0;
    }
    const prefix = "PZIMG\x01";
    const bytes = (input.data orelse return 0)[0..input.length];
    const encoding = input.operation == .encode_size or input.operation == .encode;
    if (!encoding and !std.mem.startsWith(u8, bytes, prefix)) return 0;
    const png = if (encoding) bytes else bytes[prefix.len..];
    if (!std.mem.startsWith(u8, png, "\x89PNG\r\n\x1a\n")) return 0;
    const size = if (encoding) std.math.add(usize, png.len, prefix.len) catch return 0 else png.len;
    if (input.operation == .encode_size or input.operation == .decode_size) return if (writeValue(usize, size, response, capacity, response_length)) abi.success else 0;
    if (capacity < size) return 0;
    if (encoding) @memcpy(response[0..prefix.len], prefix);
    @memcpy(response[size - png.len .. size], png);
    response_length.* = size;
    return abi.success;
}

fn writeValue(comptime T: type, value: T, response: [*]u8, capacity: usize, response_length: *usize) bool {
    if (capacity < @sizeOf(T)) return false;
    @memcpy(response[0..@sizeOf(T)], @as(*const [@sizeOf(T)]u8, @ptrCast(&value)));
    response_length.* = @sizeOf(T);
    return true;
}

fn readValue(comptime T: type, request: [*]const u8, length: usize) ?T {
    if (length != @sizeOf(T)) return null;
    var value: T = undefined;
    @memcpy(@as(*[@sizeOf(T)]u8, @ptrCast(&value)), request[0..length]);
    return value;
}

fn filterStroke(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const sample = readValue(abi.StrokeRequest, request, length) orelse return 0;
    if (!abi.validStrokeRequest(sample)) return 0;
    var point = sample.point;
    if (sample.first == 0) {
        point.x += std.math.clamp((sample.previous.x - point.x) / 4, -2, 2);
        point.y += std.math.clamp((sample.previous.y - point.y) / 4, -2, 2);
    }
    return if (writeValue(abi.StrokePoint, point, response, capacity, response_length)) abi.success else 0;
}

fn typography(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const settings = readValue(abi.FontRequest, request, length) orelse return 0;
    var style: abi.FontStyle = .{};
    const family = if (settings.platform == .windows) "Segoe UI" else "DejaVu Sans";
    @memcpy(style.family[0..family.len], family);
    style.family_length = @intCast(family.len);
    return if (abi.validFontStyle(settings, style) and writeValue(abi.FontStyle, style, response, capacity, response_length)) abi.success else 0;
}

fn controls(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const control = readValue(abi.ControlRequest, request, length) orelse return 0;
    const style: abi.ControlStyle = .{
        .surface = if (control.state & abi.ControlState.pressed != 0) 0x395b59 else control.surface,
        .outline = control.outline,
        .foreground = control.foreground,
        .radius = @intCast(@min(4, @min(control.width, control.height) / 2)),
    };
    return if (abi.validControlStyle(control, style) and writeValue(abi.ControlStyle, style, response, capacity, response_length)) abi.success else 0;
}

fn brush(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const sample = readValue(abi.BrushSample, request, length) orelse return 0;
    const coverage = abi.BrushCoverage{ .coverage = sample.pressure * sample.hardness };
    return if (abi.validBrushSample(sample) and writeValue(abi.BrushCoverage, coverage, response, capacity, response_length)) abi.success else 0;
}

fn theme(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const settings = readValue(abi.ThemeRequest, request, length) orelse return 0;
    if (settings.dark > 1 or settings.high_contrast > 1) return 0;
    const palette: abi.ThemePalette = .{
        .backdrop = 0x17191d,
        .rail = 0x202329,
        .surface = 0x282c33,
        .hover = 0x343a44,
        .outline = 0x505966,
        .divider = 0x3b414a,
        .text = 0xf1f3f5,
        .muted = 0xb0b8c2,
        .accent = 0x8bd3c7,
        .warning = 0xffc078,
        .active = 0x395b59,
        .active_outline = 0x8bd3c7,
    };
    return if (writeValue(abi.ThemePalette, palette, response, capacity, response_length)) abi.success else 0;
}

fn layout(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const viewport = readValue(abi.LayoutRequest, request, length) orelse return 0;
    const side: u16 = @intCast(@min(96, viewport.width / 8));
    const insets = abi.LayoutInsets{ .left = side, .top = 48, .right = side, .bottom = 72 };
    return if (abi.validLayoutInsets(viewport, insets) and writeValue(abi.LayoutInsets, insets, response, capacity, response_length)) abi.success else 0;
}

fn radial(_: ?*anyopaque, _: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    if (length != @sizeOf(u32)) return 0;
    var items: [abi.radial_menu_max_items]abi.RadialItem = undefined;
    @memset(&items, std.mem.zeroes(abi.RadialItem));
    const label = "Brush";
    @memcpy(items[0].label[0..label.len], label);
    items[0].action_id = @backingInt(abi.RadialAction.brush);
    items[0].label_length = label.len;
    const menu = abi.RadialMenu{ .count = 1, .items = items };
    return if (writeValue(abi.RadialMenu, menu, response, capacity, response_length)) abi.success else 0;
}

fn shutdownEncoder(context: ?*anyopaque) callconv(.c) void {
    const state: *EncoderState = @ptrCast(@alignCast(context orelse return));
    std.heap.page_allocator.destroy(state);
}

fn encoder(context: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    const state: *EncoderState = @ptrCast(@alignCast(context orelse return 0));
    if (length < @sizeOf(abi.EncoderMessage)) return 0;
    const header = request[0..@sizeOf(abi.EncoderMessage)];
    var message: abi.EncoderMessage = undefined;
    @memcpy(@as(*[@sizeOf(abi.EncoderMessage)]u8, @ptrCast(&message)), header);
    const payload = request[@sizeOf(abi.EncoderMessage)..length];
    if (!abi.validEncoderMessage(message, payload.len)) return 0;
    response_length.* = 0;
    switch (message.operation) {
        .begin => {
            if (!std.ascii.eqlIgnoreCase(payload, "y4m") or message.delay_centiseconds == 0) return 0;
            const output = std.fmt.bufPrint(response[0..capacity], "YUV4MPEG2 W{d} H{d} F100:{d} Ip A1:1 Cmono\n", .{ message.width, message.height, message.delay_centiseconds }) catch return 0;
            state.delay = message.delay_centiseconds;
            response_length.* = output.len;
        },
        .frame => {
            const marker = "FRAME\n";
            const pixels = payload.len / 4;
            if (state.delay == 0 or message.delay_centiseconds != state.delay or capacity < marker.len + pixels) return 0;
            @memcpy(response[0..marker.len], marker);
            const luma = response[marker.len..][0..pixels];
            for (luma, 0..) |*pixel, index| {
                const rgba = payload[index * 4 ..][0..4];
                const gray = (@as(u32, rgba[0]) * 54 + @as(u32, rgba[1]) * 183 + @as(u32, rgba[2]) * 19 + 128) / 256;
                const alpha = @as(u32, rgba[3]);
                const flattened = (gray * alpha + 255 * (255 - alpha) + 127) / 255;
                pixel.* = @intCast(16 + (flattened * 219 + 127) / 255);
            }
            response_length.* = marker.len + pixels;
        },
        .finish, .abort => state.delay = 0,
    }
    return abi.success;
}

const std = @import("std");
