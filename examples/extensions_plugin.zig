const abi = @import("plugin_abi");

const names = [_][]const u8{ "Sample brush", "Warm theme", "Inset layout", "Tool wheel", "Raw frame encoder" };

export fn paintz_extension_query(host_version: u32, output_size: u32, output: *abi.Extension) callconv(.c) u32 {
    if (host_version != abi.version or output_size != @sizeOf(abi.Extension)) return 0;
    const raw_kind = @backingInt(output.kind);
    if (raw_kind == 0 or raw_kind > names.len) return 0;
    const index: usize = raw_kind - 1;
    output.* = .{
        .kind = output.kind,
        .name = names[index].ptr,
        .name_length = names[index].len,
        .invoke = callbackFor(output.kind),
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
    };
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
    items[0].action_id = 1;
    items[0].icon_id = 1;
    items[0].label_length = label.len;
    const menu = abi.RadialMenu{ .count = 1, .items = items };
    return if (writeValue(abi.RadialMenu, menu, response, capacity, response_length)) abi.success else 0;
}

fn encoder(_: ?*anyopaque, request: [*]const u8, length: usize, response: [*]u8, capacity: usize, response_length: *usize) callconv(.c) u32 {
    if (length < @sizeOf(abi.EncoderMessage)) return 0;
    const header = request[0..@sizeOf(abi.EncoderMessage)];
    var message: abi.EncoderMessage = undefined;
    @memcpy(@as(*[@sizeOf(abi.EncoderMessage)]u8, @ptrCast(&message)), header);
    const payload = request[@sizeOf(abi.EncoderMessage)..length];
    if (message.operation != .frame or message.payload_length != payload.len or capacity < payload.len) return 0;
    @memcpy(response[0..payload.len], payload);
    response_length.* = payload.len;
    return abi.success;
}

const std = @import("std");
