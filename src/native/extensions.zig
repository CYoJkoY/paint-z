const std = @import("std");
const abi = @import("plugin_abi");
const host = @import("plugin_host");
const ui = @import("ui.zig");
const motion = @import("motion.zig");

pub const default_theme: abi.ThemePalette = .{
    .backdrop = ui.color.backdrop,
    .rail = ui.color.rail,
    .surface = ui.color.surface,
    .hover = ui.color.hover,
    .outline = ui.color.outline,
    .divider = ui.color.divider,
    .text = ui.color.text,
    .muted = ui.color.muted,
    .accent = ui.color.accent,
    .warning = ui.color.warning,
    .active = ui.color.active,
    .active_outline = ui.color.active_outline,
};

pub const Runtime = struct {
    brush: ?host.LoadedExtension = null,
    layout: ?host.LoadedExtension = null,
    video_encoder: ?motion.Encoder = null,
    controls: ?host.LoadedExtension = null,
    stroke_filter: ?host.LoadedExtension = null,
    command: ?host.LoadedExtension = null,
    command_spec: abi.CommandSpec = .{},
    command_value: u32 = 0,
    image_format: ?host.LoadedExtension = null,
    format: abi.ImageFormat = .{},
    font: ?abi.FontStyle = null,
    theme: abi.ThemePalette = default_theme,
    radial_menu: ?abi.RadialMenu = null,

    pub fn deinit(self: *Runtime) void {
        if (self.command) |*loaded| loaded.deinit();
        if (self.image_format) |*loaded| loaded.deinit();
        if (self.stroke_filter) |*loaded| loaded.deinit();
        if (self.controls) |*loaded| loaded.deinit();
        if (self.video_encoder) |*loaded| loaded.deinit();
        if (self.layout) |*loaded| loaded.deinit();
        if (self.brush) |*loaded| loaded.deinit();
    }

    pub fn load(self: *Runtime, io: std.Io, allocator: std.mem.Allocator, path: []const u8, kind: abi.ExtensionKind) !void {
        if (kind == .video_encoder) {
            const encoder = try motion.Encoder.init(io, path);
            if (self.video_encoder) |*previous| previous.deinit();
            self.video_encoder = encoder;
            return;
        }
        var loaded = try host.loadExtension(io, allocator, path, kind);
        errdefer loaded.deinit();
        switch (kind) {
            .command => {
                self.command_spec = try loaded.commandSpec();
                self.command_value = self.command_spec.initial;
                if (self.command) |*previous| previous.deinit();
                self.command = loaded;
            },
            .image_format => {
                self.format = try loaded.imageFormat();
                if (self.image_format) |*previous| previous.deinit();
                self.image_format = loaded;
            },
            .video_encoder => unreachable,
            .brush, .layout, .controls, .stroke_filter => {
                const slot = switch (kind) {
                    .brush => &self.brush,
                    .layout => &self.layout,
                    .controls => &self.controls,
                    .stroke_filter => &self.stroke_filter,
                    else => unreachable,
                };
                if (slot.*) |*previous| previous.deinit();
                slot.* = loaded;
            },
            .theme => {
                self.theme = try loaded.themePalette(.{ .dark = 1, .high_contrast = 0 });
                loaded.deinit();
            },
            .typography => {
                self.font = try loaded.fontStyle(.{ .platform = if (@import("builtin").os.tag == .windows) .windows else .linux });
                loaded.deinit();
            },
            .radial_menu => {
                const menu = try loaded.radialMenu();
                for (menu.items[0..menu.count]) |item| {
                    if (std.enums.fromInt(abi.RadialAction, item.action_id) == null) return error.UnknownRadialAction;
                    if (item.icon_id != 0 and std.enums.fromInt(abi.RadialAction, item.icon_id) == null) return error.UnknownRadialIcon;
                }
                self.radial_menu = menu;
                loaded.deinit();
            },
        }
    }

    pub fn controlStyle(self: *const Runtime, request: abi.ControlRequest) ?abi.ControlStyle {
        const loaded = self.controls orelse return null;
        return loaded.controlStyle(request) catch null;
    }
};
