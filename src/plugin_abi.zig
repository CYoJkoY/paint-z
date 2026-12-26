const std = @import("std");

pub const version: u32 = 1;
pub const success: u32 = 1;
pub const query_symbol = "paintz_effect_query";

pub const Render = *const fn (width: u32, height: u32, source: [*]const u8, destination: [*]u8, length: usize) callconv(.c) u32;

pub const Effect = extern struct {
    abi_version: u32 = version,
    struct_size: u32 = @sizeOf(Effect),
    render: ?Render = null,
};

pub const Query = *const fn (host_version: u32, output_size: u32, output: *Effect) callconv(.c) u32;

pub const extension_query_symbol = "paintz_extension_query";
pub const ExtensionKind = enum(u32) {
    brush = 1,
    theme = 2,
    layout = 3,
    radial_menu = 4,
    video_encoder = 5,
};

pub const ExtensionCall = *const fn (context: ?*anyopaque, request: [*]const u8, request_length: usize, response: [*]u8, response_capacity: usize, response_length: *usize) callconv(.c) u32;
pub const ExtensionShutdown = *const fn (context: ?*anyopaque) callconv(.c) void;

pub const Extension = extern struct {
    abi_version: u32 = version,
    struct_size: u32 = @sizeOf(Extension),
    kind: ExtensionKind = .brush,
    name: ?[*]const u8 = null,
    name_length: usize = 0,
    context: ?*anyopaque = null,
    invoke: ?ExtensionCall = null,
    shutdown: ?ExtensionShutdown = null,
};

pub const ExtensionQuery = *const fn (host_version: u32, output_size: u32, output: *Extension) callconv(.c) u32;

pub const brush_contract_version: u32 = 1;
pub const BrushSample = extern struct {
    x: f32,
    y: f32,
    pressure: f32,
    diameter: f32,
    hardness: f32,
};
pub const BrushCoverage = extern struct { coverage: f32 };

pub const ThemeRequest = extern struct { dark: u8, high_contrast: u8, reserved: [2]u8 = .{ 0, 0 } };
pub const ThemePalette = extern struct {
    backdrop: u32,
    rail: u32,
    surface: u32,
    hover: u32,
    outline: u32,
    divider: u32,
    text: u32,
    muted: u32,
    accent: u32,
    warning: u32,
    active: u32,
    active_outline: u32,
};

pub const LayoutRequest = extern struct { width: u32, height: u32 };
pub const LayoutInsets = extern struct { left: u16, top: u16, right: u16, bottom: u16 };

pub const radial_menu_max_items = 12;
pub const radial_label_capacity = 48;
pub const RadialAction = enum(u32) {
    brush = 1,
    eraser = 2,
    line = 3,
    rectangle = 4,
    ellipse = 5,
    fill = 6,
    undo = 7,
    colors = 8,
    pencil = 9,
    wand = 10,
    eyedropper = 11,
    tone = 12,
};
pub const RadialItem = extern struct { action_id: u32, icon_id: u32, label_length: u8, label: [radial_label_capacity]u8 };
pub const RadialMenu = extern struct { count: u8, items: [radial_menu_max_items]RadialItem };

pub const EncoderOperation = enum(u32) { begin = 1, frame = 2, finish = 3, abort = 4 };
pub const encoder_response_capacity = 64 * 1024 * 1024;
pub const EncoderMessage = extern struct {
    operation: EncoderOperation,
    width: u32,
    height: u32,
    frame_index: u32,
    delay_centiseconds: u16,
    reserved: u16 = 0,
    payload_length: u32,
};

pub fn validBrushCoverage(coverage: BrushCoverage) bool {
    return std.math.isFinite(coverage.coverage) and coverage.coverage >= 0 and coverage.coverage <= 1;
}

pub fn validBrushSample(sample: BrushSample) bool {
    return std.math.isFinite(sample.x) and std.math.isFinite(sample.y) and std.math.isFinite(sample.pressure) and sample.pressure >= 0 and sample.pressure <= 1 and std.math.isFinite(sample.diameter) and sample.diameter > 0 and sample.diameter <= 32768 and std.math.isFinite(sample.hardness) and sample.hardness >= 0 and sample.hardness <= 1;
}

pub fn validThemeRequest(request: ThemeRequest) bool {
    return request.dark <= 1 and request.high_contrast <= 1 and request.reserved[0] == 0 and request.reserved[1] == 0;
}

pub fn validEncoderMessage(message: EncoderMessage, payload_length: usize) bool {
    if (message.reserved != 0 or message.payload_length != payload_length) return false;
    if (message.operation == .frame) {
        if (message.width == 0 or message.height == 0) return false;
        const pixel_count = std.math.mul(usize, message.width, message.height) catch return false;
        const expected_length = std.math.mul(usize, pixel_count, 4) catch return false;
        return payload_length == expected_length;
    }
    return true;
}

pub fn validThemePalette(palette: ThemePalette) bool {
    return palette.backdrop <= 0xffffff and palette.rail <= 0xffffff and palette.surface <= 0xffffff and palette.hover <= 0xffffff and palette.outline <= 0xffffff and palette.divider <= 0xffffff and palette.text <= 0xffffff and palette.muted <= 0xffffff and palette.accent <= 0xffffff and palette.warning <= 0xffffff and palette.active <= 0xffffff and palette.active_outline <= 0xffffff;
}

pub fn validLayoutInsets(request: LayoutRequest, insets: LayoutInsets) bool {
    if (request.width == 0 or request.height == 0) return false;
    return @as(u32, insets.left) + insets.right < request.width and @as(u32, insets.top) + insets.bottom < request.height;
}

pub fn validRadialMenu(menu: RadialMenu) bool {
    if (menu.count == 0 or menu.count > radial_menu_max_items) return false;
    for (menu.items[0..menu.count]) |item| {
        if (item.action_id == 0 or item.label_length == 0 or item.label_length > radial_label_capacity) return false;
        if (std.unicode.utf8ValidateSlice(item.label[0..item.label_length]) == false) return false;
    }
    return true;
}

test "category payload validators reject invalid plugin output" {
    try std.testing.expect(validBrushCoverage(.{ .coverage = 0.5 }));
    try std.testing.expect(!validBrushCoverage(.{ .coverage = 1.1 }));
    try std.testing.expect(validThemeRequest(.{ .dark = 1, .high_contrast = 0 }));
    try std.testing.expect(!validThemeRequest(.{ .dark = 2, .high_contrast = 0 }));
    const palette: ThemePalette = .{ .backdrop = 0x112233, .rail = 0, .surface = 0, .hover = 0, .outline = 0, .divider = 0, .text = 0, .muted = 0, .accent = 0, .warning = 0, .active = 0, .active_outline = 0 };
    try std.testing.expect(validThemePalette(palette));
    try std.testing.expect(validLayoutInsets(.{ .width = 800, .height = 600 }, .{ .left = 120, .top = 30, .right = 80, .bottom = 50 }));
    try std.testing.expect(!validLayoutInsets(.{ .width = 800, .height = 600 }, .{ .left = 800, .top = 0, .right = 1, .bottom = 0 }));
    var menu: RadialMenu = undefined;
    menu.count = 1;
    var label: [radial_label_capacity]u8 = @splat(0);
    @memcpy(label[0..5], "Brush");
    menu.items[0] = .{ .action_id = 1, .icon_id = 2, .label_length = 4, .label = label };
    try std.testing.expect(validRadialMenu(menu));
    menu.items[0].label_length = 49;
    try std.testing.expect(!validRadialMenu(menu));
}

pub fn validExtension(extension: Extension) bool {
    if (extension.abi_version != version or extension.struct_size != @sizeOf(Extension)) return false;
    const name = extension.name orelse return false;
    if (extension.name_length == 0 or extension.name_length > 256 or extension.invoke == null) return false;
    if (extension.context != null and extension.shutdown == null) return false;
    for (name[0..extension.name_length]) |byte| if (byte == 0) return false;
    return true;
}

test "extension descriptor validates version, size, name and callback" {
    const valid: Extension = .{ .kind = .theme, .name = "warm", .name_length = 4, .invoke = noop };
    try @import("std").testing.expect(validExtension(valid));
    try @import("std").testing.expect(!validExtension(.{ .abi_version = version + 1, .name = "x", .name_length = 1, .invoke = noop }));
    try @import("std").testing.expect(!validExtension(.{ .name = "x", .name_length = 1 }));
    try @import("std").testing.expect(!validExtension(.{ .name = "x", .name_length = 257, .invoke = noop }));
}

fn noop(_: ?*anyopaque, _: [*]const u8, _: usize, _: [*]u8, _: usize, _: *usize) callconv(.c) u32 {
    return success;
}
