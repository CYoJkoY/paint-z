const std = @import("std");
const abi = @import("plugin_abi");
const host = @import("plugin_host");
const ui = @import("ui.zig");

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
    video_encoder: ?host.LoadedExtension = null,
    theme: abi.ThemePalette = default_theme,
    radial_menu: ?abi.RadialMenu = null,

    pub fn deinit(self: *Runtime) void {
        if (self.video_encoder) |*loaded| loaded.deinit();
        if (self.layout) |*loaded| loaded.deinit();
        if (self.brush) |*loaded| loaded.deinit();
    }

    pub fn load(self: *Runtime, io: std.Io, allocator: std.mem.Allocator, path: []const u8, kind: abi.ExtensionKind) !void {
        var loaded = try host.loadExtension(io, allocator, path, kind);
        errdefer loaded.deinit();
        switch (kind) {
            .brush, .layout, .video_encoder => {
                const slot = switch (kind) {
                    .brush => &self.brush,
                    .layout => &self.layout,
                    .video_encoder => &self.video_encoder,
                    else => unreachable,
                };
                if (slot.*) |*previous| previous.deinit();
                slot.* = loaded;
            },
            .theme => {
                self.theme = try loaded.themePalette(.{ .dark = 1, .high_contrast = 0 });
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
};
