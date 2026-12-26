const std = @import("std");
const builtin = @import("builtin");
const api = @import("paint_z_api");
const icons = @import("icons.zig");
const ui = @import("ui.zig");
const picker = @import("color_picker.zig");
const stroke_input = @import("stroke_input.zig");
const motion = @import("motion.zig");
const preferences = @import("preferences.zig");
const Recovery = @import("recovery.zig").Store;
const pointer_input = @import("input.zig");
const ExportJob = @import("export_job.zig").Job;
const extensions = @import("extensions.zig");
const Market = @import("market.zig");
const plugin_abi = @import("plugin_abi");
const RadialAction = plugin_abi.RadialAction;
const Rect = ui.Rect;
const Catalog = @import("localization.zig");
const History = @import("history_view.zig");
const Key = Catalog.Key;
const platform = if (builtin.os.tag == .windows) @import("windows.zig") else @import("linux.zig");
test {
    _ = platform;
}
const allocator = std.heap.page_allocator;
const Tool = enum {
    brush,
    pencil,
    eraser,
    line,
    rectangle,
    ellipse,
    fill,
    wand,
    eyedropper,
    tone,

    pub fn freehand(self: Tool) bool {
        return self == .brush or self == .pencil or self == .eraser or self == .tone;
    }
};
const brushes = @import("brush_case.zig");
const tool_defaults = [_]u32{ 'B', 'P', 'E', 'L', 'R', 'O', 'F', 'W', 'I', 'U' };
const Parameter = enum { opacity, hardness, tolerance, spacing, strength };
const Preset = brushes.Shape;
const special_labels = [_]Key{ .brush_italic, .brush_rake, .brush_spray };
const PresetControl = struct { preset: Preset, icon: icons.Icon, label: Key };
const presets = [_]PresetControl{
    .{ .preset = .round, .icon = .tip_round, .label = .brush_round },
    .{ .preset = .soft, .icon = .tip_soft, .label = .brush_soft },
    .{ .preset = .flat, .icon = .tip_flat, .label = .brush_flat },
};
const path_modes = [_]struct { icon: icons.Icon, label: Key, hint: Key }{
    .{ .icon = .line, .label = .path_direct, .hint = .path_direct_hint },
    .{ .icon = .path_curve, .label = .path_spline, .hint = .path_spline_hint },
    .{ .icon = .path_stable, .label = .path_stabilized, .hint = .path_stabilized_hint },
};
const WorkspaceMode = enum { immersive, studio };
const RecallPanel = enum { none, layers, history, tools, document, colors };
const panels = [_]RecallPanel{ .colors, .history, .tools, .document, .layers };
const PanelSet = std.EnumSet(RecallPanel);
const RadialTrigger = enum { middle, back, forward };
const wheel = [_]struct { icon: icons.Icon, label: Key }{
    .{ .icon = .brush, .label = .wheel_brush },
    .{ .icon = .eraser, .label = .wheel_eraser },
    .{ .icon = .line, .label = .tool_line },
    .{ .icon = .rectangle, .label = .wheel_rectangle },
    .{ .icon = .ellipse, .label = .wheel_ellipse },
    .{ .icon = .wand, .label = .tool_wand },
    .{ .icon = .tone, .label = .wheel_tone },
    .{ .icon = .fill, .label = .wheel_fill },
    .{ .icon = .eyedropper, .label = .tool_eyedropper },
    .{ .icon = .undo, .label = .wheel_undo },
    .{ .icon = .colors, .label = .wheel_colors },
};
const radial_outer = 104;
const radial_inner = 47;
const toolbar_control_height = 29;
const toolbar_radius = 5;
const tool_entries = [_]struct { tool: Tool, icon: icons.Icon, label: Key }{
    .{ .tool = .brush, .icon = .brush, .label = .tool_brush },
    .{ .tool = .pencil, .icon = .pencil, .label = .tool_pencil },
    .{ .tool = .eraser, .icon = .eraser, .label = .tool_eraser },
    .{ .tool = .line, .icon = .line, .label = .tool_line },
    .{ .tool = .rectangle, .icon = .rectangle, .label = .tool_rectangle },
    .{ .tool = .ellipse, .icon = .ellipse, .label = .tool_ellipse },
    .{ .tool = .fill, .icon = .fill, .label = .tool_fill },
    .{ .tool = .wand, .icon = .wand, .label = .tool_wand },
    .{ .tool = .eyedropper, .icon = .eyedropper, .label = .tool_eyedropper },
    .{ .tool = .tone, .icon = .tone, .label = .tool_tone },
};
const compact_toolbar_width = 590;
const compact_status_width = 640;
const status_info_height = 28;
const status_line_height = 17;
const status_detail_height = 2 * status_line_height;
const dock_handle_height = 24;
const dock_row_height = 40;
const dock_expanded_height = dock_row_height + 68;
const brush_size_width = 110;
const tool_row_step = 24;
const tool_columns = 6;
const tool_grid_height: i32 = ((tool_entries.len + 2 + tool_columns - 1) / tool_columns) * tool_row_step;
const tool_header_height = 44;
const Dialog = enum { none, recovery, market, open, save, export_gif, export_mp4, frame_duration, confirm_new, confirm_open, confirm_quit, import_palette, export_palette, import_settings, export_settings, unlock, encrypt, import_brushes };
const SaveFormat = enum {
    png,
    pzdoc,
    svg,
    webp,
    jpg,
    bmp,
    tiff,
    gif,
    ora,
    psd,
    pdn,
    tga,
    dds,
    ppm,
    plugin,

    fn fromPath(path: []const u8) ?SaveFormat {
        const extension = std.fs.path.extension(path);
        if (extension.len < 2) return null;
        if (std.ascii.eqlIgnoreCase(extension, ".jpeg")) return .jpg;
        if (std.ascii.eqlIgnoreCase(extension, ".tif")) return .tiff;
        for (std.enums.values(SaveFormat)) |format| if (format != .plugin and std.ascii.eqlIgnoreCase(extension[1..], @tagName(format))) return format;
        return null;
    }
};
const Settings = struct {
    version: u8,
    default_format: SaveFormat = .png,
    default_suffix: [8]u8 = @splat(0),
    tool: Tool,
    color: u32,
    secondary_color: u32 = palette[1],
    color_mode: picker.Mode = .rgb,
    editing_right: bool = false,
    diameter: f64,
    pencil_diameter: f64,
    preset: Preset,
    path_mode: stroke_input.Mode,
    mode: WorkspaceMode,
    zoom: f64 = 1,
    radial_trigger: RadialTrigger = .middle,
    library: bool = false,
    timeline_open: bool,
    onion_enabled: bool,
    opened: [panels.len]bool = @splat(false),
    pinned: [panels.len]bool,
    favorites: preferences.Swatches,
    tool_keys: [tool_defaults.len]u32 = tool_defaults,
    parameters: [5]u16 = .{ 100, 100, 24, 25, 100 },
    tablet_button: pointer_input.TabletButton = .secondary,
};
const Blend = enum {
    normal,
    multiply,
    additive,
    color_burn,
    color_dodge,
    reflect,
    glow,
    overlay,
    difference,
    negation,
    lighten,
    darken,
    screen,
    xor,
    hard_light,
    soft_light,
    exclusion,
    subtract,
    divide,
    linear_burn,

    fn label(self: Blend) Key {
        return switch (self) {
            inline else => |mode| @field(Key, "blend_" ++ @tagName(mode)),
        };
    }
};
const dialog_line_height = 20;
const dialog_button_height = 2 * status_line_height;
const palette = [_]u32{ 0x202020ff, 0xffffffff, 0xe34a4aff, 0xf39430ff, 0xf2d04fff, 0x44b86aff, 0x38b9cfff, 0x447ae0ff, 0x9854cfff, 0xe55d9bff };
const palette_height = 154;
const full_palette_height = 314;
const favorite_columns = 6;
const favorite_pitch = 22;

const PaletteLayout = struct {
    disc: Rect,
    value: Rect,
    hex: Rect,
    apply: Rect,
    swatches: Rect,
    channels: [4]Rect,
    tabs: Rect,
    compact: bool,
    grid: Rect,

    fn rows(self: PaletteLayout) usize {
        return @intCast(@min(5, @divTrunc(self.grid.height + 5, favorite_pitch)));
    }

    fn maxRow(self: PaletteLayout, count: usize) usize {
        return (count + favorite_columns - 1) / favorite_columns -| self.rows();
    }

    fn init(bounds: Rect) ?PaletteLayout {
        if (bounds.height < palette_height or bounds.width < 220) return null;
        const left = bounds.left + 12;
        const right = bounds.right() - 12;
        const top = bounds.top;
        const compact = bounds.height < full_palette_height;
        const fields = left + @as(i32, if (compact) 60 else 82);
        const tab_top = top + @as(i32, if (compact) 45 else 154);
        const pitch: i32 = if (compact) 20 else 26;
        var channels: [4]Rect = undefined;
        for (&channels, 0..) |*channel, index| channel.* = .{ .left = left, .top = tab_top + pitch + 4 + @as(i32, @intCast(index)) * pitch, .width = right - left, .height = pitch - 2 };
        const side: i32 = if (compact) 49 else 73;
        const disc_top = top + @as(i32, if (compact) 74 else 49);
        const grid_top = top + @as(i32, if (compact) 150 else 290);
        return .{
            .grid = .{ .left = left, .top = grid_top, .width = right - left, .height = @max(0, bounds.bottom() - grid_top - 4) },
            .disc = .{ .left = left + 2, .top = disc_top, .width = side, .height = side },
            .value = .{ .left = fields, .top = disc_top + 2, .width = right - fields, .height = 15 },
            .hex = .{ .left = fields, .top = disc_top + 23, .width = right - fields - 28, .height = 26 },
            .apply = .{ .left = right - 24, .top = disc_top + 23, .width = 24, .height = 26 },
            .swatches = .{ .left = left, .top = top + 129, .width = right - left, .height = 18 },
            .channels = channels,
            .tabs = .{ .left = left, .top = tab_top, .width = right - left, .height = pitch },
            .compact = compact,
        };
    }

    fn track(self: PaletteLayout, index: usize) Rect {
        const row = self.channels[index];
        return .{ .left = row.left + 20, .top = row.top + @divTrunc(row.height - 12, 2), .width = row.width - 69, .height = 12 };
    }

    fn swatch(self: PaletteLayout, index: usize) Rect {
        const column: i32 = @intCast(index);
        const step: i32 = @intCast(palette.len);
        const start = @divTrunc(column * self.swatches.width, step);
        const end = @divTrunc((column + 1) * self.swatches.width, step);
        return .{ .left = self.swatches.left + start, .top = self.swatches.top, .width = end - start - 3, .height = self.swatches.height };
    }
};

const ColorDrag = union(enum) { disc, value, channel: usize };

const RadialFace = struct {
    horizontal: i32,
    vertical: i32,
    selected: ?usize,
    current: ?usize,
    count: usize = wheel.len,
    theme: plugin_abi.ThemePalette = extensions.default_theme,

    fn step(self: RadialFace) f32 {
        return 2 * std.math.pi / @as(f32, @floatFromInt(self.count));
    }

    fn angle(self: RadialFace, dx: f32, dy: f32) f32 {
        return @mod(std.math.atan2(dx, -dy) + self.step() / 2, 2 * std.math.pi);
    }

    fn sector(self: RadialFace, turn: f32) usize {
        return @min(self.count - 1, @as(usize, @intFromFloat(turn / self.step())));
    }

    fn bounds(self: RadialFace) Rect {
        return .{ .left = self.horizontal - radial_outer, .top = self.vertical - radial_outer, .width = 2 * radial_outer, .height = 2 * radial_outer };
    }

    fn iconBounds(self: RadialFace, index: usize) Rect {
        const turn: f32 = @as(f32, @floatFromInt(index)) * self.step();
        const middle = ui.number(radial_outer + radial_inner) / 2;
        const left: i32 = @intFromFloat(@round(middle * @sin(turn)));
        const top: i32 = @intFromFloat(@round(-middle * @cos(turn)));
        return .{ .left = self.horizontal + left - 12, .top = self.vertical + top - 12, .width = 24, .height = 24 };
    }

    pub fn sample(self: RadialFace, horizontal: f32, vertical: f32) ui.Paint {
        const theme = self.theme;
        const dx = horizontal - ui.number(self.horizontal);
        const dy = vertical - ui.number(self.vertical);
        const radius = @sqrt(dx * dx + dy * dy);
        const rim = @max(radius - radial_outer, radial_inner - radius);
        const alpha = ui.coverage(rim);
        if (alpha == 0) return .{ .rgb = 0, .alpha = 0 };
        const turn = self.angle(dx, dy);
        const index = self.sector(turn);
        const offset = @mod(turn, self.step());
        const seam = radius * @sin(@min(offset, self.step() - offset));
        const divider = if (self.count == 1) 0 else ui.coverage(0.8 - seam);
        const base = if (self.selected == index) theme.active else if (self.current == index) theme.hover else theme.surface;
        const border = if (self.selected == index) theme.active_outline else theme.outline;
        const face = ui.mix(border, base, ui.coverage(rim + 1.4));
        return .{ .rgb = ui.mix(face, theme.outline, divider), .alpha = alpha };
    }
};

const Action = union(enum) {
    tool_options,
    plugin_options,
    plugin_step: bool,
    plugin_execute,
    tablet_mapping,
    bind_key,
    parameter: struct { kind: Parameter, increase: bool },
    panel: RecallPanel,
    tool: Tool,
    deselect,
    auto_light,
    preset: Preset,
    pen: usize,
    pen_previous,
    pen_next,
    cycle_path,
    swatch: usize,
    edit_right: bool,
    color_mode: ?picker.Mode,
    channel: picker.Channel,
    add_color,
    remove_color,
    backup: Dialog,
    hex_edit,
    hex_apply,
    new,
    open,
    save,
    save_as,
    undo,
    redo,
    add_layer,
    delete_layer,
    layer_row: usize,
    history_row: usize,
    layer_page: bool,
    previous_layer,
    next_layer,
    duplicate_layer,
    layer_visibility,
    layer_lock,
    layer_group,
    layer_ungroup,
    layer_clip,
    merge_up,
    merge_down,
    split_layer,
    blend_previous,
    blend_next,
    timeline,
    frame: usize,
    new_frame,
    duplicate_frame,
    delete_frame,
    playback,
    onion,
    frame_duration,
    export_gif,
    export_mp4,
    smaller,
    larger,
    market,
    mode,
    pin,
    dismiss,
};

const Control = struct {
    bounds: Rect,
    action: Action,
    label: ?Key,
    icon: icons.Icon,
    owner: RecallPanel = .none,
};

const FocusTargets = struct {
    entries: [@max(Controls.toolbar_capacity, 56) * (panels.len + 2)]Control = undefined,
    count: usize = 0,
    current: ?usize = null,

    fn append(self: *FocusTargets, app: *const App, controls: Controls, owner: RecallPanel) void {
        for (controls.items()) |item| {
            if (!app.available(item.action)) continue;
            const target = &self.entries[self.count];
            target.* = item;
            target.owner = owner;
            if (app.focused) |focused| {
                if (std.meta.eql(focused, target.*)) self.current = self.count;
            }
            if (app.hex_editing and owner == .colors) switch (item.action) {
                .hex_edit => if (app.editing_channel == null) {
                    self.current = self.count;
                },
                .channel => |channel| if (app.editing_channel == channel) {
                    self.current = self.count;
                },
                else => {},
            };
            self.count += 1;
        }
    }
};

const Controls = struct {
    const toolbar_capacity = 9 + studio_actions.len + tool_entries.len + palette.len;
    entries: [@max(toolbar_capacity, 56)]Control = undefined,
    count: usize = 0,

    fn add(self: *Controls, bounds: Rect, action: Action, label: ?Key, icon: icons.Icon) void {
        if (bounds.width <= 0 or bounds.height <= 0) return;
        self.entries[self.count] = .{ .bounds = bounds, .action = action, .label = label, .icon = icon };
        self.count += 1;
    }

    fn items(self: *const Controls) []const Control {
        return self.entries[0..self.count];
    }

    fn hit(self: *const Controls, horizontal: i32, vertical: i32) ?Action {
        for (self.items()) |control| if (control.bounds.contains(horizontal, vertical)) return control.action;
        return null;
    }

    fn addBrushSize(self: *Controls, left: i32, top: i32) void {
        self.add(.{ .left = left, .top = top, .width = 30, .height = 28 }, .smaller, null, .minus);
        self.add(.{ .left = left + brush_size_width - 30, .top = top, .width = 30, .height = 28 }, .larger, null, .plus);
    }
};

const studio_actions = [_]struct { action: Action, label: Key, icon: icons.Icon }{
    .{ .action = .new, .label = .action_new, .icon = .new_document },
    .{ .action = .open, .label = .action_open, .icon = .open },
    .{ .action = .save, .label = .action_save, .icon = .save },
    .{ .action = .save_as, .label = .action_save_as, .icon = .save_as },
    .{ .action = .undo, .label = .action_undo, .icon = .undo },
    .{ .action = .redo, .label = .action_redo, .icon = .redo },
    .{ .action = .add_layer, .label = .action_add_layer, .icon = .add_layer },
    .{ .action = .previous_layer, .label = .action_previous_layer, .icon = .previous },
    .{ .action = .next_layer, .label = .action_next_layer, .icon = .next },
};

pub const App = struct {
    const page_size = 4;
    const preview_size = 64;

    context: *api.pz_context,
    io: std.Io,
    catalog: Catalog = .{},
    extensions: extensions.Runtime = .{},
    market: Market = .{},
    video_extension: []const u8 = "mp4",
    insets: plugin_abi.LayoutInsets = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 },
    tool: Tool = .brush,
    color: u32 = palette[0],
    other_color: u32 = palette[1],
    other_hsv: picker.Hsv = .{},
    editing_right: bool = false,
    stroke_right: bool = false,
    stroke_color: u32 = palette[0],
    color_mode: picker.Mode = .rgb,
    compact_channels: bool = false,
    editing_channel: ?picker.Channel = null,
    favorites: preferences.Swatches = .{},
    favorite_row: usize = 0,
    favorite_delta: i32 = 0,
    zoom_delta: i32 = 0,
    password: [128]u8 = @splat(0),
    password_len: usize = 0,
    hsv: picker.Hsv = picker.Hsv.fromColor(palette[0], .{}),
    color_drag: ?ColorDrag = null,
    hex_editing: bool = false,
    hex_selected: bool = false,
    hex_error: bool = false,
    hex_buffer: [48]u8 = undefined,
    hex_len: usize = 0,
    hex_caret: usize = 0,
    diameter: f64 = 8,
    pencil_diameter: f64 = 1,
    preset: Preset = .round,
    case: brushes.Library = .{},
    pen_page: usize = 0,
    pen_index: ?usize = null,
    plugin_selected: bool = true,
    path_mode: stroke_input.Mode = .spline,
    stroke_input_state: stroke_input.Input = .{},
    zoom: f64 = 1,
    pan_x: f64 = 0,
    pan_y: f64 = 0,
    panning: bool = false,
    wheel_remainder: i32 = 0,
    has_selection: bool = false,
    selection_mask: []u8 = &.{},
    dragging: bool = false,
    pressed_control: ?Rect = null,
    start_x: i32 = 0,
    start_y: i32 = 0,
    last_x: i32 = 0,
    last_y: i32 = 0,
    dirty: bool = false,
    recovery: ?Recovery = null,
    export_job: ?*ExportJob = null,
    background_exports: bool = false,
    safe_mode: bool = false,
    selected_layers: std.ArrayList(usize) = .empty,
    layer_order: u64 = 0,
    layer_drag: ?struct { index: usize, x: i32, y: i32 } = null,
    layer_locked: bool = false,
    layer_clipping: bool = false,
    tool_options: bool = false,
    plugin_options: bool = false,
    binding_tool: bool = false,
    tool_keys: [tool_defaults.len]u32 = tool_defaults,
    parameters: [5]u16 = .{ 100, 100, 24, 25, 100 },
    focused: ?Control = null,
    pointer_pressure: f64 = 1,
    tablet_button: pointer_input.TabletButton = .secondary,
    tablet_tool: ?Tool = null,
    tablet_right: bool = false,
    quit: bool = false,
    dialog: Dialog = .none,
    dialog_error: ?Key = null,
    path: std.ArrayList(u8) = .empty,
    save_path: std.ArrayList(u8) = .empty,
    source_path: std.ArrayList(u8) = .empty,
    default_format: SaveFormat = .png,
    default_suffix: [8]u8 = @splat(0),
    save_as: bool = false,
    format_menu: bool = false,
    layer_only: bool = false,
    paste_generation: usize = 0,
    image: []u32 = &.{},
    image_width: u32 = 0,
    image_height: u32 = 0,
    view: ?api.pz_stroke_region = null,
    view_step: u32 = 1,
    cache_width: u32 = 0,
    cache_height: u32 = 0,
    status: [512]u8 = @splat(0),
    status_len: usize = 0,
    status_key: ?Key = .hud_shortcuts,
    active_layer: usize = 0,
    layer_count: usize = 1,
    history: History = .{},
    layer_position: usize = 0,
    previous_layer: ?usize = null,
    next_layer: ?usize = null,
    layer_page: usize = 0,
    rows: [page_size + 1]struct {
        index: usize = 0,
        visible: bool = true,
        name: [192]u8 = undefined,
        length: usize = 0,
        pixels: [preview_size * preview_size]u32 = undefined,
        width: u32 = 0,
        height: u32 = 0,
        revision: u64 = 0,

        fn refresh(self: *@This(), context: *api.pz_context) void {
            const revision = api.pz_layer_revision(context, self.index);
            if (revision == self.revision and self.width > 0) return;
            self.revision = revision;
            self.width = 0;
            self.height = 0;
            if (api.pz_layer_thumbnail_sized(context, self.index, preview_size, &self.width, &self.height) == 0) return;
            var length: usize = 0;
            const rgba = api.pz_result(context, &length);
            for (self.pixels[0 .. length / 4], 0..) |*pixel, offset| {
                const checker: u32 = if ((offset % self.width / 5 + offset / self.width / 5) % 2 == 0) 0xe6e6e6 else 0xc0c0c0;
                pixel.* = App.overPixel(rgba[offset * 4 ..][0..4].*, checker);
            }
        }

        fn draw(self: *const @This(), canvas: anytype, thumb: Rect) void {
            if (self.width == 0 or self.height == 0) return;
            const zoom = @as(f64, @floatFromInt(@min(thumb.width, thumb.height) - 4)) / @as(f64, @floatFromInt(@max(self.width, self.height)));
            const width = @max(1, @as(i32, @intFromFloat(@as(f64, @floatFromInt(self.width)) * zoom)));
            const height = @max(1, @as(i32, @intFromFloat(@as(f64, @floatFromInt(self.height)) * zoom)));
            canvas.image(thumb.left + @divTrunc(thumb.width - width, 2), thumb.top + @divTrunc(thumb.height - height, 2), self.width, self.height, zoom, self.pixels[0 .. self.width * self.height]);
        }
    } = @splat(.{}),
    active_row: usize = 0,
    layer_visible: bool = true,
    layer_joined: bool = false,
    layer_blend: Blend = .normal,
    can_join_up: bool = false,
    can_join_down: bool = false,
    timeline_open: bool = false,
    onion_enabled: bool = false,
    onion_background: []u32 = &.{},
    active_frame: usize = 0,
    frame_count: usize = 1,
    frame_delays: [256]u16 = @splat(10),
    playback_at: ?i64 = null,
    mode: WorkspaceMode = .immersive,
    panel: RecallPanel = .none,
    parked: PanelSet = .empty,
    pinned: PanelSet = .empty,
    panel_pinned: bool = false,
    radial_open: bool = false,
    radial_trigger: RadialTrigger = .middle,
    radial_x: i32 = 0,
    radial_y: i32 = 0,
    radial_origin_x: i32 = 0,
    radial_origin_y: i32 = 0,
    radial_keyboard: ?usize = null,
    pointer_x: i32 = 0,
    pointer_y: i32 = 0,
    viewport_width: i32 = 1100,
    viewport_height: i32 = 820,
    panel_close_at: ?i64 = null,
    panel_hold: bool = false,

    const panel_close_delay_ms: i64 = 220;

    fn init(io: std.Io) !App {
        var self: App = .{ .context = api.pz_create(800, 600) orelse return error.CreateFailed, .io = io };
        self.refresh();
        return self;
    }

    fn deinit(self: *App) void {
        self.selected_layers.deinit(allocator);
        if (self.export_job) |job| job.deinit(self.io);
        if (self.recovery) |*store| store.deinit(self.io);
        std.crypto.secureZero(u8, &self.password);
        self.extensions.deinit();
        self.case.deinit();
        self.market.deinit(self.io);
        api.pz_destroy(self.context);
        allocator.free(self.image);
        allocator.free(self.selection_mask);
        allocator.free(self.onion_background);
        self.path.deinit(allocator);
        self.save_path.deinit(allocator);
        self.source_path.deinit(allocator);
    }

    fn tell(self: *App, message: []const u8) void {
        self.status_key = null;
        self.status_len = @min(message.len, self.status.len);
        @memcpy(self.status[0..self.status_len], message[0..self.status_len]);
    }

    pub fn text(self: *const App, message: Key) []const u8 {
        return self.catalog.text(message);
    }

    fn fitLabel(self: *const App, canvas: anytype, left: i32, baseline: i32, width: i32, message: Key, rgb: u32) void {
        ui.fitted(canvas, left, baseline, width, canvas.labelText(self.text(message), Catalog.english(message)), rgb);
    }

    fn check(self: *App, result: c_int) bool {
        if (result != 0) return true;
        self.tell(std.mem.span(api.pz_error(self.context)));
        return false;
    }

    fn command(self: *App, json: []const u8) void {
        self.stopPlayback();
        self.cancelStroke();
        if (self.check(api.pz_apply(self.context, json.ptr, json.len, null, 0))) {
            self.dirty = true;
            self.refresh();
            self.recoverChanged();
        }
    }

    fn recoverChanged(self: *App) void {
        if (self.dirty) if (self.recovery) |*store| store.changed(self.io, self.context);
    }

    fn refresh(self: *App) void {
        self.paste_generation +%= 1;
        self.refreshWorkspace();
        self.refreshImage();
    }

    fn refreshImage(self: *App) void {
        self.image_width = api.pz_width(self.context);
        self.image_height = api.pz_height(self.context);
        self.view = null;
        self.view_step = 1;
        self.cache_width = self.image_width;
        self.cache_height = self.image_height;
        if (@as(u64, self.image_width) * self.image_height > 4 * 1024 * 1024) {
            self.view_step = @intFromFloat(@ceil(@max(1, 1 / self.zoom)));
            const start = self.position(0, self.canvasTop());
            const end = self.position(self.viewport_width, self.canvasBottom());
            const step: i32 = @intCast(self.view_step);
            const left = std.math.clamp(@divFloor(start.x, step) * step, 0, @as(i32, @intCast(self.image_width)));
            const top = std.math.clamp(@divFloor(start.y, step) * step, 0, @as(i32, @intCast(self.image_height)));
            const right = std.math.clamp(@divFloor(end.x + step, step) * step, left, @as(i32, @intCast(self.image_width)));
            const bottom = std.math.clamp(@divFloor(end.y + step, step) * step, top, @as(i32, @intCast(self.image_height)));
            self.view = .{ .left = left, .top = top, .right = right, .bottom = bottom };
            self.cache_width = @intCast(@divTrunc(right - left + step - 1, step));
            self.cache_height = @intCast(@divTrunc(bottom - top + step - 1, step));
        }
        if (self.cache_width == 0 or self.cache_height == 0) {
            allocator.free(self.image);
            self.image = &.{};
            return;
        }
        self.refreshOnion();
        if (!self.check(if (self.view) |region| api.pz_render_view(self.context, region, self.view_step, -1) else api.pz_render(self.context))) return;
        var length: usize = 0;
        const rgba = api.pz_result(self.context, &length);
        const count = length / 4;
        if (self.image.len != count) {
            const replacement = allocator.alloc(u32, count) catch {
                self.status_key = .status_out_of_memory;
                return;
            };
            allocator.free(self.image);
            self.image = replacement;
        }
        self.refreshSelection(count);
        for (self.image, 0..) |*pixel, index| {
            pixel.* = self.canvasPixel(rgba[index * 4 ..][0..4].*, index % self.cache_width, index / self.cache_width);
        }
    }

    fn refreshSelection(self: *App, count: usize) void {
        const required = if (self.has_selection) count else 0;
        if (self.selection_mask.len != required) {
            allocator.free(self.selection_mask);
            self.selection_mask = &.{};
            if (required == 0) return;
            self.selection_mask = allocator.alloc(u8, required) catch {
                self.status_key = .status_out_of_memory;
                return;
            };
        }
        if (required > 0 and !self.check(if (self.view) |region| api.pz_selection_view(self.context, region, self.view_step, self.selection_mask.ptr, required) else api.pz_selection_mask(self.context, self.selection_mask.ptr, required))) {
            allocator.free(self.selection_mask);
            self.selection_mask = &.{};
        }
    }

    fn refreshWorkspace(self: *App) void {
        self.loadLayerPage(null);
    }

    fn pageCount(self: *const App) usize {
        return (self.layer_count + page_size - 1) / page_size;
    }

    fn loadLayerPage(self: *App, requested: ?usize) void {
        self.readWorkspace(requested, false);
    }

    fn readWorkspace(self: *App, requested: ?usize, history_only: bool) void {
        if (self.dragging or !self.check(api.pz_workspace_state(self.context))) return;
        const Layer = struct { id: u32, parent: ?u32, name: []const u8, frame: usize, visible: bool, locked: bool, clipping: bool, joined: bool, mode: Blend };
        const State = struct {
            active: usize,
            selection: bool,
            frame: usize,
            frame_delays: []const u16,
            can_join_up: bool,
            can_join_down: bool,
            layers: []const Layer,
            history_nodes: []const History.Node,
            history_id: usize,
        };
        var length: usize = 0;
        const bytes = api.pz_result(self.context, &length);
        const parsed = std.json.parseFromSlice(State, allocator, bytes[0..length], .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch {
            self.status_key = .status_invalid_state;
            return;
        };
        defer parsed.deinit();
        const state = parsed.value;
        self.history.update(state.history_nodes, state.history_id, self.boundsFor(.history));
        if (history_only) return;
        const indices = allocator.alloc(usize, state.layers.len) catch return;
        defer allocator.free(indices);
        var order = std.hash.Wyhash.init(0);
        for (state.layers) |item| order.update(std.mem.asBytes(&item.id));
        const identity = order.final();
        if (self.layer_order != identity or self.active_frame != state.frame or
            std.mem.findScalar(usize, self.selected_layers.items, state.active) == null)
        {
            self.selected_layers.clearRetainingCapacity();
        }
        self.layer_order = identity;
        self.active_layer = state.active;
        self.has_selection = state.selection;
        self.active_frame = state.frame;
        self.frame_count = state.frame_delays.len;
        @memcpy(self.frame_delays[0..self.frame_count], state.frame_delays);
        self.can_join_up = state.can_join_up;
        self.can_join_down = state.can_join_down;
        self.previous_layer = null;
        self.next_layer = null;
        self.layer_count = 0;
        layers: for (state.layers, 0..) |layer, index| {
            if (layer.frame != self.active_frame) continue;
            var parent = layer.parent;
            while (parent) |id| {
                for (state.layers) |ancestor| {
                    if (ancestor.id != id) continue;
                    if (ancestor.joined and index != self.active_layer) continue :layers;
                    parent = ancestor.parent;
                    break;
                } else break;
            }
            if (index < self.active_layer) self.previous_layer = index;
            if (index == self.active_layer) self.layer_position = self.layer_count;
            if (index > self.active_layer and self.next_layer == null) self.next_layer = index;
            indices[self.layer_count] = index;
            self.layer_count += 1;
        }
        const layer = state.layers[self.active_layer];
        self.layer_visible = layer.visible;
        self.layer_locked = layer.locked;
        self.layer_clipping = layer.clipping;
        self.layer_joined = layer.joined;
        self.layer_blend = layer.mode;
        const active = self.layer_count - 1 - self.layer_position;
        self.layer_page = @min(requested orelse active / page_size, self.pageCount() - 1);
        const first = self.layer_page * page_size;
        const count = @min(page_size, self.layer_count - first);
        self.active_row = if (active / page_size == self.layer_page) active % page_size else page_size;
        for (&self.rows, 0..) |*row, slot| {
            if (slot >= count and slot != self.active_row) continue;
            const index = if (slot == page_size) self.active_layer else indices[self.layer_count - 1 - first - slot];
            const item = state.layers[index];
            row.index = index;
            row.visible = item.visible;
            row.length = @min(row.name.len, item.name.len);
            while (row.length < item.name.len and item.name[row.length] & 0xc0 == 0x80) row.length -= 1;
            @memcpy(row.name[0..row.length], item.name[0..row.length]);
            row.refresh(self.context);
        }
    }

    fn displayPixel(rgba: [4]u8, horizontal: usize, vertical: usize) u32 {
        const checker: u32 = if ((horizontal / 12 + vertical / 12) % 2 == 0) 230 else 192;
        return overPixel(rgba, checker * 0x010101);
    }

    fn overPixel(rgba: [4]u8, background: u32) u32 {
        const alpha: u32 = rgba[3];
        const red = (@as(u32, rgba[0]) * alpha + ((background >> 16) & 255) * (255 - alpha) + 127) / 255;
        const green = (@as(u32, rgba[1]) * alpha + ((background >> 8) & 255) * (255 - alpha) + 127) / 255;
        const blue = (@as(u32, rgba[2]) * alpha + (background & 255) * (255 - alpha) + 127) / 255;
        return red << 16 | green << 8 | blue;
    }

    fn canvasPixel(self: *const App, rgba: [4]u8, horizontal: usize, vertical: usize) u32 {
        const index = vertical * self.cache_width + horizontal;
        const x = horizontal * self.view_step + @as(usize, @intCast(if (self.view) |region| region.left else 0));
        const y = vertical * self.view_step + @as(usize, @intCast(if (self.view) |region| region.top else 0));
        const rgb = if (self.onion_background.len == 0) displayPixel(rgba, x, y) else overPixel(rgba, self.onion_background[index]);
        const mask = self.selection_mask;
        if (mask.len == 0) return rgb;
        if (mask[index] == 0) return overPixel(.{ 43, 32, 75, 148 }, rgb);
        if (x == 0 or y == 0 or x + self.view_step >= self.image_width or y + self.view_step >= self.image_height or
            (horizontal > 0 and mask[index - 1] == 0) or (horizontal + 1 < self.cache_width and mask[index + 1] == 0) or
            (vertical > 0 and mask[index - self.cache_width] == 0) or (vertical + 1 < self.cache_height and mask[index + self.cache_width] == 0))
            return if ((x + y) % 8 < 4) 0xffffff else 0x081321;
        return rgb;
    }

    fn refreshOnion(self: *App) void {
        const width = self.cache_width;
        const height = self.cache_height;
        const count = if (self.onion_enabled and self.frame_count > 1 and self.playback_at == null) @as(usize, width) * height else 0;
        if (self.onion_background.len != count) {
            allocator.free(self.onion_background);
            self.onion_background = if (count == 0) &.{} else allocator.alloc(u32, count) catch &.{};
        }
        if (self.onion_background.len == 0) return;
        for (self.onion_background, 0..) |*pixel, index| pixel.* = displayPixel(.{ 0, 0, 0, 0 }, index % width, index / width);
        const neighbors = [_]struct { frame: ?usize, tint: [3]u8 }{
            .{ .frame = if (self.active_frame + 1 < self.frame_count) self.active_frame + 1 else null, .tint = .{ 75, 134, 234 } },
            .{ .frame = if (self.active_frame > 0) self.active_frame - 1 else null, .tint = .{ 232, 91, 118 } },
        };
        for (neighbors) |neighbor| {
            const frame = neighbor.frame orelse continue;
            if ((if (self.view) |region| api.pz_render_view(self.context, region, self.view_step, @intCast(frame)) else api.pz_render_frame(self.context, frame)) == 0) continue;
            const rgba = api.pz_result(self.context, null);
            for (self.onion_background, 0..) |*pixel, index| {
                const alpha = rgba[index * 4 + 3] / 4;
                if (alpha != 0) pixel.* = overPixel(neighbor.tint ++ [1]u8{alpha}, pixel.*);
            }
        }
    }

    fn updateStrokePreview(self: *App) bool {
        if (self.view) |region| {
            var damage: api.pz_stroke_region = undefined;
            if (!self.check(api.pz_stroke_damage(self.context, &damage))) return false;
            const step: i32 = @intCast(self.view_step);
            const clipped: api.pz_stroke_region = .{
                .left = @max(region.left, @divFloor(damage.left, step) * step),
                .top = @max(region.top, @divFloor(damage.top, step) * step),
                .right = @min(region.right, @divFloor(damage.right + step - 1, step) * step),
                .bottom = @min(region.bottom, @divFloor(damage.bottom + step - 1, step) * step),
            };
            if (clipped.left >= clipped.right or clipped.top >= clipped.bottom) return true;
            if (!self.check(api.pz_render_view(self.context, clipped, self.view_step, -1))) return false;
            const width: usize = @intCast(@divTrunc(clipped.right - clipped.left + step - 1, step));
            const height: usize = @intCast(@divTrunc(clipped.bottom - clipped.top + step - 1, step));
            const left: usize = @intCast(@divTrunc(clipped.left - region.left, step));
            const top: usize = @intCast(@divTrunc(clipped.top - region.top, step));
            const rgba = api.pz_result(self.context, null);
            for (0..height) |row| for (0..width) |column| {
                const offset = (row * width + column) * 4;
                self.image[(top + row) * self.cache_width + left + column] = self.canvasPixel(rgba[offset..][0..4].*, left + column, top + row);
            };
            return true;
        }
        var patch: api.pz_stroke_region = undefined;
        if (!self.check(api.pz_stroke_preview(self.context, &patch))) return false;
        if (patch.left == patch.right) return true;
        const left: usize = @intCast(patch.left);
        const top: usize = @intCast(patch.top);
        const width: usize = @intCast(patch.right - patch.left);
        const height: usize = @intCast(patch.bottom - patch.top);
        const rgba = api.pz_result(self.context, null);
        for (0..height) |row| {
            for (0..width) |column| {
                const horizontal = left + column;
                const vertical = top + row;
                const index = (row * width + column) * 4;
                self.image[vertical * self.image_width + horizontal] = self.canvasPixel(rgba[index..][0..4].*, horizontal, vertical);
            }
        }
        return true;
    }

    fn ensureHistory(self: *App, bounds: Rect) void {
        if (self.dragging) return;
        if (self.history.stale) self.readWorkspace(null, true);
        const start = self.history.first(bounds);
        for (self.history.steps[start..][0..self.history.visible(bounds)]) |step| {
            if (self.history.preview(step.id) != null or api.pz_history_thumbnail(self.context, step.id) == 0) continue;
            var length: usize = 0;
            const rgba = api.pz_result(self.context, &length);
            if (length == 0 or length > 24 * 24 * 4 or length % (24 * 4) != 0) continue;
            const small: u32 = @intCast(length / (24 * 4));
            const preview = self.history.reserve(bounds);
            preview.* = .{ .id = step.id, .width = if (step.portrait) small else 24, .height = if (step.portrait) 24 else small };
            for (preview.pixels[0 .. length / 4], 0..) |*pixel, offset| {
                const checker: u32 = if ((offset % preview.width / 5 + offset / preview.width / 5) % 2 == 0) 0xe6e6e6 else 0xc0c0c0;
                pixel.* = overPixel(rgba[offset * 4 ..][0..4].*, checker);
            }
        }
    }

    pub fn draw(self: *App, canvas: anytype) void {
        canvas.fill(0, 0, canvas.width, canvas.height, self.extensions.theme.backdrop);
        self.drawDocument(canvas);
        self.drawToolbar(canvas);
        self.drawStatus(canvas);
        self.drawAnimationDock(canvas);
        if (!self.radial_open and self.dialog == .none) {
            if (self.boundsFor(.history)) |bounds| self.ensureHistory(bounds);
            for (panels) |panel| if (self.boundsFor(panel)) |bounds| self.drawRecallPanel(canvas, panel, bounds);
        }
        self.drawControlHint(canvas);
        if (self.radial_open) self.drawRadial(canvas);
        if (self.dialog != .none) self.drawDialog(canvas);
        if (self.dialog == .none and self.focused != null and self.focusTargets().current != null) if (self.focused) |control| {
            const bounds = control.bounds;
            canvas.fill(bounds.left, bounds.top, bounds.width, 2, self.extensions.theme.accent);
            canvas.fill(bounds.left, bounds.bottom() - 2, bounds.width, 2, self.extensions.theme.accent);
            canvas.fill(bounds.left, bounds.top, 2, bounds.height, self.extensions.theme.accent);
            canvas.fill(bounds.right() - 2, bounds.top, 2, bounds.height, self.extensions.theme.accent);
        };
    }

    fn canvasTop(self: *const App) i32 {
        return if (self.mode == .studio) 132 else 50;
    }

    fn statusTop(self: *const App) i32 {
        const detail: i32 = if (self.viewport_width < compact_status_width) status_detail_height else 0;
        return @max(0, self.viewport_height - status_info_height - detail);
    }

    fn canvasBottom(self: *const App) i32 {
        return @max(self.canvasTop(), self.statusTop() - self.dockHeight());
    }

    fn dockHeight(self: *const App) i32 {
        const available_height = self.statusTop() - self.canvasTop();
        const needed = if (self.panel == .none) 44 else self.panelHeight() + 12;
        if (self.timeline_open and available_height >= needed + dock_expanded_height) return dock_expanded_height;
        if (available_height >= needed + dock_row_height) return dock_row_height;
        if (available_height >= 44 + dock_handle_height) return dock_handle_height;
        return 0;
    }

    fn dockControls(self: *const App) Controls {
        var controls: Controls = .{};
        const width = self.viewport_width - 16;
        const top = self.canvasBottom();
        const height = self.dockHeight();
        if (height == 0) return controls;
        if (height == dock_handle_height) {
            const handle_width = @min(76, width);
            controls.add(.{ .left = @divTrunc(self.viewport_width - handle_width, 2), .top = top, .width = handle_width, .height = height }, .timeline, .timeline, .timeline);
            return controls;
        }
        const toggle_width = @min(144, @divTrunc(width, 2));
        controls.add(.{ .left = 8, .top = top + 5, .width = toggle_width, .height = dock_row_height - 10 }, .timeline, .timeline, .timeline);
        controls.add(.{ .left = 14 + toggle_width, .top = top + 5, .width = width - toggle_width - 6, .height = dock_row_height - 10 }, .{ .panel = .layers }, .panel_layers, .layers);
        if (height != dock_expanded_height) return controls;
        const entries = [_]struct { action: Action, label: Key, icon: icons.Icon }{
            .{ .action = .playback, .label = if (self.playback_at == null) .animation_play else .animation_stop, .icon = if (self.playback_at == null) .play else .pause },
            .{ .action = .onion, .label = .animation_onion, .icon = .onion },
            .{ .action = .new_frame, .label = .frame_new, .icon = .plus },
            .{ .action = .duplicate_frame, .label = .frame_duplicate, .icon = .duplicate },
            .{ .action = .delete_frame, .label = .frame_delete, .icon = .trash },
            .{ .action = .frame_duration, .label = .frame_duration, .icon = .duration },
            .{ .action = .export_gif, .label = .export_gif, .icon = .export_gif },
            .{ .action = .export_mp4, .label = .export_mp4, .icon = .export_mp4 },
        };
        const step = @divTrunc(width + 4, @as(i32, entries.len));
        for (entries, 0..) |entry, index| controls.add(.{ .left = 8 + @as(i32, @intCast(index)) * step, .top = top + dock_row_height, .width = step - 4, .height = 28 }, entry.action, entry.label, entry.icon);
        const visible: usize = @intCast(@max(1, @min(16, @divTrunc(width - 68, 30))));
        const first = @min(self.active_frame -| (visible / 2), self.frame_count -| visible);
        const strip_top = top + dock_row_height + 33;
        controls.add(.{ .left = 8, .top = strip_top, .width = 28, .height = 29 }, .{ .frame = self.active_frame -| 1 }, .frame_previous, .previous);
        for (first..@min(first + visible, self.frame_count), 0..) |frame, slot| {
            controls.add(.{ .left = 42 + 30 * @as(i32, @intCast(slot)), .top = strip_top, .width = 26, .height = 29 }, .{ .frame = frame }, null, .timeline);
        }
        controls.add(.{ .left = self.viewport_width - 36, .top = strip_top, .width = 28, .height = 29 }, .{ .frame = @min(self.frame_count - 1, self.active_frame + 1) }, .frame_next, .next);
        return controls;
    }

    fn drawAnimationDock(self: *const App, canvas: anytype) void {
        const theme = self.extensions.theme;
        const height = self.dockHeight();
        if (height == 0) return;
        const top = self.canvasBottom();
        canvas.fill(0, top, canvas.width, height, theme.rail);
        canvas.fill(0, top, canvas.width, 1, theme.divider);
        const controls = self.dockControls();
        for (controls.items()) |control| {
            if (control.action == .timeline and height != dock_expanded_height) {
                self.drawTimelineHandle(canvas, control, height == dock_handle_height);
                continue;
            }
            if (control.action != .panel) {
                self.drawControl(canvas, control);
                continue;
            }
            const bounds = control.bounds;
            const active = self.boundsFor(.layers) != null;
            const hovered = bounds.contains(self.pointer_x, self.pointer_y);
            const style = self.buttonStyle(bounds, .layer, true, active, hovered, if (active) theme.active else if (hovered) theme.hover else theme.surface, if (active) theme.active_outline else theme.outline, theme.text);
            ui.card(canvas, bounds, style.radius, style.surface, style.outline);
            const thumb: Rect = .{ .left = bounds.left + 5, .top = bounds.top + 2, .width = bounds.height - 4, .height = bounds.height - 4 };
            ui.card(canvas, thumb, 5, theme.backdrop, theme.outline);
            const active_row = &self.rows[self.active_row];
            active_row.draw(canvas, thumb);
            icons.draw(canvas, .settings, bounds.right() - 21, bounds.top + @divTrunc(bounds.height - 14, 2), 14, theme.accent);
            const label: Rect = .{ .left = thumb.right() + 4, .top = bounds.top, .width = bounds.right() - thumb.right() - 29, .height = bounds.height };
            ui.centerText(canvas, label, canvas.labelText(active_row.name[0..active_row.length], self.text(.layer)), style.foreground);
        }
    }

    fn drawTimelineHandle(self: *const App, canvas: anytype, control: Control, compact: bool) void {
        const bounds = control.bounds;
        const theme = self.extensions.theme;
        const hovered = !self.dragging and !self.radial_open and self.dialog == .none and bounds.contains(self.pointer_x, self.pointer_y);
        const style = self.controlStyle(control, false, hovered, if (hovered) theme.hover else theme.rail, theme.rail, if (hovered) theme.accent else theme.muted);
        const foreground = style.foreground;
        ui.card(canvas, bounds, style.radius, style.surface, style.outline);
        const center = bounds.left + @divTrunc(bounds.width, 2);
        const mark_width = @min(34, bounds.width);
        ui.rounded(canvas, .{ .left = center - @divTrunc(mark_width, 2), .top = bounds.top + 2, .width = mark_width, .height = 3 }, 2, if (hovered) theme.accent else theme.active_outline);
        const body: Rect = .{ .left = bounds.left, .top = bounds.top + 5, .width = bounds.width, .height = bounds.height - 5 };
        const label = if (compact) "" else canvas.labelText(self.text(.timeline), Catalog.english(.timeline));
        const content = controlContent(body, canvas.textWidth(label));
        icons.draw(canvas, .timeline, content.icon.left, content.icon.top, content.icon.width, foreground);
        if (content.label) canvas.text(content.icon.right() + 6, ui.textBaseline(canvas, body), label, foreground);
    }

    fn imageLeft(self: *const App) i32 {
        return @as(i32, self.insets.left) + @max(16, @divTrunc(self.viewport_width - self.insets.left - self.insets.right - @as(i32, @intCast(self.image_width)), 2));
    }

    fn imageTop(self: *const App) i32 {
        return self.canvasTop() + self.insets.top + @max(0, @divTrunc(self.canvasBottom() - self.canvasTop() - self.insets.top - self.insets.bottom - @as(i32, @intCast(self.image_height)), 2));
    }

    fn drawDocument(self: *const App, canvas: anytype) void {
        const theme = self.extensions.theme;
        const clip = self.documentClip();
        if (clip.width == 0 or clip.height == 0) return;
        ui.rounded(canvas, .{ .left = clip.left - 3, .top = clip.top - 2, .width = clip.width + 6, .height = clip.height + 8 }, 3, ui.color.shadow);
        canvas.fill(clip.left - 1, clip.top - 1, clip.width + 2, clip.height + 2, theme.outline);
        canvas.beginClip(clip.left, clip.top, clip.width, clip.height);
        if (self.image.len > 0) {
            const left: f64 = @floatFromInt(if (self.view) |region| region.left else 0);
            const top: f64 = @floatFromInt(if (self.view) |region| region.top else 0);
            canvas.image(self.imageLeft() + @as(i32, @intFromFloat(self.pan_x + left * self.zoom)), self.imageTop() + @as(i32, @intFromFloat(self.pan_y + top * self.zoom)), self.cache_width, self.cache_height, self.zoom * @as(f64, @floatFromInt(self.view_step)), self.image);
        }
        self.drawLiveOutline(canvas);
        self.drawBrushPreview(canvas);
        canvas.endClip();
    }

    pub fn panelButton(self: *const App, target: RecallPanel) !Rect {
        const controls = self.toolbar();
        for (controls.items()) |control| {
            if (control.action == .panel and control.action.panel == target) return control.bounds;
        }
        return error.MissingPanelButton;
    }

    fn toolbar(self: *const App) Controls {
        var controls: Controls = .{};
        const width = self.viewport_width;
        const compact = width < compact_toolbar_width;
        const padding: i32 = if (compact) 6 else 12;
        const gap: i32 = if (compact) 3 else 6;
        const size_width: i32 = if (compact) 0 else brush_size_width;
        const item = @max(0, @min(132, @divTrunc(width - padding * 2 - gap * (if (size_width > 0) @as(i32, 7) else 6) - size_width, 7)));
        var left = padding;
        for ([_]RecallPanel{ .document, .layers, .tools, .colors, .history, .none }, 0..) |panel, index| {
            if (index == 3 and size_width > 0) {
                controls.addBrushSize(left, 9);
                left += size_width + gap;
            }
            if (index == 4) {
                left = width - padding - item * 3 - gap * 2;
                controls.add(.{ .left = left, .top = 9, .width = item, .height = toolbar_control_height }, .market, .market_title, .market);
                left += item + gap;
            }
            const bounds: Rect = .{ .left = left, .top = 9, .width = item, .height = toolbar_control_height };
            if (panel == .none) {
                const studio = self.mode == .studio;
                controls.add(bounds, .mode, if (studio) .hud_immersive else .hud_studio, if (studio) .immersive else .studio);
            } else {
                controls.add(bounds, .{ .panel = panel }, panelTitle(panel), switch (panel) {
                    .tools => .tools,
                    .layers => .layers,
                    .history => .history,
                    .document => .document,
                    .colors => .colors,
                    .none => unreachable,
                });
            }
            left += item + gap;
        }
        if (self.mode == .studio) {
            const action_width = @max(0, @min(132, @divTrunc(width - 2 * padding, @as(i32, studio_actions.len))));
            const inline_palette_width: i32 = if (width >= 850) 270 else 0;
            const tool_width = @max(0, @min(132, @divTrunc(width - 2 * padding - inline_palette_width, @as(i32, tool_entries.len))));
            for (studio_actions, 0..) |entry, index| controls.add(.{ .left = padding + @as(i32, @intCast(index)) * action_width, .top = 50, .width = action_width - gap, .height = toolbar_control_height }, entry.action, entry.label, entry.icon);
            for (tool_entries, 0..) |entry, index| controls.add(.{ .left = padding + @as(i32, @intCast(index)) * tool_width, .top = 90, .width = tool_width - gap, .height = 27 }, .{ .tool = entry.tool }, entry.label, entry.icon);
            if (inline_palette_width != 0) for (palette, 0..) |_, index| {
                controls.add(.{ .left = width - padding - inline_palette_width + @as(i32, @intCast(index)) * 27, .top = 92, .width = 22, .height = 22 }, .{ .swatch = index }, null, .check);
            };
        }
        return controls;
    }

    fn drawToolbar(self: *const App, canvas: anytype) void {
        const theme = self.extensions.theme;
        const height = @min(self.canvasTop() - 6, self.statusTop());
        if (height <= 0) return;
        canvas.beginClip(0, 0, canvas.width, height);
        defer canvas.endClip();
        canvas.fill(0, 0, canvas.width, height, theme.rail);
        canvas.fill(0, height - 1, canvas.width, 1, theme.divider);
        if (self.mode == .studio) {
            canvas.fill(12, 43, canvas.width - 24, 1, theme.divider);
            canvas.fill(12, 83, canvas.width - 24, 1, theme.divider);
        }
        const controls = self.toolbar();
        for (controls.items()) |control| self.drawControl(canvas, control);
    }

    fn drawStatus(self: *const App, canvas: anytype) void {
        const theme = self.extensions.theme;
        const top = self.statusTop();
        const info_top = @max(top, canvas.height - status_info_height);
        const info_height = canvas.height - info_top;
        const baseline = ui.textBaseline(canvas, .{ .top = info_top, .height = info_height });
        canvas.fill(0, top, canvas.width, canvas.height - top, theme.rail);
        canvas.fill(0, top, canvas.width, 1, theme.divider);
        if (info_height < 20) return;
        var buffer: [128]u8 = undefined;
        const zoom = std.fmt.bufPrint(&buffer, "{d:.0}%", .{self.zoom * 100}) catch "";
        const zoom_left = canvas.width - 12 - canvas.textWidth(zoom);
        if (zoom_left >= 12) canvas.text(zoom_left, baseline, zoom, theme.accent);
        const show_unsaved = self.dirty and zoom_left >= 56;
        if (show_unsaved) icons.draw(canvas, .unsaved, 12, info_top + @divTrunc(info_height - 14, 2), 14, theme.accent);
        const summary_left: i32 = if (show_unsaved) 32 else 12;
        const summary_width = zoom_left - summary_left - 12;
        const full_summary = std.fmt.bufPrint(&buffer, "{d} x {d}   /   {s} {d}/{d}", .{ self.image_width, self.image_height, canvas.labelText(self.text(.layer), Catalog.english(.layer)), self.layer_position + 1, self.layer_count }) catch "";
        var compact_buffer: [96]u8 = undefined;
        const summary = if (canvas.textWidth(full_summary) <= summary_width) full_summary else std.fmt.bufPrint(&compact_buffer, "{d} x {d}  /  {d}/{d}", .{ self.image_width, self.image_height, self.layer_position + 1, self.layer_count }) catch "";
        ui.fitted(canvas, summary_left, baseline, summary_width, summary, theme.muted);
        const detail = if (self.status_key) |message| canvas.labelText(self.text(message), Catalog.english(message)) else self.status[0..self.status_len];
        if (info_top > top) {
            ui.centerWrapped(canvas, .{ .left = 12, .top = top, .width = canvas.width - 24, .height = info_top - top }, status_line_height, detail, theme.muted);
            return;
        }
        const detail_left = summary_left + 24 + @min(canvas.textWidth(summary), @max(0, summary_width));
        const detail_width = zoom_left - detail_left - 16;
        ui.fitted(canvas, detail_left, baseline, detail_width, detail, theme.muted);
    }

    fn hintBounds(self: *const App, anchor: Rect, width: i32, from_panel: bool) ?Rect {
        const panel = self.panelBounds();
        const has_panel = self.panel != .none and panel.height >= 40 and panel.width >= 74;
        const preferred = std.math.clamp(anchor.left + @divTrunc(anchor.width - width, 2), 6, self.viewport_width - width - 6);
        const canvas_top = self.canvasTop();
        const status_top = self.canvasBottom();
        const card_height = 22;
        const candidates = [_]Rect{
            .{ .left = preferred, .top = if (from_panel) panel.bottom() + 5 else canvas_top, .width = width, .height = card_height },
            .{ .left = panel.right() + 6, .top = @max(canvas_top, anchor.top), .width = width, .height = card_height },
            .{ .left = panel.left - width - 6, .top = @max(canvas_top, anchor.top), .width = width, .height = card_height },
            .{ .left = preferred, .top = panel.bottom() + 5, .width = width, .height = card_height },
            .{ .left = preferred, .top = panel.top - card_height - 5, .width = width, .height = card_height },
        };
        outer: for (candidates) |bounds| {
            if (bounds.left < 6 or bounds.right() > self.viewport_width - 6 or bounds.top < canvas_top or bounds.bottom() >= status_top) continue;
            for (panels) |other| if (self.boundsFor(other)) |box| {
                if (bounds.overlaps(box)) continue :outer;
            };
            if (!has_panel or !bounds.overlaps(panel)) return bounds;
        }
        if (self.viewport_width < compact_status_width) return .{ .left = preferred, .top = self.statusTop() + 5, .width = width, .height = card_height };
        return null;
    }

    fn drawControlHint(self: *const App, canvas: anytype) void {
        const theme = self.extensions.theme;
        if (self.dragging or self.panning or self.radial_open or self.dialog != .none or canvas.width < 40) return;
        const hovered = self.panelAt(self.pointer_x, self.pointer_y);
        const from_panel = hovered != .none;
        const controls = if (from_panel) self.controlsFor(hovered, self.boundsFor(hovered).?) else if (self.pointer_y >= self.canvasBottom()) self.dockControls() else self.toolbar();
        for (controls.items()) |control| {
            if (!control.bounds.contains(self.pointer_x, self.pointer_y)) continue;
            const message: Key = switch (control.action) {
                .pin => if (self.isPinned(hovered)) .panel_unpin else .panel_pin,
                .dismiss => .panel_close,
                .smaller => .hud_size_down,
                .larger => .hud_size_up,
                .cycle_path => path_modes[@backingInt(self.path_mode)].hint,
                .pen => .brush_case,
                else => control.label orelse return,
            };
            const label = if (control.action == .pen) self.penLabel(canvas, control.action.pen) else canvas.labelText(self.text(message), Catalog.english(message));
            const compact_timeline = control.action == .timeline and self.dockHeight() == dock_handle_height;
            if (!compact_timeline and control.action != .cycle_path and control.label != null and controlContent(control.bounds, canvas.textWidth(label)).label) return;
            const width = @min(canvas.width - 30, canvas.textWidth(label)) + 18;
            const bounds = self.hintBounds(control.bounds, width, from_panel) orelse return;
            if (bounds.top >= self.statusTop()) canvas.fill(0, self.statusTop() + 1, canvas.width, status_detail_height - 1, theme.rail);
            ui.card(canvas, bounds, 6, theme.rail, theme.outline);
            ui.centerText(canvas, .{ .left = bounds.left + 9, .top = bounds.top, .width = width - 18, .height = bounds.height }, label, theme.text);
            return;
        }
    }

    const LiveOutline = struct {
        start_x: i32,
        start_y: i32,
        end_x: i32,
        end_y: i32,
        left: i32,
        top: i32,
        width: i32,
        height: i32,
    };

    fn liveOutline(self: *const App) ?LiveOutline {
        if (!self.dragging or self.tool.freehand()) return null;
        const canvas_left: f64 = @floatFromInt(self.imageLeft());
        const canvas_top = self.imageTop();
        const start_x: i32 = @intFromFloat(canvas_left + self.pan_x + @as(f64, @floatFromInt(self.start_x)) * self.zoom);
        const start_y: i32 = @intFromFloat(@as(f64, @floatFromInt(canvas_top)) + self.pan_y + @as(f64, @floatFromInt(self.start_y)) * self.zoom);
        const end_x: i32 = @intFromFloat(canvas_left + self.pan_x + @as(f64, @floatFromInt(self.last_x)) * self.zoom);
        const end_y: i32 = @intFromFloat(@as(f64, @floatFromInt(canvas_top)) + self.pan_y + @as(f64, @floatFromInt(self.last_y)) * self.zoom);
        return .{
            .start_x = start_x,
            .start_y = start_y,
            .end_x = end_x,
            .end_y = end_y,
            .left = @min(start_x, end_x),
            .top = @min(start_y, end_y),
            .width = @intCast(@max(1, @abs(end_x - start_x) + 1)),
            .height = @intCast(@max(1, @abs(end_y - start_y) + 1)),
        };
    }

    fn drawLiveOutline(self: *const App, canvas: anytype) void {
        const outline = self.liveOutline() orelse return;
        switch (self.tool) {
            .line => canvas.line(outline.start_x, outline.start_y, outline.end_x, outline.end_y, 0x40d0ff),
            .ellipse => canvas.ellipse(outline.left, outline.top, outline.width, outline.height, 0x40d0ff),
            .rectangle => {
                canvas.fill(outline.left, outline.top, outline.width, 1, 0x40d0ff);
                canvas.fill(outline.left, outline.top + outline.height - 1, outline.width, 1, 0x40d0ff);
                canvas.fill(outline.left, outline.top, 1, outline.height, 0x40d0ff);
                canvas.fill(outline.left + outline.width - 1, outline.top, 1, outline.height, 0x40d0ff);
            },
            else => {},
        }
    }

    const BrushPreview = struct {
        left: i32,
        top: i32,
        width: i32,
        height: i32,
    };

    fn documentClip(self: *const App) Rect {
        const image_left = self.imageLeft() + @as(i32, @intFromFloat(self.pan_x));
        const image_top = self.imageTop() + @as(i32, @intFromFloat(self.pan_y));
        const image_right = image_left + @as(i32, @intFromFloat(@as(f64, @floatFromInt(self.image_width)) * self.zoom));
        const image_bottom = image_top + @as(i32, @intFromFloat(@as(f64, @floatFromInt(self.image_height)) * self.zoom));
        const left = @max(self.insets.left, image_left);
        const top = @max(self.canvasTop() + self.insets.top, image_top);
        const right = @min(self.viewport_width - self.insets.right, image_right);
        const bottom = @min(self.canvasBottom() - self.insets.bottom, image_bottom);
        return .{ .left = left, .top = top, .width = @max(0, right - left), .height = @max(0, bottom - top) };
    }

    fn brushPreview(self: *const App) ?BrushPreview {
        if (self.panning or !self.tool.freehand()) return null;
        if (!self.documentClip().contains(self.pointer_x, self.pointer_y) or self.radial_open or self.dialog != .none) return null;
        if (!self.dragging and self.panelContains(self.pointer_x, self.pointer_y)) return null;
        const diameter = @max(1, @as(i32, @intFromFloat(@round(self.toolDiameter() * self.zoom))));
        const height = if (self.tool == .brush and self.preset == .flat) @max(1, @divTrunc(2 * diameter, 5)) else diameter;
        return .{
            .left = self.pointer_x - @divTrunc(diameter, 2),
            .top = self.pointer_y - @divTrunc(height, 2),
            .width = diameter,
            .height = height,
        };
    }

    fn drawBrushPreview(self: *const App, canvas: anytype) void {
        const preview = self.brushPreview() orelse return;
        if (preview.width <= 2 or preview.height <= 2) {
            if (!self.dragging) canvas.fill(preview.left, preview.top, preview.width, preview.height, 0x40d0ff);
            return;
        }
        canvas.ellipse(preview.left, preview.top, preview.width, preview.height, 0xffffff);
        canvas.ellipse(preview.left + 1, preview.top + 1, preview.width - 2, preview.height - 2, 0x40d0ff);
    }

    fn dialogHasPath(self: *const App) bool {
        return switch (self.dialog) {
            .open, .save, .export_gif, .export_mp4, .frame_duration, .import_brushes, .import_palette, .export_palette, .import_settings, .export_settings, .unlock, .encrypt => true,
            else => false,
        };
    }

    fn dialogMessage(self: *const App) Key {
        return switch (self.dialog) {
            .recovery => .recovery_prompt,
            .open => .dialog_open,
            .save => if (self.save_as) .action_save_as else .save_project,
            .export_gif => .dialog_export_gif,
            .export_mp4 => .dialog_export_mp4,
            .frame_duration => .dialog_frame_duration,
            .import_palette => .import_palette,
            .import_brushes => .import_brushes,
            .export_palette => .export_palette,
            .import_settings => .import_settings,
            .export_settings => .export_settings,
            .unlock, .encrypt => .backup_password,
            else => .dialog_discard,
        };
    }

    const DialogLayout = struct {
        bounds: Rect,
        message: Rect,
        field: Rect,
        failure: Rect,
        cancel: Rect,
        accept: Rect,

        fn options(self: DialogLayout) [4]Rect {
            const left = self.field.left;
            const top = self.field.bottom() + 5;
            const half = @divTrunc(self.field.width - 4, 2);
            const middle = left + half + 4;
            return .{
                .{ .left = left, .top = top, .width = half, .height = 34 },
                .{ .left = middle, .top = top, .width = half, .height = 34 },
                .{ .left = left, .top = top + 38, .width = half, .height = 34 },
                .{ .left = middle, .top = top + 38, .width = half, .height = 34 },
            };
        }

        fn formatMenu(self: DialogLayout) Rect {
            const rows = (std.enums.values(SaveFormat).len + 2) / 3;
            const height: i32 = @intCast(rows * 26 + 6);
            const trigger = self.options()[2];
            return .{ .left = self.field.left, .top = if (trigger.top > height + 4) trigger.top - height - 4 else trigger.bottom() + 4, .width = self.field.width, .height = @intCast(height) };
        }

        fn formatItem(self: DialogLayout, format: SaveFormat) Rect {
            const menu = self.formatMenu();
            const width = @divTrunc(menu.width - 6, 3);
            const index: i32 = @backingInt(format);
            return .{ .left = menu.left + 4 + @mod(index, 3) * width, .top = menu.top + 4 + @divTrunc(index, 3) * 26, .width = width - 2, .height = 24 };
        }
    };

    fn dialogLayout(self: *const App, canvas: anytype, message: []const u8) DialogLayout {
        const width = @max(0, @min(500, canvas.width - 24));
        const text_width = @max(0, width - 32);
        const options = self.dialog == .save and self.save_as;
        const path_height: i32 = if (options) 113 else if (self.dialogHasPath()) 36 else 0;
        const failure_height: i32 = if (self.dialogHasPath()) 2 * status_line_height else 0;
        const chrome_height = 74;
        const canvas_top = if (options) @min(self.canvasTop(), self.statusTop() - 268) else self.canvasTop();
        const canvas_height = self.statusTop() - canvas_top - 5;
        const max_lines = @max(0, @divTrunc(canvas_height - chrome_height - path_height - failure_height, dialog_line_height));
        var remaining = message;
        var lines: i32 = 0;
        while (lines < max_lines and remaining.len != 0) : (lines += 1) _ = ui.wrapLine(canvas, text_width, &remaining);
        const message_height = lines * dialog_line_height;
        const height = chrome_height + message_height + path_height + failure_height;
        const top = canvas_top + @max(0, @divTrunc(canvas_height - height, 2));
        const bounds: Rect = .{ .left = @divTrunc(canvas.width - width, 2), .top = top, .width = width, .height = height };
        const content_left = bounds.left + 16;
        const field_top = bounds.top + 27 + message_height;
        const buttons_top = bounds.bottom() - 8 - dialog_button_height;
        const button_width: i32 = @min(140, @divTrunc(@max(0, text_width - 8), 2));
        return .{
            .bounds = bounds,
            .message = .{ .left = content_left, .top = bounds.top + 25, .width = text_width, .height = message_height },
            .field = .{ .left = content_left, .top = field_top, .width = text_width, .height = if (path_height != 0) 32 else 0 },
            .failure = .{ .left = content_left, .top = field_top + path_height, .width = text_width, .height = failure_height },
            .cancel = .{ .left = bounds.right() - 24 - button_width * 2, .top = buttons_top, .width = button_width, .height = dialog_button_height },
            .accept = .{ .left = bounds.right() - 16 - button_width, .top = buttons_top, .width = button_width, .height = dialog_button_height },
        };
    }

    fn dialogVisible(self: *const App, layout: DialogLayout) bool {
        return layout.bounds.width >= 70 and layout.bounds.bottom() + 5 <= self.statusTop();
    }

    fn drawDialog(self: *const App, canvas: anytype) void {
        if (self.dialog == .market) return self.market.draw(self, canvas);
        const theme = self.extensions.theme;
        const message = self.dialogMessage();
        const instructions = canvas.labelText(self.text(message), Catalog.english(message));
        const layout = self.dialogLayout(canvas, instructions);
        const bounds = layout.bounds;
        if (!self.dialogVisible(layout)) return;
        ui.rounded(canvas, bounds.shift(0, 5), 13, ui.color.shadow);
        ui.card(canvas, bounds, 13, theme.surface, theme.outline);
        const opening = self.dialog == .open or self.dialog == .import_brushes or self.dialog == .import_palette or self.dialog == .import_settings;
        icons.draw(canvas, if (!self.dialogHasPath()) .warning else if (opening) .open else .save, bounds.left + @divTrunc(bounds.width - 18, 2), bounds.top + 6, 18, theme.accent);
        ui.centerWrapped(canvas, layout.message, dialog_line_height, instructions, theme.text);
        if (self.dialogHasPath()) {
            const field = layout.field;
            ui.card(canvas, field, 8, theme.backdrop, theme.active_outline);
            const text_bounds = field.inset(8);
            const mask: [128]u8 = @splat('*');
            const visible = ui.trailingText(canvas, text_bounds.width - 3, if (self.passwordField()) mask[0..self.password_len] else self.path.items);
            const baseline = ui.textBaseline(canvas, text_bounds);
            canvas.text(text_bounds.left, baseline, visible, theme.text);
            canvas.fill(text_bounds.left + canvas.textWidth(visible) + 1, baseline - 11, 1, 13, theme.accent);
        }
        if (self.dialog_error) |failure| ui.centerWrapped(canvas, layout.failure, status_line_height, canvas.labelText(self.text(failure), Catalog.english(failure)), theme.warning);
        if (self.dialog == .save and self.save_as) {
            const format = self.pathFormat(self.path.items);
            const labels = [_]?Key{ .save_canvas, .save_layer, null, if (format == self.preferredFormat()) .format_default else .set_default };
            for (layout.options(), labels, 0..) |area, label, index| {
                const active = (index == 0 and !self.layer_only) or (index == 1 and self.layer_only) or (index == 2 and self.format_menu) or (index == 3 and format == self.preferredFormat());
                const hovered = area.contains(self.pointer_x, self.pointer_y);
                const style = self.buttonStyle(area, .button, true, active, hovered, if (active) theme.active else if (hovered) theme.hover else theme.rail, if (active) theme.active_outline else theme.outline, if (active) theme.accent else theme.text);
                const ink = style.foreground;
                ui.card(canvas, area, style.radius, style.surface, style.outline);
                if (label) |key_id| {
                    ui.centerWrapped(canvas, area, status_line_height, canvas.labelText(self.text(key_id), Catalog.english(key_id)), ink);
                } else {
                    ui.centerText(canvas, .{ .left = area.left, .top = area.top, .width = area.width - 18, .height = area.height }, if (format) |chosen| self.formatName(chosen) else "?", ink);
                    for (0..4) |line| {
                        const offset: i32 = @intCast(line);
                        canvas.fill(area.right() - 17 + offset, area.top + 15 + offset, 8 - offset * 2, 1, ink);
                    }
                }
            }
        }
        const buttons = [_]struct { bounds: Rect, label: Key, primary: bool }{
            .{ .bounds = layout.cancel, .label = .dialog_cancel, .primary = false },
            .{ .bounds = layout.accept, .label = switch (self.dialog) {
                .open => .action_open,
                .save => .action_save,
                .export_gif => .export_gif,
                .export_mp4 => .export_mp4,
                .frame_duration, .import_brushes, .import_palette, .export_palette, .import_settings, .export_settings, .unlock, .encrypt => .dialog_confirm,
                else => .dialog_abandon,
            }, .primary = true },
        };
        for (buttons) |button| {
            const hovered = button.bounds.contains(self.pointer_x, self.pointer_y);
            const style = self.buttonStyle(button.bounds, .button, true, button.primary, hovered, if (hovered) theme.hover else if (button.primary) theme.active else theme.rail, if (hovered) theme.muted else if (button.primary) theme.active_outline else theme.outline, if (button.primary) theme.accent else theme.text);
            ui.card(canvas, button.bounds, style.radius, style.surface, style.outline);
            const label: Rect = .{ .left = button.bounds.left + 5, .top = button.bounds.top, .width = button.bounds.width - 10, .height = button.bounds.height };
            ui.centerWrapped(canvas, label, status_line_height, canvas.labelText(self.text(button.label), Catalog.english(button.label)), style.foreground);
        }
        if (self.format_menu) {
            ui.card(canvas, layout.formatMenu(), 5, theme.surface, theme.active_outline);
            for (std.enums.values(SaveFormat)) |format| {
                if (format == .plugin and self.extensions.image_format == null) continue;
                const item = layout.formatItem(format);
                const active = self.pathFormat(self.path.items) == format;
                const hovered = item.contains(self.pointer_x, self.pointer_y);
                ui.rounded(canvas, item, 3, if (hovered) theme.hover else if (active) theme.active else theme.rail);
                ui.centerText(canvas, item, self.formatName(format), if (active) theme.accent else theme.text);
            }
        }
    }

    fn panelTitle(panel: RecallPanel) Key {
        return switch (panel) {
            .layers => .panel_layers,
            .history => .panel_history,
            .tools => .panel_tools,
            .document => .panel_document,
            .colors => .panel_colors,
            .none => unreachable,
        };
    }

    fn panelControls(self: *const App, bounds: Rect) Controls {
        return self.controlsFor(self.panel, bounds);
    }

    fn controlsFor(self: *const App, panel: RecallPanel, bounds: Rect) Controls {
        var controls: Controls = .{};
        if (bounds.width < 74 or bounds.height < 40 or panel == .none) return controls;
        controls.add(.{ .left = bounds.right() - 70, .top = bounds.top + 8, .width = 29, .height = 28 }, .pin, null, if (self.isPinned(panel)) .unpin else .pin);
        controls.add(.{ .left = bounds.right() - 36, .top = bounds.top + 8, .width = 28, .height = 28 }, .dismiss, null, .close);
        const body_top: i32 = switch (panel) {
            .tools => tool_header_height,
            .document => 46,
            .layers => 44,
            else => 49,
        };
        const body_padding: i32 = if (panel == .tools or panel == .document or panel == .layers) 6 else 12;
        const body: Rect = .{ .left = bounds.left + 12, .top = bounds.top + body_top, .width = bounds.width - 24, .height = @max(0, bounds.height - body_top - body_padding) };
        switch (panel) {
            .layers => {
                if (self.layer_count > page_size) {
                    controls.add(.{ .left = bounds.left + 8, .top = bounds.top + 8, .width = 26, .height = 28 }, .{ .layer_page = false }, .layers_previous_page, .previous);
                    controls.add(.{ .left = bounds.right() - 135, .top = bounds.top + 8, .width = 26, .height = 28 }, .{ .layer_page = true }, .layers_next_page, .next);
                }
                controls.add(.{ .left = bounds.right() - 104, .top = bounds.top + 8, .width = 29, .height = 28 }, .delete_layer, .layer_delete, .trash);
                const entries = [_]struct { action: Action, label: Key, icon: icons.Icon }{
                    .{ .action = .previous_layer, .label = .action_previous_layer, .icon = .previous },
                    .{ .action = .next_layer, .label = .action_next_layer, .icon = .next },
                    .{ .action = .add_layer, .label = .action_add_layer, .icon = .add_layer },
                    .{ .action = .duplicate_layer, .label = .layer_duplicate, .icon = .duplicate },
                    .{ .action = .layer_visibility, .label = if (self.layer_visible) .layer_hide else .layer_show, .icon = if (self.layer_visible) .eye else .eye_off },
                    .{ .action = .merge_down, .label = .layer_merge_down, .icon = .merge_down },
                    .{ .action = .merge_up, .label = .layer_merge_up, .icon = .merge_up },
                    .{ .action = .split_layer, .label = .layer_split, .icon = .split },
                };
                const step = @divTrunc(body.width + 3, @as(i32, entries.len));
                for (entries, 0..) |entry, index| {
                    if (body.height >= 24) controls.add(.{ .left = body.left + @as(i32, @intCast(index)) * step, .top = body.top, .width = step - 3, .height = 24 }, entry.action, entry.label, entry.icon);
                }
                if (body.height >= 51) {
                    controls.add(.{ .left = body.left, .top = body.top + 27, .width = 27, .height = 24 }, .blend_previous, .blend_previous, .previous);
                    controls.add(.{ .left = body.right() - 27, .top = body.top + 27, .width = 27, .height = 24 }, .blend_next, .blend_next, .next);
                }
                const count = @min(page_size, self.layer_count - self.layer_page * page_size);
                const batch_entries = [_]struct { action: Action, label: Key, icon: icons.Icon }{
                    .{ .action = .layer_lock, .label = .layer_lock, .icon = .pin },
                    .{ .action = .layer_group, .label = .layer_group, .icon = .add_layer },
                    .{ .action = .layer_ungroup, .label = .layer_ungroup, .icon = .split },
                    .{ .action = .layer_clip, .label = .layer_clip, .icon = .eye },
                };
                const batch_width = @divTrunc(body.width + 3, 4);
                for (batch_entries, 0..) |entry, index| controls.add(.{ .left = body.left + @as(i32, @intCast(index)) * batch_width, .top = body.top + 54, .width = batch_width - 3, .height = 24 }, entry.action, entry.label, entry.icon);
                if (count > 0 and body.height >= 102) {
                    const columns: i32 = if (body.height - 81 < 44 * @as(i32, count) and count > 2) 2 else 1;
                    const row_count = @divTrunc(@as(i32, @intCast(count)) + columns - 1, columns);
                    const pitch = @min(72, @divTrunc(body.height - 81, row_count));
                    const cell = @divTrunc(body.width + 4, columns);
                    for (0..count) |slot| {
                        const cell_index: i32 = @intCast(slot);
                        controls.add(.{ .left = body.left + @mod(cell_index, columns) * cell, .top = body.top + 81 + @divTrunc(cell_index, columns) * pitch, .width = cell - 4, .height = pitch - 2 }, .{ .layer_row = slot }, null, .eye);
                    }
                }
            },
            .history => {
                const half = @divTrunc(body.width - 4, 2);
                for (studio_actions[4..6], 0..) |entry, index| {
                    controls.add(.{ .left = body.left + @as(i32, @intCast(index)) * (half + 4), .top = body.top, .width = half, .height = 26 }, entry.action, entry.label, entry.icon);
                }
                const area = History.list(bounds);
                const start = self.history.first(bounds);
                for (0..self.history.visible(bounds)) |index| {
                    controls.add(.{ .left = area.left, .top = area.top + @as(i32, @intCast(index)) * History.pitch, .width = area.width - 5, .height = 30 }, .{ .history_row = start + index }, null, .history);
                }
            },
            .document => {
                controls.add(.{ .left = bounds.right() - 138, .top = bounds.top + 8, .width = 29, .height = 28 }, .{ .backup = .import_settings }, .import_settings, .open);
                controls.add(.{ .left = bounds.right() - 104, .top = bounds.top + 8, .width = 29, .height = 28 }, .{ .backup = .export_settings }, .export_settings, .save);
                const actions = studio_actions[0..4];
                const row_step = 32;
                for (actions, 0..) |entry, index| {
                    const row = @as(i32, @intCast(index)) * row_step;
                    if (index >= 2) {
                        const half = @divTrunc(body.width - 4, 2);
                        controls.add(.{ .left = body.left + (if (index == 2) @as(i32, 0) else half + 4), .top = body.top + 2 * row_step, .width = half, .height = 28 }, entry.action, entry.label, entry.icon);
                    } else if (row + 28 <= body.height) controls.add(.{ .left = body.left, .top = body.top + row, .width = body.width, .height = 28 }, entry.action, entry.label, entry.icon);
                }
            },
            .tools => {
                controls.add(.{ .left = bounds.left + 8, .top = bounds.top + 8, .width = 28, .height = 28 }, .tool_options, .tool_options, .settings);
                if (self.tool_options) {
                    if (self.extensions.command != null) {
                        controls.add(.{ .left = bounds.right() - 102, .top = bounds.top + 8, .width = 28, .height = 28 }, .plugin_options, .plugin_command, .market);
                        if (self.plugin_options) {
                            controls.add(.{ .left = body.left, .top = body.top + 32, .width = 30, .height = 25 }, .{ .plugin_step = false }, null, .previous);
                            controls.add(.{ .left = body.right() - 30, .top = body.top + 32, .width = 30, .height = 25 }, .{ .plugin_step = true }, null, .next);
                            controls.add(.{ .left = body.left, .top = body.top + 65, .width = body.width, .height = 26 }, .plugin_execute, .dialog_confirm, .settings);
                            return controls;
                        }
                    }
                    for (std.enums.values(Parameter), 0..) |kind, index| {
                        const top = body.top + @as(i32, @intCast(index)) * 23;
                        if (top + 21 > body.bottom()) break;
                        controls.add(.{ .left = body.left, .top = top, .width = 25, .height = 21 }, .{ .parameter = .{ .kind = kind, .increase = false } }, null, .previous);
                        controls.add(.{ .left = body.left + 29, .top = top, .width = body.width - 29, .height = 21 }, .{ .parameter = .{ .kind = kind, .increase = true } }, null, .next);
                    }
                    if (body.height >= 140) controls.add(.{ .left = body.left, .top = body.top + 116, .width = body.width, .height = 22 }, .bind_key, .bind_key, .settings);
                    if (body.height >= 164) controls.add(.{ .left = body.left, .top = body.top + 140, .width = body.width, .height = 22 }, .tablet_mapping, switch (self.tablet_button) {
                        .secondary => .tablet_secondary,
                        .eraser => .tablet_eraser,
                        .undo => .tablet_undo,
                    }, .settings);
                    return controls;
                }
                const cell_width = @divTrunc(body.width + 4, tool_columns);
                for (tool_entries, 0..) |entry, index| {
                    const row = @as(i32, @intCast(index / tool_columns)) * tool_row_step;
                    const column = @as(i32, @intCast(index % tool_columns)) * cell_width;
                    if (row + 22 <= body.height) controls.add(.{ .left = body.left + column, .top = body.top + row, .width = cell_width - 4, .height = 22 }, .{ .tool = entry.tool }, entry.label, entry.icon);
                }
                if (body.height >= tool_grid_height - 2) {
                    const top = body.top + tool_grid_height - tool_row_step;
                    controls.add(.{ .left = body.left + (tool_columns - 2) * cell_width, .top = top, .width = cell_width - 4, .height = 22 }, .auto_light, .action_auto_light, .auto_light);
                    controls.add(.{ .left = body.left + (tool_columns - 1) * cell_width, .top = top, .width = cell_width - 4, .height = 22 }, .deselect, .action_deselect, .deselect);
                }
                if (body.width >= brush_size_width and body.height >= tool_grid_height + 30) {
                    controls.addBrushSize(body.left, body.top + tool_grid_height);
                    if (self.tool == .brush or self.tool == .tone) {
                        const mode = path_modes[@backingInt(self.path_mode)];
                        controls.add(.{ .left = body.left + brush_size_width + 4, .top = body.top + tool_grid_height, .width = body.width - brush_size_width - 4, .height = 28 }, .cycle_path, mode.label, mode.icon);
                    }
                }
                if (self.tool == .brush and body.height >= tool_grid_height + 56) {
                    controls.add(.{ .left = bounds.right() - 166, .top = bounds.top + 8, .width = 28, .height = 28 }, .pen_previous, .brush_previous, .previous);
                    controls.add(.{ .left = bounds.right() - 134, .top = bounds.top + 8, .width = 28, .height = 28 }, .pen_next, .brush_next, .next);
                    controls.add(.{ .left = bounds.right() - 102, .top = bounds.top + 8, .width = 28, .height = 28 }, .{ .backup = .import_brushes }, .import_brushes, .open);
                    const step = @divTrunc(body.width + 4, @as(i32, presets.len));
                    const top = body.top + tool_grid_height + 32;
                    for (presets, 0..) |entry, index| {
                        const cell: Rect = .{ .left = body.left + @as(i32, @intCast(index)) * step, .top = top, .width = step - 4, .height = body.bottom() - top };
                        if (self.pen_page == 0) {
                            controls.add(cell, .{ .preset = entry.preset }, entry.label, entry.icon);
                        } else {
                            const number = (self.pen_page - 1) * 3 + index;
                            if (number < self.penCount()) controls.add(cell, .{ .pen = number }, null, .brush);
                        }
                    }
                }
            },
            .colors => if (PaletteLayout.init(bounds)) |layout| {
                const slot_width = @divTrunc(bounds.width - 178, 2);
                controls.add(.{ .left = bounds.left + 8, .top = bounds.top + 8, .width = slot_width - 4, .height = 28 }, .{ .edit_right = false }, .color_left, .colors);
                controls.add(.{ .left = bounds.left + 8 + slot_width, .top = bounds.top + 8, .width = slot_width - 4, .height = 28 }, .{ .edit_right = true }, .color_right, .colors);
                const actions = [_]Action{ .add_color, .remove_color, .{ .backup = .import_palette }, .{ .backup = .export_palette } };
                const labels = [_]Key{ .add_color, .remove_color, .import_palette, .export_palette };
                const symbols = [_]icons.Icon{ .plus, .trash, .open, .save };
                for (actions, labels, symbols, 0..) |action, label, symbol, column| controls.add(.{ .left = bounds.right() - 170 + @as(i32, @intCast(column)) * 25, .top = bounds.top + 8, .width = 22, .height = 28 }, action, label, symbol);
                const first = @min(self.favorite_row, layout.maxRow(self.favorites.len)) * favorite_columns;
                const step = @divTrunc(layout.grid.width - 3, favorite_columns);
                for (0..@min(self.favorites.len -| first, layout.rows() * favorite_columns)) |slot| {
                    const column: i32 = @intCast(slot % favorite_columns);
                    const row: i32 = @intCast(slot / favorite_columns);
                    controls.add(.{ .left = layout.grid.left + column * step, .top = layout.grid.top + row * favorite_pitch, .width = step - 3, .height = 17 }, .{ .swatch = palette.len + first + slot }, .favorites, .check);
                }
                const tab_width = @divTrunc(layout.tabs.width + 3, @as(i32, if (layout.compact) 3 else 2));
                for ([_]?picker.Mode{ .rgb, .hsv, null }, 0..) |mode, index| {
                    if (mode == null and !layout.compact) break;
                    var tab = layout.tabs.shift(tab_width * @as(i32, @intCast(index)), 0);
                    tab.width = tab_width - 3;
                    controls.add(tab, .{ .color_mode = mode }, null, .colors);
                }
                if (!layout.compact or self.compact_channels) {
                    for (layout.channels, picker.Channel.list(self.color_mode)) |row, channel| {
                        controls.add(.{ .left = row.right() - 44, .top = row.top, .width = 44, .height = row.height }, .{ .channel = channel }, null, .check);
                    }
                    if (layout.compact) return controls;
                }
                controls.add(layout.hex, .hex_edit, null, .check);
                controls.add(layout.apply, .hex_apply, .color_hex_apply, .check);
                for (palette, 0..) |_, index| controls.add(layout.swatch(index), .{ .swatch = index }, null, .check);
            },
            .none => {},
        }
        return controls;
    }

    fn drawRecallPanel(self: *const App, canvas: anytype, panel: RecallPanel, bounds: Rect) void {
        const theme = self.extensions.theme;
        if (bounds.height < 40 or bounds.width < 74) return;
        ui.rounded(canvas, bounds.shift(0, 5), 12, ui.color.shadow);
        ui.card(canvas, bounds, 12, theme.surface, if (self.isPinned(panel)) theme.active_outline else theme.outline);
        const paging = panel == .layers and self.layer_count > page_size;
        if (panel != .colors and !paging) ui.rounded(canvas, .{ .left = bounds.left + 12, .top = bounds.top + 15, .width = 3, .height = 14 }, 1, theme.accent);
        const reserved: i32 = switch (panel) {
            .layers => 185,
            .tools => if (self.tool_options) 150 else if (self.tool == .brush) 193 else 117,
            .document => 167,
            .colors => 133,
            else => 99,
        };
        const title = if (panel == .tools and self.tool_options) Key.tool_options else if (panel == .tools and self.tool == .brush) Key.brush_case else panelTitle(panel);
        if (panel != .colors and !paging) self.fitLabel(canvas, bounds.left + @as(i32, if (panel == .tools) 40 else 23), ui.textBaseline(canvas, .{ .top = bounds.top + 8, .height = 28 }), bounds.width - reserved, title, theme.text);
        if (panel == .tools and self.tool_options and self.plugin_options) if (self.extensions.command) |plugin| {
            const descriptor = plugin.descriptor;
            ui.fitted(canvas, bounds.left + 14, ui.textBaseline(canvas, .{ .top = bounds.top + tool_header_height, .height = 28 }), bounds.width - 28, descriptor.name.?[0..descriptor.name_length], theme.text);
            var buffer: [16]u8 = undefined;
            const number = std.fmt.bufPrint(&buffer, "{d}", .{self.extensions.command_value}) catch "";
            ui.centerText(canvas, .{ .left = bounds.left + 44, .top = bounds.top + tool_header_height + 32, .width = bounds.width - 88, .height = 25 }, number, theme.accent);
        };
        canvas.fill(bounds.left + 12, bounds.top + 41, bounds.width - 24, 1, theme.divider);
        if (panel == .layers) {
            var buffer: [32]u8 = undefined;
            const count = if (paging) std.fmt.bufPrint(&buffer, "{d}/{d}", .{ self.layer_page + 1, self.pageCount() }) catch "" else std.fmt.bufPrint(&buffer, "{d} / {d}", .{ self.layer_position + 1, self.layer_count }) catch "";
            const indicator: Rect = if (paging) .{ .left = bounds.left + 36, .top = bounds.top + 8, .width = bounds.width - 173, .height = 28 } else .{ .left = bounds.right() - 161, .top = bounds.top + 8, .width = 50, .height = 28 };
            ui.centerText(canvas, indicator, count, theme.accent);
            if (bounds.height >= 101) {
                const message = self.layer_blend.label();
                ui.centerText(canvas, .{ .left = bounds.left + 44, .top = bounds.top + 71, .width = bounds.width - 88, .height = 24 }, canvas.labelText(self.text(message), Catalog.english(message)), theme.accent);
            }
        }
        if (panel == .colors) {
            if (PaletteLayout.init(bounds)) |layout| {
                self.drawPalette(canvas, layout);
                const last = layout.maxRow(self.favorites.len);
                if (layout.rows() > 0 and self.favorites.len == 0) {
                    ui.centerText(canvas, layout.grid, canvas.labelText(self.text(.empty_palette), Catalog.english(.empty_palette)), theme.muted);
                } else if (layout.rows() > 0 and last > 0) {
                    self.drawScroll(canvas, layout.grid, @min(last, self.favorite_row), last, layout.rows());
                }
            }
        }
        if (panel == .history) {
            const visible = self.history.visible(bounds);
            const last = self.history.count - visible;
            if (visible > 0 and last > 0) self.drawScroll(canvas, History.list(bounds), self.history.first(bounds), last, visible);
        }
        const controls = self.controlsFor(panel, bounds);
        for (controls.items()) |control| self.drawControl(canvas, control);
    }

    fn drawScroll(self: *const App, canvas: anytype, area: Rect, offset: usize, last: usize, visible: usize) void {
        const height: i32 = @intCast(@max(6, @as(usize, @intCast(area.height)) * visible / (last + visible)));
        const top: i32 = @intCast(@as(usize, @intCast(area.height - height)) * offset / last);
        canvas.fill(area.right() - 3, area.top, 3, area.height, self.extensions.theme.divider);
        canvas.fill(area.right() - 3, area.top + top, 3, height, self.extensions.theme.accent);
    }

    fn drawPalette(self: *const App, canvas: anytype, layout: PaletteLayout) void {
        const theme = self.extensions.theme;
        if (!layout.compact or self.compact_channels) {
            const labels = if (self.color_mode == .rgb) "RGBA" else "HSVA";
            for (layout.channels, picker.Channel.list(self.color_mode), 0..) |row, channel, index| {
                ui.centerText(canvas, .{ .left = row.left, .top = row.top, .width = 16, .height = row.height }, labels[index..][0..1], theme.text);
                const slider: picker.Value = .{ .bounds = layout.track(index), .channel = channel, .hsv = self.hsv, .rgba = self.color };
                canvas.raster(slider.bounds, slider);
                ui.card(canvas, slider.marker(), 5, theme.text, theme.backdrop);
            }
            if (layout.compact) return;
        }
        const disc: picker.Disc = .{ .bounds = layout.disc };
        const value: picker.Value = .{ .bounds = layout.value, .hsv = self.hsv };
        canvas.raster(layout.disc, disc);
        canvas.raster(layout.value, value);
        ui.card(canvas, disc.marker(self.hsv), 5, self.hsv.rgb(), theme.text);
        ui.card(canvas, value.marker(), 5, self.hsv.rgb(), theme.text);
        const invalid_hex = self.hex_error and self.editing_channel == null;
        const message: Key = if (invalid_hex) .color_hex_invalid else .color_hex_hint;
        if (!layout.compact) ui.centerText(canvas, .{ .left = layout.hex.left, .top = layout.hex.bottom() + 3, .width = layout.value.width, .height = 20 }, canvas.labelText(self.text(message), Catalog.english(message)), if (invalid_hex) theme.warning else theme.muted);
    }

    fn radialCount(self: *const App) usize {
        return if (self.extensions.radial_menu) |menu| menu.count else wheel.len;
    }

    fn radialIcon(self: *const App, index: usize, display: bool) icons.Icon {
        if (self.extensions.radial_menu) |*menu| {
            const item = &menu.items[index];
            const raw = if (display and item.icon_id != 0) item.icon_id else item.action_id;
            const action = std.enums.fromInt(RadialAction, raw).?;
            return switch (action) {
                inline else => |known| @field(icons.Icon, @tagName(known)),
            };
        }
        return wheel[index].icon;
    }

    fn radialCurrent(self: *const App) ?usize {
        for (0..self.radialCount()) |index| {
            if (std.mem.eql(u8, @tagName(self.radialIcon(index, false)), @tagName(self.tool))) return index;
        }
        return null;
    }

    fn radialFace(self: *const App) RadialFace {
        var face: RadialFace = .{ .horizontal = self.radial_x, .vertical = self.radial_y, .selected = null, .current = self.radialCurrent(), .count = self.radialCount(), .theme = self.extensions.theme };
        face.selected = self.selectRadial(face);
        return face;
    }

    fn drawRadial(self: *const App, canvas: anytype) void {
        const theme = self.extensions.theme;
        const face = self.radialFace();
        canvas.raster(face.bounds(), face);
        for (0..self.radialCount()) |index| {
            const bounds = face.iconBounds(index);
            const foreground = if (face.selected == index or face.current == index) theme.accent else theme.text;
            icons.draw(canvas, self.radialIcon(index, true), bounds.left, bounds.top, bounds.width, foreground);
        }
        const label = if (face.selected != null and self.extensions.radial_menu != null) labels: {
            const item = &self.extensions.radial_menu.?.items[face.selected.?];
            break :labels canvas.labelText(item.label[0..item.label_length], @tagName(self.radialIcon(face.selected.?, false)));
        } else labels: {
            const message = if (face.selected) |index| wheel[index].label else .dialog_cancel;
            break :labels canvas.labelText(self.text(message), Catalog.english(message));
        };
        const width = @min(82, canvas.textWidth(label) +| 10);
        const badge: Rect = .{ .left = self.radial_x - @divTrunc(width, 2), .top = self.radial_y - 11, .width = width, .height = 22 };
        ui.card(canvas, badge, 9, theme.rail, theme.outline);
        ui.centerText(canvas, .{ .left = badge.left + 5, .top = badge.top, .width = badge.width - 10, .height = badge.height }, label, if (face.selected == null) theme.muted else theme.text);
    }

    fn radialSelection(self: *const App) ?usize {
        return self.radialFace().selected;
    }

    fn selectRadial(self: *const App, face: RadialFace) ?usize {
        if (self.radial_keyboard) |selected| return selected;
        const origin_dx = ui.number(self.pointer_x) - ui.number(self.radial_origin_x);
        const origin_dy = ui.number(self.pointer_y) - ui.number(self.radial_origin_y);
        if (origin_dx * origin_dx + origin_dy * origin_dy < 25) return null;
        const dx = ui.number(self.pointer_x) - ui.number(self.radial_x);
        const dy = ui.number(self.pointer_y) - ui.number(self.radial_y);
        const distance = dx * dx + dy * dy;
        if (distance < radial_inner * radial_inner) return null;
        const shifted = self.radial_x != self.radial_origin_x or self.radial_y != self.radial_origin_y;
        if (shifted and distance >= radial_outer * radial_outer) return null;
        return face.sector(face.angle(dx, dy));
    }

    const ControlContent = struct { icon: Rect, label: bool };

    fn controlContent(bounds: Rect, label_width: i32) ControlContent {
        const icon_size = @max(0, @min(17, @min(bounds.width - 6, bounds.height - 6)));
        const gap = 6;
        const label = label_width > 0 and label_width <= bounds.width - icon_size - gap - 12;
        const group_width = icon_size + if (label) gap + label_width else 0;
        return .{
            .icon = .{ .left = bounds.left + @divTrunc(bounds.width - group_width, 2), .top = bounds.top + @divTrunc(bounds.height - icon_size, 2), .width = icon_size, .height = icon_size },
            .label = label,
        };
    }

    fn controlStyle(self: *const App, control: Control, selected: bool, hovered: bool, surface: u32, outline: u32, foreground: u32) plugin_abi.ControlStyle {
        const role: plugin_abi.ControlRole = switch (control.action) {
            .tool => .tool,
            .layer_row => .layer,
            .pen, .preset => .brush,
            .swatch, .edit_right => .swatch,
            .hex_edit, .channel => .input,
            else => .button,
        };
        return self.buttonStyle(control.bounds, role, self.available(control.action), selected, hovered, surface, outline, foreground);
    }

    pub fn buttonStyle(self: *const App, bounds: Rect, role: plugin_abi.ControlRole, enabled: bool, selected: bool, hovered: bool, surface: u32, outline: u32, foreground: u32) plugin_abi.ControlStyle {
        const pressed = enabled and self.pressed_control != null and std.meta.eql(self.pressed_control.?, bounds) and bounds.contains(self.pointer_x, self.pointer_y);
        const state = plugin_abi.ControlState;
        const request: plugin_abi.ControlRequest = .{
            .role = role,
            .state = (if (enabled) state.enabled else @as(u32, 0)) | (if (hovered) state.hovered else @as(u32, 0)) | (if (selected) state.selected else @as(u32, 0)) | (if (pressed) state.pressed else @as(u32, 0)),
            .width = @intCast(@max(0, bounds.width)),
            .height = @intCast(@max(0, bounds.height)),
            .surface = if (pressed) ui.mix(surface, self.extensions.theme.accent, 0.18) else surface,
            .outline = if (pressed) self.extensions.theme.accent else outline,
            .foreground = foreground,
        };
        const fallback: plugin_abi.ControlStyle = .{ .surface = request.surface, .outline = request.outline, .foreground = foreground, .radius = @intCast(@min(toolbar_radius, @min(request.width, request.height) / 2)) };
        return self.extensions.controlStyle(request) orelse fallback;
    }

    fn pressControl(self: *App, controls: Controls, horizontal: i32, vertical: i32) bool {
        for (controls.items()) |control| {
            if (!control.bounds.contains(horizontal, vertical)) continue;
            if (self.available(control.action)) {
                self.pressed_control = control.bounds;
                self.pointer_x = horizontal;
                self.pointer_y = vertical;
                self.activate(control.action);
            }
            return true;
        }
        return false;
    }

    fn parameterKey(kind: Parameter) Key {
        return switch (kind) {
            .opacity => .parameter_opacity,
            .hardness => .parameter_hardness,
            .tolerance => .parameter_tolerance,
            .spacing => .parameter_spacing,
            .strength => .parameter_strength,
        };
    }

    fn drawControl(self: *const App, canvas: anytype, control: Control) void {
        const theme = self.extensions.theme;
        const bounds = control.bounds;
        if (control.action == .parameter) {
            const parameter = control.action.parameter;
            ui.card(canvas, bounds, 4, theme.surface, theme.outline);
            if (parameter.increase) {
                var buffer: [80]u8 = undefined;
                const parameter_key = parameterKey(parameter.kind);
                const label = std.fmt.bufPrint(&buffer, "{s}: {d} +", .{ self.text(parameter_key), self.parameters[@backingInt(parameter.kind)] }) catch "";
                ui.centerText(canvas, bounds, label, theme.text);
            } else ui.centerText(canvas, bounds, "-", theme.text);
            return;
        }
        if (control.action == .hex_edit or control.action == .channel) {
            const channel = if (control.action == .channel) control.action.channel else null;
            const editing = self.hex_editing and self.editing_channel == channel;
            var buffer: [9]u8 = undefined;
            const label = if (editing) self.hex_buffer[0..self.hex_len] else if (channel) |component| std.fmt.bufPrint(&buffer, "{d}{s}", .{ component.read(self.color, self.hsv), switch (component.limit()) {
                360 => "°",
                100 => "%",
                else => "",
            } }) catch unreachable else self.hexLabel(&buffer);
            const outline = if (editing and self.hex_error) theme.warning else if (editing) theme.accent else theme.outline;
            const style = self.controlStyle(control, editing, bounds.contains(self.pointer_x, self.pointer_y), if (editing and self.hex_selected) theme.active else theme.backdrop, outline, theme.text);
            ui.card(canvas, bounds, style.radius, style.surface, style.outline);
            const content = bounds.inset(if (channel != null) 1 else 4);
            if (canvas.textWidth(label) <= content.width) {
                ui.centerText(canvas, content, label, style.foreground);
                if (editing and !self.hex_selected) {
                    const start = bounds.left + @divTrunc(bounds.width - canvas.textWidth(label), 2);
                    const caret = start + canvas.textWidth(label[0..self.hex_caret]);
                    canvas.fill(caret, bounds.top + 6, 1, bounds.height - 12, theme.accent);
                }
            } else ui.centerText(canvas, content, label, style.foreground);
            return;
        }
        if (control.action == .smaller) {
            ui.rounded(canvas, .{ .left = bounds.left, .top = bounds.top, .width = brush_size_width, .height = bounds.height }, toolbar_radius, theme.backdrop);
            var buffer: [32]u8 = undefined;
            const size = std.fmt.bufPrint(&buffer, "{d:.0} px", .{self.toolDiameter()}) catch "";
            ui.centerText(canvas, .{ .left = bounds.right(), .top = bounds.top, .width = brush_size_width - 2 * bounds.width, .height = bounds.height }, size, theme.muted);
        }
        self.drawButton(canvas, control, self.focusSelected(control));
    }

    pub fn focusSelected(self: *const App, control: Control) bool {
        return switch (control.action) {
            .edit_right => |right| right == self.editing_right,
            .color_mode => |mode| if (mode) |model| self.color_mode == model and (self.compact_channels or self.boundsFor(.colors).?.height >= full_palette_height) else !self.compact_channels,
            .layer_row => |slot| self.active_row == slot or std.mem.findScalar(usize, self.selected_layers.items, self.rows[slot].index) != null,
            .history_row => |index| index == self.history.current,
            .panel => |panel| self.boundsFor(panel) != null,
            .tool => |tool| self.tool == tool,
            .preset => |preset| self.pen_index == null and self.preset == preset and !self.usingPlugin(),
            .pen => |index| self.pen_index == index or (self.pen_index == null and self.usingPlugin() and index == brushes.specials.len),
            .cycle_path => self.path_mode != .direct,
            .swatch => |index| self.color == self.swatchColor(index),
            .pin => control.icon == .unpin,
            .timeline => self.dockHeight() == dock_expanded_height,
            .onion => self.onion_enabled,
            .playback => self.playback_at != null,
            .frame => |frame| control.label == null and frame == self.active_frame,
            else => false,
        };
    }

    fn drawButton(self: *const App, canvas: anytype, control: Control, selected: bool) void {
        const bounds = control.bounds;
        const theme = self.extensions.theme;
        const hovered = !self.dragging and !self.radial_open and self.dialog == .none and bounds.contains(self.pointer_x, self.pointer_y);
        const surface = if (selected) theme.active else if (hovered) theme.hover else theme.rail;
        const outline = if (selected) theme.active_outline else if (hovered) theme.muted else theme.outline;
        const style = self.controlStyle(control, selected, hovered, surface, outline, if (!self.available(control.action)) theme.muted else if (selected) theme.accent else theme.text);
        const foreground = style.foreground;
        ui.card(canvas, bounds, style.radius, style.surface, style.outline);
        if (control.action == .color_mode) {
            const label = if (control.action.color_mode) |mode| if (mode == .rgb) "RGB" else "HSV" else "HEX";
            ui.centerText(canvas, bounds, label, foreground);
            return;
        }
        if (control.action == .edit_right) {
            const right = control.action.edit_right;
            const rgba = self.mouseColor(right);
            const opacity = ui.number(@intCast(rgba & 255)) / 255;
            const narrow = bounds.width < 33;
            const label_width: i32 = if (narrow) bounds.width else 18;
            ui.centerText(canvas, .{ .left = bounds.left, .top = bounds.top, .width = label_width, .height = if (narrow) 19 else bounds.height }, if (right) "R" else "L", foreground);
            if (narrow) {
                canvas.fill(bounds.left + 3, bounds.top + 19, bounds.width - 6, 6, ui.mix(0xaaaaaa, rgba >> 8, opacity));
                return;
            }
            const chip: Rect = .{ .left = bounds.left + label_width, .top = bounds.top + 5, .width = bounds.width - label_width - 4, .height = 18 };
            ui.card(canvas, chip, 4, ui.mix(0xaaaaaa, rgba >> 8, opacity), theme.outline);
            if (opacity < 1) {
                const half = @divTrunc(chip.width - 4, 2);
                const bright = ui.mix(0xeeeeee, rgba >> 8, opacity);
                canvas.fill(chip.left + 2, chip.top + 2, half, 7, bright);
                canvas.fill(chip.left + 2 + half, chip.top + 9, half, 7, bright);
            }
            return;
        }
        if (control.action == .preset or control.action == .pen) {
            const extra = control.action == .pen;
            const pen = if (extra) self.penAt(control.action.pen) else null;
            const shape = if (pen) |item| @as(Preset, @fromBackingInt(@intCast(item.shape))) else if (extra) self.preset else control.action.preset;
            const number = if (extra) control.action.pen + 3 else @backingInt(shape);
            const tints = [_]u32{ 0x31c5c1, 0xc498ff, 0xff986d, 0xe1b756, 0x86a9ff, 0xe877a4 };
            const label = if (extra) self.penLabel(canvas, control.action.pen) else canvas.labelText(self.text(control.label.?), Catalog.english(control.label.?));
            const tall = bounds.height >= 56;
            const illustration: Rect = .{ .left = if (tall) bounds.left else bounds.left + 3, .top = bounds.top + 3, .width = if (tall) bounds.width else 15, .height = if (tall) bounds.height - 26 else bounds.height - 6 };
            canvas.raster(illustration, brushes.Illustration{ .bounds = illustration, .shape = shape, .pen = pen, .tint = tints[number % tints.len] });
            const pocket: Rect = if (tall) .{ .left = bounds.left + 2, .top = illustration.bottom() - 2, .width = bounds.width - 4, .height = 23 } else .{ .left = bounds.left + 19, .top = bounds.top, .width = bounds.width - 21, .height = bounds.height };
            if (tall) ui.rounded(canvas, pocket, 6, if (selected) theme.accent else theme.surface);
            ui.centerText(canvas, pocket.inset(2), label, if (tall and selected) theme.backdrop else foreground);
            return;
        }
        if (control.action == .history_row) {
            const step = &self.history.steps[control.action.history_row];
            const left = bounds.left + 4 + step.indent * 6;
            if (step.parent != null) {
                canvas.fill(left, bounds.top + 3, 1, bounds.height - 6, theme.muted);
                canvas.fill(left, bounds.top + 15, 4, 1, theme.muted);
            }
            if (self.history.preview(step.id)) |preview| {
                canvas.image(left + 5, bounds.top + @divTrunc(bounds.height - @as(i32, @intCast(preview.height)), 2), preview.width, preview.height, 1, preview.pixels[0 .. preview.width * preview.height]);
            }
            var buffer: [32]u8 = undefined;
            const number = if (step.fork) std.fmt.bufPrint(&buffer, "{d}>{d}", .{ step.parent orelse 0, step.id }) catch "" else std.fmt.bufPrint(&buffer, "{d}", .{step.id}) catch "";
            ui.centerText(canvas, .{ .left = left + 31, .top = bounds.top, .width = 36, .height = bounds.height }, number, theme.muted);
            const name = if (step.label) |label_key| canvas.labelText(self.text(label_key), Catalog.english(label_key)) else std.mem.sliceTo(&step.fallback, 0);
            ui.centerText(canvas, .{ .left = left + 69, .top = bounds.top, .width = @max(0, bounds.right() - left - 72), .height = bounds.height }, name, foreground);
            return;
        }
        if (control.action == .layer_row) {
            const row = &self.rows[control.action.layer_row];
            const side = @min(bounds.height - 2, bounds.width - 66);
            const thumb: Rect = .{ .left = bounds.left + 6, .top = bounds.top + @divTrunc(bounds.height - side, 2), .width = side, .height = side };
            row.draw(canvas, thumb);
            if (selected) ui.rounded(canvas, .{ .left = bounds.left + 2, .top = bounds.top + 4, .width = 3, .height = bounds.height - 8 }, 1, theme.accent);
            icons.draw(canvas, if (row.visible) .eye else .eye_off, bounds.right() - 23, bounds.top + @divTrunc(bounds.height - 16, 2), 16, if (row.visible) foreground else theme.muted);
            const label: Rect = .{ .left = thumb.right() + 3, .top = bounds.top, .width = bounds.width - side - 36, .height = bounds.height };
            var number_buffer: [16]u8 = undefined;
            const number = std.fmt.bufPrint(&number_buffer, "{d}", .{self.layer_count - self.layer_page * page_size - control.action.layer_row}) catch "";
            const name = canvas.labelText(row.name[0..row.length], number);
            ui.centerText(canvas, label, if (canvas.textWidth(name) <= label.width) name else number, foreground);
            return;
        }
        if (control.action == .frame and control.label == null) {
            var buffer: [8]u8 = undefined;
            const number = std.fmt.bufPrint(&buffer, "{d}", .{control.action.frame + 1}) catch unreachable;
            ui.centerText(canvas, bounds.inset(2), number, foreground);
            return;
        }
        if (control.action == .swatch) {
            const inset: i32 = if (selected or hovered) 4 else 2;
            const swatch = self.swatchColor(control.action.swatch) >> 8;
            ui.rounded(canvas, bounds.inset(inset), 5, swatch);
            if (selected and @min(bounds.width, bounds.height) >= 20) {
                const badge: Rect = .{ .left = bounds.left + @divTrunc(bounds.width - 14, 2), .top = bounds.top + @divTrunc(bounds.height - 14, 2), .width = 14, .height = 14 };
                ui.rounded(canvas, badge, 4, theme.backdrop);
                icons.draw(canvas, control.icon, badge.left + 1, badge.top + 1, 12, theme.text);
            }
            return;
        }
        const label = if (control.label) |message| canvas.labelText(self.text(message), Catalog.english(message)) else "";
        const content = controlContent(bounds, if (label.len != 0) canvas.textWidth(label) else 0);
        const icon_size = content.icon.width;
        if (icon_size <= 4) return;
        const icon_left = content.icon.left;
        const icon_top = content.icon.top;
        if (control.action == .panel and control.action.panel == .colors) {
            const swatch_start = @divTrunc(14 * icon_size + 12, 24);
            const swatch_size = @divTrunc(20 * icon_size + 12, 24) - swatch_start;
            canvas.fill(icon_left + swatch_start, icon_top + swatch_start, swatch_size, swatch_size, self.color >> 8);
        }
        icons.draw(canvas, control.icon, icon_left, icon_top, icon_size, foreground);
        if (content.label) canvas.text(content.icon.right() + 6, ui.textBaseline(canvas, bounds), label, foreground);
    }

    fn position(self: *App, horizontal: i32, vertical: i32) struct { x: i32, y: i32 } {
        return .{ .x = @intFromFloat(@floor((@as(f64, @floatFromInt(horizontal - self.imageLeft())) - self.pan_x) / self.zoom)), .y = @intFromFloat(@floor((@as(f64, @floatFromInt(vertical - self.imageTop())) - self.pan_y) / self.zoom)) };
    }

    pub fn resize(self: *App, width: i32, height: i32) void {
        self.focused = null;
        self.viewport_width = @max(1, width);
        self.viewport_height = @max(1, height);
        if (self.extensions.layout) |layout| {
            self.insets = layout.layoutInsets(.{ .width = @intCast(self.viewport_width), .height = @intCast(self.viewport_height) }) catch std.mem.zeroes(plugin_abi.LayoutInsets);
            const side_limit: u16 = @intCast(@min(std.math.maxInt(u16), @divTrunc(self.viewport_width, 4)));
            const vertical_limit: u16 = @intCast(@min(std.math.maxInt(u16), @divTrunc(@max(0, self.statusTop() - 148 - dock_expanded_height), 4)));
            self.insets.left = @min(self.insets.left, side_limit);
            self.insets.right = @min(self.insets.right, side_limit);
            self.insets.top = @min(self.insets.top, vertical_limit);
            self.insets.bottom = @min(self.insets.bottom, vertical_limit);
        }
        if (self.radial_open) self.placeRadial(self.radial_origin_x, self.radial_origin_y);
        if (self.boundsFor(.history)) |bounds| self.history.reveal(bounds);
        if (self.view != null) self.refreshImage();
    }

    fn overWorkspace(self: *const App, horizontal: i32, vertical: i32) bool {
        return self.dialog == .none and !self.radial_open and !self.dragging and self.color_drag == null and
            horizontal >= 0 and horizontal < self.viewport_width and vertical >= self.canvasTop() and vertical < self.canvasBottom() and
            !self.panelContains(horizontal, vertical);
    }

    pub fn scroll(self: *App, delta: i32, horizontal: i32, vertical: i32) void {
        self.scrollWithControl(false, delta, horizontal, vertical);
    }

    fn wheelSteps(remainder: *i32, delta: i32) i32 {
        const total = remainder.* + delta;
        remainder.* = @rem(total, 120);
        return @divTrunc(total, 120);
    }

    fn scrollOffset(offset: usize, last: usize, steps: i32) usize {
        const current: i32 = @intCast(@min(offset, last));
        return @intCast(std.math.clamp(current - steps, 0, @as(i32, @intCast(last))));
    }

    pub fn scrollWithControl(self: *App, control: bool, delta: i32, horizontal: i32, vertical: i32) void {
        if (self.panning or self.dialog != .none or self.dragging or self.radial_open or self.color_drag != null) return;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        if (self.boundsFor(.colors)) |bounds| {
            if (PaletteLayout.init(bounds)) |layout| {
                if (layout.grid.contains(horizontal, vertical)) {
                    self.favorite_row = scrollOffset(self.favorite_row, layout.maxRow(self.favorites.len), wheelSteps(&self.favorite_delta, delta));
                    return;
                }
            }
        }
        if (self.boundsFor(.history)) |bounds| {
            if (History.list(bounds).contains(horizontal, vertical)) {
                if (self.history.stale) self.readWorkspace(null, true);
                self.history.offset = scrollOffset(self.history.offset, self.history.count - self.history.visible(bounds), wheelSteps(&self.history.delta, delta));
                return;
            }
        }
        if (!self.overWorkspace(horizontal, vertical)) return;
        if (control) {
            const steps = std.math.clamp(wheelSteps(&self.zoom_delta, delta), -20, 20);
            const next = std.math.clamp(self.zoom * std.math.pow(f64, 1.25, @floatFromInt(steps)), 0.125, 8);
            if (next == self.zoom) return;
            const anchor_x: f64 = @floatFromInt(horizontal - self.imageLeft());
            const anchor_y: f64 = @floatFromInt(vertical - self.imageTop());
            self.pan_x = anchor_x - (anchor_x - self.pan_x) * (next / self.zoom);
            self.pan_y = anchor_y - (anchor_y - self.pan_y) * (next / self.zoom);
            self.zoom = next;
            if (self.view != null) self.refreshImage();
        } else if (self.tool.freehand()) self.changeDiameter(@floatFromInt(wheelSteps(&self.wheel_remainder, delta)));
    }

    pub fn middleDown(self: *App, control: bool, horizontal: i32, vertical: i32) void {
        if (!control) return self.radialDown(.middle, horizontal, vertical);
        if (!self.overWorkspace(horizontal, vertical)) return;
        self.panning = true;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        self.panel_close_at = null;
    }

    pub fn middleUp(self: *App, control: bool, horizontal: i32, vertical: i32) void {
        if (!self.panning) return self.radialUp(.middle, horizontal, vertical);
        self.pointerMotion(control, horizontal, vertical);
        self.panning = false;
        self.updatePanelDismissal(horizontal, vertical, self.nowMs());
    }

    pub fn pointerMotion(self: *App, control: bool, horizontal: i32, vertical: i32) void {
        if (!control) self.panning = false;
        _ = self.move(horizontal, vertical);
    }

    pub fn radialDown(self: *App, trigger: RadialTrigger, horizontal: i32, vertical: i32) void {
        if (self.panning) return;
        if (self.radial_trigger != trigger or self.radial_open or self.mode != .immersive or self.dialog != .none or self.dragging) return;
        self.beginRadial(horizontal, vertical);
    }

    fn beginRadial(self: *App, horizontal: i32, vertical: i32) void {
        self.placeRadial(horizontal, vertical);
        self.radial_origin_x = horizontal;
        self.radial_origin_y = vertical;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        self.radial_open = true;
        self.panel_close_at = null;
    }

    fn placeRadial(self: *App, horizontal: i32, vertical: i32) void {
        const margin = radial_outer + 4;
        const horizontal_margin = @min(margin, @divTrunc(self.viewport_width, 2));
        const top = self.canvasTop();
        const bottom = self.statusTop();
        const middle = @divTrunc(top + bottom, 2);
        const minimum_y = @min(top + margin, middle);
        const maximum_y = @max(bottom - margin, middle);
        self.radial_x = std.math.clamp(horizontal, horizontal_margin, self.viewport_width - horizontal_margin);
        self.radial_y = std.math.clamp(vertical, @max(0, @min(self.viewport_height, minimum_y)), @max(0, @min(self.viewport_height, maximum_y)));
    }

    pub fn radialUp(self: *App, trigger: RadialTrigger, horizontal: i32, vertical: i32) void {
        if (self.radial_trigger != trigger or self.radial_keyboard != null) return;
        self.endRadial(horizontal, vertical);
    }

    fn endRadial(self: *App, horizontal: i32, vertical: i32) void {
        if (!self.radial_open) return;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        const selection = self.radialFace().selected;
        self.radial_open = false;
        self.radial_keyboard = null;
        if (selection) |selected| switch (self.radialIcon(selected, false)) {
            .undo => self.command("{\"op\":\"undo\"}"),
            .colors => {
                self.showPersistentPanel(.colors);
                return;
            },
            else => |tool| self.tool = std.meta.stringToEnum(Tool, @tagName(tool)).?,
        };
        self.updatePanelDismissal(horizontal, vertical, self.nowMs());
    }

    fn nowMs(self: *const App) i64 {
        return std.Io.Clock.awake.now(self.io).toMilliseconds();
    }

    pub fn panelDelay(self: *const App) ?u32 {
        const recovering = if (self.recovery) |store| store.job != null or store.pending else false;
        const poll: ?u32 = if (self.market.job != null or recovering or self.export_job != null) 60 else null;
        const deadline = if (self.panel_close_at) |close_at| @min(close_at, self.playback_at orelse close_at) else self.playback_at orelse return poll;
        return @intCast(@min(poll orelse std.math.maxInt(u32), @max(0, deadline - self.nowMs())));
    }

    fn expirePanelAt(self: *App, now: i64) bool {
        if (now < (self.panel_close_at orelse return false)) return false;
        self.closePanel();
        return true;
    }

    pub fn expirePanel(self: *App) bool {
        if (self.recovery) |*store| {
            store.poll(self.io, self.context);
            if (store.failed) {
                self.status_key = .recovery_failed;
                store.failed = false;
            }
        }
        var export_changed = false;
        if (self.export_job) |job| if (job.done.load(.acquire)) {
            if (job.result) |_| self.status_key = .status_exported else |err| switch (err) {
                error.Cancelled => self.status_key = .export_cancelled,
                else => self.tell(@errorName(err)),
            }
            job.deinit(self.io);
            self.export_job = null;
            export_changed = true;
        };
        const now = self.nowMs();
        const market_changed = self.market.poll(self.io);
        const expired = self.expirePanelAt(now) or market_changed or export_changed;
        const deadline = self.playback_at orelse return expired;
        if (now < deadline) return expired;
        const frame = (self.active_frame + 1) % self.frame_count;
        self.playback_at = now + @as(i64, self.frame_delays[frame]) * 10;
        self.selectFrame(frame);
        return true;
    }

    pub fn pointerLeft(self: *App) void {
        self.pressed_control = null;
        if (self.panning) return;
        self.pointer_x = -1;
        self.pointer_y = -1;
        if (!self.dragging and !self.radial_open) self.updatePanelDismissal(-1, -1, self.nowMs());
    }

    fn showPanel(self: *App, panel: RecallPanel) void {
        if (self.panel == panel) return;
        if (panel != .none and (self.panel_hold or self.panel_pinned)) {
            self.parked.insert(self.panel);
            if (self.panel_pinned) self.pinned.insert(self.panel);
        }
        self.panel_hold = self.parked.contains(panel);
        self.panel_pinned = self.pinned.contains(panel);
        self.parked.remove(panel);
        self.pinned.remove(panel);
        if (panel != .colors) {
            self.endHexEdit();
            self.color_drag = null;
        }
        self.panel = panel;
        self.panel_close_at = null;
        if (panel == .history) if (self.boundsFor(.history)) |bounds| {
            if (self.history.stale) self.readWorkspace(null, true);
            self.history.reveal(bounds);
        };
    }

    fn showPersistentPanel(self: *App, panel: RecallPanel) void {
        self.showPanel(panel);
        self.panel_hold = true;
        self.panel_close_at = null;
    }

    fn closePanel(self: *App) void {
        self.showPanel(.none);
    }

    fn panelContains(self: *const App, horizontal: i32, vertical: i32) bool {
        return self.panelAt(horizontal, vertical) != .none;
    }

    fn panelAt(self: *const App, horizontal: i32, vertical: i32) RecallPanel {
        for (panels) |panel| if (self.boundsFor(panel)) |bounds| {
            if (bounds.width >= 74 and bounds.height >= 40 and bounds.contains(horizontal, vertical)) return panel;
        };
        return .none;
    }

    fn isPinned(self: *const App, panel: RecallPanel) bool {
        return if (panel == self.panel) self.panel_pinned else self.pinned.contains(panel);
    }

    fn updatePanelDismissal(self: *App, horizontal: i32, vertical: i32, now: i64) void {
        if (self.panel == .none or self.panel_pinned or self.panel_hold or self.hex_editing or self.color_drag != null) return;
        const controls = self.toolbar();
        const action = controls.hit(horizontal, vertical);
        if (self.panelAt(horizontal, vertical) == self.panel or
            (action != null and action.? == .panel and action.?.panel == self.panel))
        {
            self.panel_close_at = null;
            return;
        }
        if (self.panel_close_at == null) self.panel_close_at = now + panel_close_delay_ms;
    }

    fn panelHeight(self: *const App) i32 {
        return self.heightFor(self.panel);
    }

    fn heightFor(self: *const App, panel: RecallPanel) i32 {
        return switch (panel) {
            .layers => std.math.clamp(self.statusTop() - self.canvasTop() - 80, 154, 392),
            .history => std.math.clamp(self.statusTop() - self.canvasTop() - 80, History.chrome + History.pitch, History.chrome + History.capacity * History.pitch),
            .tools => if (self.tool == .brush or self.tool_options) std.math.clamp(self.statusTop() - self.canvasTop() - 40, 190, 236) else tool_header_height + tool_grid_height + 36,
            .document => 144,
            .colors => blk: {
                const room = self.statusTop() - self.canvasTop() - dock_handle_height - 11;
                const base: i32 = if (room >= full_palette_height) 294 else palette_height;
                const rows: i32 = @intCast(std.math.clamp((self.favorites.len + 5) / favorite_columns, 1, 5));
                break :blk @max(palette_height, @min(room, base + rows * favorite_pitch));
            },
            .none => 0,
        };
    }

    fn panelBounds(self: *const App) Rect {
        return self.boundsFor(self.panel) orelse .{};
    }

    fn boundsFor(self: *const App, target: RecallPanel) ?Rect {
        if (target == .none or (target != self.panel and !self.parked.contains(target))) return null;
        const normal = self.placePanels(false);
        if (self.panel != .none and normal[@backingInt(self.panel)] == null) return self.placePanels(true)[@backingInt(target)];
        return normal[@backingInt(target)];
    }

    fn placePanels(self: *const App, focus_first: bool) [panels.len + 1]?Rect {
        var result: [panels.len + 1]?Rect = @splat(null);
        const width = @max(1, @min(264, self.viewport_width - 16));
        const wide = self.viewport_width >= 2 * width + 24;
        var tops: [2]i32 = @splat(self.canvasTop() + 4);
        var bottoms: [2]i32 = @splat(self.canvasBottom() - 5);
        const margin = @min(8, self.viewport_width - width);
        for (0..panels.len + 1) |index| {
            const panel = if (index == 0) self.panel else panels[index - 1];
            if (index == 0 and !focus_first or panel == .none or result[@backingInt(panel)] != null) continue;
            if (self.panel != panel and !self.parked.contains(panel)) continue;
            const held = self.parked.contains(panel) or self.panel_hold and panel == self.panel;
            const right = panel == .colors or panel == .history or (panel == .layers and held);
            const bottom = panel == .layers and held;
            const preferred: usize = @intFromBool(wide and right);
            for ([_]usize{ preferred, 1 - preferred }, 0..) |column, attempt| {
                if (attempt == 1 and !wide) break;
                const space = bottoms[column] - tops[column] - @as(i32, if (panel == .layers) 0 else 2);
                var height = self.heightFor(panel);
                if (index == 0) height = @min(height, @max(0, space));
                if (space < height and panel == .layers and space >= 154) height = space;
                if (space < height and index != 0) continue;
                result[@backingInt(panel)] = .{ .left = if (column == 1 or (!wide and right)) self.viewport_width - width - margin else margin, .top = if (bottom) bottoms[column] - height else tops[column], .width = width, .height = height };
                if (bottom) bottoms[column] -= height + 8 else tops[column] += height + 8;
                break;
            }
        }
        return result;
    }

    fn togglePin(self: *App) void {
        self.panel_pinned = !self.panel_pinned;
        self.panel_close_at = null;
        self.updatePanelDismissal(self.pointer_x, self.pointer_y, self.nowMs());
    }

    fn hexLabel(self: *const App, buffer: *[9]u8) []const u8 {
        return if (self.color & 255 == 255)
            std.fmt.bufPrint(buffer, "#{X:0>6}", .{self.color >> 8}) catch unreachable
        else
            std.fmt.bufPrint(buffer, "#{X:0>8}", .{self.color}) catch unreachable;
    }

    fn mouseColor(self: *const App, right: bool) u32 {
        return if (right == self.editing_right) self.color else self.other_color;
    }

    fn editColor(self: *App, right: bool) void {
        self.endHexEdit();
        if (self.editing_right == right) return;
        self.editing_right = right;
        std.mem.swap(u32, &self.color, &self.other_color);
        std.mem.swap(picker.Hsv, &self.hsv, &self.other_hsv);
    }

    fn beginHexEdit(self: *App, channel: ?picker.Channel) void {
        if (self.hex_editing and self.editing_channel == channel) return;
        self.endHexEdit();
        self.editing_channel = channel;
        self.compact_channels = channel != null;
        var buffer: [9]u8 = undefined;
        const label = if (channel) |component| std.fmt.bufPrint(&buffer, "{d}", .{component.read(self.color, self.hsv)}) catch unreachable else self.hexLabel(&buffer);
        @memcpy(self.hex_buffer[0..label.len], label);
        self.hex_len = label.len;
        self.hex_caret = label.len;
        self.hex_selected = true;
        self.hex_editing = true;
        self.panel_close_at = null;
    }

    fn endHexEdit(self: *App) void {
        self.editing_channel = null;
        self.hex_editing = false;
        self.hex_selected = false;
        self.hex_error = false;
    }

    fn setColor(self: *App, rgba: u32) void {
        self.color = rgba;
        self.hsv = picker.Hsv.fromColor(rgba, self.hsv);
        self.endHexEdit();
    }

    fn applyHex(self: *App) void {
        if (!self.hex_editing) return;
        if (self.editing_channel) |channel| {
            const value = std.fmt.parseInt(u32, self.hex_buffer[0..self.hex_len], 10) catch {
                self.hex_error = true;
                return;
            };
            if (value > channel.limit()) {
                self.hex_error = true;
                return;
            }
            channel.write(&self.color, &self.hsv, value);
            self.endHexEdit();
            return;
        }
        const rgba = picker.parseHex(self.hex_buffer[0..self.hex_len]) orelse {
            self.hex_error = true;
            return;
        };
        self.setColor(rgba);
    }

    fn removeHex(self: *App, start: usize, end: usize) void {
        const length = self.hex_len - end;
        std.mem.copyForwards(u8, self.hex_buffer[start..][0..length], self.hex_buffer[end..self.hex_len]);
        self.hex_len -= end - start;
        self.hex_caret = start;
        self.hex_selected = false;
        self.hex_error = false;
    }

    fn hexKey(self: *App, key_code: u32, control: bool) void {
        if (control) {
            if (key_code == 'A') self.hex_selected = true;
            return;
        }
        switch (key_code) {
            27 => self.endHexEdit(),
            13 => self.applyHex(),
            8, 46 => {
                if (self.hex_selected) self.removeHex(0, self.hex_len) else if (key_code == 8 and self.hex_caret > 0) self.removeHex(self.hex_caret - 1, self.hex_caret) else if (key_code == 46 and self.hex_caret < self.hex_len) self.removeHex(self.hex_caret, self.hex_caret + 1);
            },
            0x100, 0x101, 36, 35 => {
                self.hex_caret = switch (key_code) {
                    0x100 => if (self.hex_selected) 0 else self.hex_caret -| 1,
                    0x101 => if (self.hex_selected) self.hex_len else @min(self.hex_len, self.hex_caret + 1),
                    36 => 0,
                    else => self.hex_len,
                };
                self.hex_selected = false;
            },
            else => {},
        }
    }

    fn pickColor(self: *App, horizontal: i32, vertical: i32) void {
        const drag = self.color_drag orelse return;
        const layout = PaletteLayout.init(self.panelBounds()) orelse return;
        const x = ui.number(horizontal) + 0.5;
        const y = ui.number(vertical) + 0.5;
        switch (drag) {
            .disc => self.hsv = (picker.Disc{ .bounds = layout.disc }).pick(self.hsv, x, y),
            .value => self.hsv.value = (picker.Value{ .bounds = layout.value, .hsv = self.hsv }).at(x),
            .channel => |index| {
                const channel = picker.Channel.list(self.color_mode)[index];
                const slider: picker.Value = .{ .bounds = layout.track(index), .hsv = self.hsv };
                channel.write(&self.color, &self.hsv, @intFromFloat(@round(slider.at(x) * ui.number(@intCast(channel.limit())))));
                return;
            },
        }
        self.color = self.hsv.rgb() << 8 | (self.color & 255);
    }

    fn swatchColor(self: *const App, index: usize) u32 {
        return if (index < palette.len) palette[index] else self.favorites.colors[index - palette.len];
    }

    fn activate(self: *App, action: Action) void {
        if (!self.available(action)) return;
        self.focused = null;
        switch (action) {
            .tablet_mapping => self.tablet_button = @fromBackingInt(@intCast((@backingInt(self.tablet_button) + 1) % 3)),
            .tool_options => {
                self.tool_options = !self.tool_options;
                self.plugin_options = false;
            },
            .plugin_options => self.plugin_options = !self.plugin_options,
            .plugin_step => |increase| {
                const spec = self.extensions.command_spec;
                const current = self.extensions.command_value;
                self.extensions.command_value = if (increase) @min(spec.maximum, current + spec.step) else @max(spec.minimum, current -| spec.step);
            },
            .plugin_execute => self.runPluginCommand() catch {
                self.status_key = .plugin_failed;
            },
            .bind_key => {
                self.binding_tool = true;
                self.status_key = .bind_key;
            },
            .parameter => |parameter| {
                const value = &self.parameters[@backingInt(parameter.kind)];
                const maximum: u16 = switch (parameter.kind) {
                    .tolerance, .strength => 255,
                    .spacing => 1000,
                    else => 100,
                };
                const minimum: u16 = if (parameter.kind == .spacing) 1 else 0;
                value.* = @intCast(std.math.clamp(@as(i32, value.*) + @as(i32, if (parameter.increase) 1 else -1), minimum, maximum));
            },
            .panel => |panel| {
                if (self.panel == panel and (self.panel_hold or self.panel_pinned)) {
                    self.closePanel();
                } else if (self.parked.contains(panel) and self.boundsFor(panel) != null) {
                    self.parked.remove(panel);
                    self.pinned.remove(panel);
                } else self.showPersistentPanel(panel);
            },
            .tool => |tool| self.tool = tool,
            .deselect => self.command("{\"op\":\"select_none\"}"),
            .auto_light => self.command("{\"op\":\"auto_light\"}"),
            .preset => |preset| {
                self.preset = preset;
                self.pen_index = null;
                self.plugin_selected = false;
            },
            .pen => |index| self.selectPen(index),
            .pen_next => self.pen_page += 1,
            .pen_previous => self.pen_page -= 1,
            .cycle_path => self.path_mode = switch (self.path_mode) {
                .direct => .spline,
                .spline => .stabilized,
                .stabilized => .direct,
            },
            .swatch => |index| self.setColor(self.swatchColor(index)),
            .edit_right => |right| self.editColor(right),
            .color_mode => |mode| {
                self.endHexEdit();
                self.compact_channels = mode != null;
                if (mode) |model| self.color_mode = model;
            },
            .add_color => {
                const row = (self.favorites.add(self.color) catch return) / favorite_columns;
                if (PaletteLayout.init(self.boundsFor(.colors) orelse return)) |layout| self.favorite_row = row + 1 -| layout.rows();
            },
            .remove_color => {
                self.favorites.remove(self.color);
                if (PaletteLayout.init(self.boundsFor(.colors) orelse return)) |layout| self.favorite_row = @min(self.favorite_row, layout.maxRow(self.favorites.len));
            },
            .backup => |dialog| {
                self.stopPlayback();
                self.dialog_error = null;
                self.dialog = dialog;
                self.path.clearRetainingCapacity();
                if (dialog != .import_brushes) self.path.appendSlice(allocator, if (dialog == .import_palette or dialog == .export_palette) "palette.hex" else "settings.pzset") catch {};
            },
            .hex_edit => self.beginHexEdit(null),
            .channel => |channel| self.beginHexEdit(channel),
            .hex_apply => self.applyHex(),
            .new => self.newDocument(),
            .open => self.openDialog(),
            .save => self.saveProject(),
            .save_as => self.saveDialog(true),
            .undo => self.command("{\"op\":\"undo\"}"),
            .redo => self.command("{\"op\":\"redo\"}"),
            .add_layer => self.command("{\"op\":\"add_layer\"}"),
            .delete_layer => self.command("{\"op\":\"delete_layer\"}"),
            .layer_row => |slot| self.selectLayerIndex(self.rows[slot].index),
            .history_row => |index| {
                var buffer: [96]u8 = undefined;
                const json = std.fmt.bufPrint(&buffer, "{{\"op\":\"history_jump\",\"history_id\":{d}}}", .{self.history.steps[index].id}) catch unreachable;
                self.command(json);
            },
            .layer_page => |next| self.loadLayerPage(if (next) self.layer_page + 1 else self.layer_page - 1),
            .previous_layer => self.selectLayer(false),
            .next_layer => self.selectLayer(true),
            .duplicate_layer => self.command("{\"op\":\"duplicate_layer\"}"),
            .layer_visibility, .layer_lock, .layer_group, .layer_ungroup, .layer_clip => self.batchLayers(action),
            .merge_up => self.command("{\"op\":\"join_up\"}"),
            .merge_down => self.command("{\"op\":\"join_down\"}"),
            .split_layer => self.command("{\"op\":\"split_layer\"}"),
            .blend_previous, .blend_next => {
                const modes = std.enums.values(Blend);
                const index = (@backingInt(self.layer_blend) + (if (action == .blend_next) @as(usize, 1) else modes.len - 1)) % modes.len;
                var buffer: [96]u8 = undefined;
                const json = std.fmt.bufPrint(&buffer, "{{\"op\":\"layer\",\"mode\":\"{s}\"}}", .{@tagName(modes[index])}) catch unreachable;
                self.command(json);
            },
            .timeline => {
                self.timeline_open = self.dockHeight() != dock_expanded_height;
                if (self.timeline_open and self.dockHeight() != dock_expanded_height) self.closePanel();
                if (!self.timeline_open) self.stopPlayback();
            },
            .frame => |frame| {
                self.stopPlayback();
                self.selectFrame(frame);
            },
            .new_frame => self.command("{\"op\":\"add_frame\"}"),
            .duplicate_frame => self.command("{\"op\":\"duplicate_frame\"}"),
            .delete_frame => self.command("{\"op\":\"delete_frame\"}"),
            .playback => if (self.playback_at != null) self.stopPlayback() else {
                self.playback_at = self.nowMs() + @as(i64, self.frame_delays[self.active_frame]) * 10;
                self.refresh();
            },
            .onion => {
                self.onion_enabled = !self.onion_enabled;
                self.refresh();
            },
            .frame_duration => {
                self.stopPlayback();
                self.dialog_error = null;
                self.dialog = .frame_duration;
                self.path.clearRetainingCapacity();
                var buffer: [12]u8 = undefined;
                const duration = std.fmt.bufPrint(&buffer, "{d}", .{@as(u32, self.frame_delays[self.active_frame]) * 10}) catch unreachable;
                self.path.appendSlice(allocator, duration) catch {};
            },
            .export_gif, .export_mp4 => self.exportDialog(action == .export_mp4),
            .smaller => self.changeDiameter(-1),
            .larger => self.changeDiameter(1),
            .market => {
                self.stopPlayback();
                self.dialog = .market;
            },
            .mode => {
                self.mode = if (self.mode == .immersive) .studio else .immersive;
                self.status_key = if (self.mode == .studio) .studio_shortcuts else .hud_shortcuts;
                self.closePanel();
            },
            .pin => self.togglePin(),
            .dismiss => self.closePanel(),
        }
    }

    fn runPluginCommand(self: *App) !void {
        const plugin = self.extensions.command orelse return error.CommandUnavailable;
        const result = try plugin.runCommand(self.extensions.command_value);
        var buffer: [96]u8 = undefined;
        const operation: plugin_abi.CommandOp = @fromBackingInt(result.operation);
        const json = switch (operation) {
            .layer_opacity => try std.fmt.bufPrint(&buffer, "{{\"op\":\"layer\",\"opacity\":{d}}}", .{result.value}),
            .auto_light => try std.fmt.bufPrint(&buffer, "{{\"op\":\"auto_light\",\"strength\":{d}}}", .{@as(f64, @floatFromInt(result.value)) / 255}),
            .grow, .feather => try std.fmt.bufPrint(&buffer, "{{\"op\":\"select_{s}\",\"radius\":{d}}}", .{ @tagName(operation), result.value }),
        };
        self.command(json);
    }

    fn available(self: *const App, action: Action) bool {
        return switch (action) {
            .plugin_step => |increase| if (increase) self.extensions.command_value < self.extensions.command_spec.maximum else self.extensions.command_value > self.extensions.command_spec.minimum,
            .deselect => self.has_selection,
            .pen_previous => self.pen_page > 0,
            .pen_next => self.pen_page * 3 < self.penCount(),
            .pen => |index| if (self.penAt(index)) |pen| pen.plugin[0] == 0 or std.mem.eql(u8, std.mem.sliceTo(&pen.plugin, 0), self.pluginName()) else self.extensions.brush != null,
            .add_color => self.favorites.len < self.favorites.colors.len,
            .remove_color => std.mem.findScalar(u32, self.favorites.colors[0..self.favorites.len], self.color) != null,
            .backup => |dialog| dialog != .export_palette or self.favorites.len > 0,
            .previous_layer => self.previous_layer != null,
            .layer_page => |next| if (next) self.layer_page + 1 < self.pageCount() else self.layer_page > 0,
            .delete_layer => self.layer_count > 1 and !self.layer_joined,
            .next_layer => self.next_layer != null,
            .merge_up => self.can_join_up,
            .merge_down => self.can_join_down,
            .split_layer => self.layer_joined,
            .delete_frame, .playback => self.frame_count > 1,
            else => true,
        };
    }

    fn stopPlayback(self: *App) void {
        if (self.playback_at == null) return;
        self.playback_at = null;
        if (self.onion_enabled) self.refresh();
    }

    fn selectFrame(self: *App, frame: usize) void {
        if (frame == self.active_frame) return;
        var buffer: [80]u8 = undefined;
        const json = std.fmt.bufPrint(&buffer, "{{\"op\":\"select_frame\",\"index\":{d}}}", .{frame}) catch unreachable;
        if (self.check(api.pz_apply(self.context, json.ptr, json.len, null, 0))) self.refresh();
    }

    pub fn rightDown(self: *App, control: bool, horizontal: i32, vertical: i32) void {
        if (self.panning or self.dragging or self.dialog != .none or self.radial_open or self.color_drag != null) return;
        const controls = self.dockControls();
        if (controls.hit(horizontal, vertical)) |action| {
            if (action == .panel and action.panel == .layers) self.showPersistentPanel(.layers);
            return;
        }
        if (self.panelAt(horizontal, vertical) == .colors or vertical < self.canvasTop()) {
            const colors = if (vertical < self.canvasTop()) self.toolbar() else self.controlsFor(.colors, self.boundsFor(.colors).?);
            if (colors.hit(horizontal, vertical)) |action| {
                if (action == .swatch) {
                    self.editColor(true);
                    self.activate(action);
                }
            }
            return;
        }
        if (!self.overWorkspace(horizontal, vertical) or self.tool == .wand) return;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        self.endHexEdit();
        self.canvasDown(true, control, horizontal, vertical);
    }

    fn toolDiameter(self: *const App) f64 {
        return if (self.tool == .pencil) self.pencil_diameter else self.diameter;
    }

    fn changeDiameter(self: *App, delta: f64) void {
        const diameter = if (self.tool == .pencil) &self.pencil_diameter else &self.diameter;
        diameter.* = std.math.clamp(diameter.* + delta, 1, 256);
    }

    fn pluginName(self: *const App) []const u8 {
        const extension = self.extensions.brush orelse return "";
        return extension.descriptor.name.?[0..extension.descriptor.name_length];
    }

    fn usingPlugin(self: *const App) bool {
        return self.plugin_selected and self.extensions.brush != null;
    }

    fn firstImport(self: *const App) usize {
        return brushes.specials.len + @as(usize, @intFromBool(self.extensions.brush != null));
    }

    fn penCount(self: *const App) usize {
        return self.firstImport() + self.case.pens.items.len;
    }

    fn penAt(self: *const App, index: usize) ?*const brushes.Pen {
        if (index < brushes.specials.len) return &brushes.specials[index];
        if (index < self.firstImport()) return null;
        return &self.case.pens.items[index - self.firstImport()];
    }

    fn penLabel(self: *const App, canvas: anytype, index: usize) []const u8 {
        if (index < special_labels.len) return canvas.labelText(self.text(special_labels[index]), Catalog.english(special_labels[index]));
        const name = if (self.penAt(index)) |pen| pen.name() else self.pluginName();
        return canvas.labelText(name, Catalog.english(.tool_brush));
    }

    fn selectPen(self: *App, index: usize) void {
        self.pen_page = 1 + index / 3;
        self.pen_index = index;
        self.plugin_selected = true;
        if (self.penAt(index)) |pen| {
            self.preset = @fromBackingInt(@intCast(pen.shape));
            self.diameter = @floatFromInt(pen.diameter);
            self.plugin_selected = pen.plugin[0] != 0;
        }
    }

    fn beginStroke(self: *App) c_int {
        if (self.tool == .brush) if (self.pen_index) |index| {
            if (self.penAt(index)) |pen| {
                if (pen.textured != 0) return api.pz_stroke_begin_tip(self.context, self.stroke_color, self.diameter, &pen.tip, pen.tip.len, pen.spacing());
            }
        };
        const result = api.pz_stroke_begin_styled(self.context, self.stroke_color, self.toolDiameter(), self.strokeStyle());
        if (result == 0) return 0;
        const hardness = @as(f64, @floatFromInt(self.parameters[1])) / 100 * (if (self.preset == .soft or self.tool == .tone) @as(f64, 0.15) else 1);
        return api.pz_stroke_parameters(self.context, hardness, self.parameters[3], @as(f64, @floatFromInt(self.parameters[4])) / 255);
    }

    fn strokeStyle(self: *const App) c_int {
        return switch (self.tool) {
            .pencil => api.PZ_PENCIL,
            .eraser => api.PZ_ERASER,
            .tone => if (self.stroke_right) api.PZ_BURN else api.PZ_DODGE,
            .brush => switch (self.preset) {
                .round => api.PZ_ROUND,
                .soft => api.PZ_SOFT,
                .flat => api.PZ_FLAT,
            },
            else => unreachable,
        };
    }

    fn appendStroke(self: *App, horizontal: i32, vertical: i32) bool {
        const canvas_x: i32 = self.imageLeft() + @as(i32, @intFromFloat(self.pan_x));
        const canvas_y: i32 = self.imageTop() + @as(i32, @intFromFloat(self.pan_y));
        const x = (@as(f64, @floatFromInt(horizontal - canvas_x)) + 0.5) / self.zoom;
        const y = (@as(f64, @floatFromInt(vertical - canvas_y)) + 0.5) / self.zoom;
        var samples: [16]api.pz_stroke_sample = undefined;
        var point: api.pz_stroke_sample = .{
            .horizontal = if (self.tool == .pencil) @floor(x) + 0.5 else x,
            .vertical = if (self.tool == .pencil) @floor(y) + 0.5 else y,
            .pressure = if (self.tool == .pencil) 1 else self.pointer_pressure,
        };
        if (self.tool == .brush) if (self.extensions.stroke_filter) |filter| {
            const previous = self.stroke_input_state.raw orelse point;
            const raw: plugin_abi.StrokePoint = .{ .x = x, .y = y, .pressure = point.pressure };
            const result = filter.filterStroke(.{
                .point = raw,
                .previous = .{ .x = previous.horizontal, .y = previous.vertical, .pressure = previous.pressure },
                .first = @intFromBool(self.stroke_input_state.raw == null),
            }) catch raw;
            point = .{ .horizontal = result.x, .vertical = result.y, .pressure = result.pressure };
        };
        return self.paintSamples(self.stroke_input_state.append(point, &samples));
    }

    fn paintSamples(self: *App, samples: []const api.pz_stroke_sample) bool {
        if (samples.len == 0) return true;
        var adjusted: [16]api.pz_stroke_sample = undefined;
        var input = samples;
        if (self.tool == .brush and self.plugin_selected) if (self.extensions.brush) |brush| {
            const hardness: f32 = if (self.preset == .soft) 0.15 else 1;
            const diameter: f32 = @floatCast(self.toolDiameter());
            for (samples, adjusted[0..samples.len]) |sample, *output| {
                const result = brush.brushSample(.{ .x = @floatCast(sample.horizontal), .y = @floatCast(sample.vertical), .pressure = @floatCast(sample.pressure), .diameter = diameter, .hardness = hardness }) catch |err| {
                    self.cancelStroke();
                    self.tell(@errorName(err));
                    return false;
                };
                output.* = sample;
                output.pressure = result.coverage;
            }
            input = adjusted[0..samples.len];
        };
        if (!self.check(api.pz_stroke_points(self.context, input.ptr, input.len)) or !self.updateStrokePreview()) {
            const message = self.status;
            const length = self.status_len;
            self.cancelStroke();
            self.tell(message[0..length]);
            return false;
        }
        return true;
    }

    pub fn down(self: *App, horizontal: i32, vertical: i32) void {
        self.pointerDown(false, horizontal, vertical);
    }

    pub fn tabletDown(self: *App, control: bool, barrel: bool, eraser: bool, pressure: f64, horizontal: i32, vertical: i32) void {
        if (self.dragging) return;
        self.pointer_pressure = std.math.clamp(pressure, 0, 1);
        self.tablet_right = barrel and self.tablet_button == .secondary and !eraser;
        if (self.dialog != .none) return;
        if (barrel and self.tablet_button == .undo and !eraser) {
            self.activate(.undo);
            return;
        }
        if ((eraser or (barrel and self.tablet_button == .eraser)) and !self.panelContains(horizontal, vertical) and vertical >= self.canvasTop() and vertical < self.canvasBottom()) {
            self.tablet_tool = self.tool;
            self.tool = .eraser;
        }
        if (self.tablet_right) self.rightDown(control, horizontal, vertical) else self.pointerDown(control, horizontal, vertical);
    }

    pub fn tabletMove(self: *App, control: bool, pressure: f64, horizontal: i32, vertical: i32) void {
        self.pointer_pressure = std.math.clamp(pressure, 0, 1);
        self.pointerMotion(control, horizontal, vertical);
    }

    pub fn tabletUp(self: *App, horizontal: i32, vertical: i32) void {
        self.buttonUp(self.tablet_right, horizontal, vertical);
        self.pointer_pressure = 1;
        if (self.tablet_tool) |tool| self.tool = tool;
        self.tablet_tool = null;
    }

    fn batchLayers(self: *App, action: Action) void {
        const single = [_]usize{self.active_layer};
        const indices = if (self.selected_layers.items.len > 0) self.selected_layers.items else &single;
        const json = std.json.Stringify.valueAlloc(allocator, .{
            .op = if (action == .layer_group) "group_layers" else "layer_batch",
            .indices = indices,
            .visible = if (action == .layer_visibility) @as(?bool, !self.layer_visible) else null,
            .locked = if (action == .layer_lock) @as(?bool, !self.layer_locked) else null,
            .clipping = if (action == .layer_clip) @as(?bool, !self.layer_clipping) else null,
            .ungroup = action == .layer_ungroup,
        }, .{}) catch return;
        defer allocator.free(json);
        self.command(json);
        if (action == .layer_group or action == .layer_ungroup) self.selected_layers.clearRetainingCapacity();
    }

    pub fn pointerDown(self: *App, control: bool, horizontal: i32, vertical: i32) void {
        if (self.dialog != .none or self.dragging or self.radial_open or self.panning or self.color_drag != null) return;
        self.pressed_control = null;
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        const hit_panel = self.panelAt(horizontal, vertical);
        if (hit_panel != .none) {
            const bounds = self.boundsFor(hit_panel).?;
            self.showPanel(hit_panel);
            if (self.panel == .colors) {
                if (PaletteLayout.init(bounds)) |layout| {
                    const disc: picker.Disc = .{ .bounds = layout.disc };
                    if (!layout.compact or !self.compact_channels) {
                        if (disc.contains(horizontal, vertical) or disc.marker(self.hsv).contains(horizontal, vertical)) {
                            self.color_drag = .disc;
                        } else if ((picker.Value{ .bounds = layout.value, .hsv = self.hsv }).marker().contains(horizontal, vertical) or layout.value.contains(horizontal, vertical)) {
                            self.color_drag = .value;
                        }
                    }
                    if (!layout.compact or self.compact_channels) {
                        for (layout.channels, 0..) |row, index| {
                            if (row.contains(horizontal, vertical) and horizontal < row.right() - 46) self.color_drag = .{ .channel = index };
                        }
                    }
                    if (self.color_drag != null) {
                        self.endHexEdit();
                        self.panel_close_at = null;
                        self.pickColor(horizontal, vertical);
                        return;
                    }
                }
            }
            const controls = self.panelControls(bounds);
            if (hit_panel == .layers) if (controls.hit(horizontal, vertical)) |action| {
                if (action == .layer_row) {
                    const index = self.rows[action.layer_row].index;
                    if (control) {
                        if (self.selected_layers.items.len == 0) {
                            if (index == self.active_layer) return;
                            self.selected_layers.appendSlice(allocator, &.{ self.active_layer, index }) catch return;
                            return;
                        }
                        if (std.mem.findScalar(usize, self.selected_layers.items, index)) |selected_index| {
                            _ = self.selected_layers.orderedRemove(selected_index);
                            if (index == self.active_layer and self.selected_layers.items.len > 0) {
                                const next = self.selected_layers.items[0];
                                self.setActiveLayer(next);
                                if (self.active_layer != next) self.selected_layers.clearRetainingCapacity();
                            }
                        } else self.selected_layers.append(allocator, index) catch {};
                        return;
                    }
                    _ = self.pressControl(controls, horizontal, vertical);
                    self.layer_drag = .{ .index = index, .x = horizontal, .y = vertical };
                    return;
                }
            };
            _ = self.pressControl(controls, horizontal, vertical);
            return;
        }
        self.endHexEdit();
        const toolbar_controls = self.toolbar();
        if (self.pressControl(toolbar_controls, horizontal, vertical)) return;
        const dock = self.dockControls();
        if (self.pressControl(dock, horizontal, vertical)) return;
        self.canvasDown(false, control, horizontal, vertical);
    }

    fn canvasDown(self: *App, right_button: bool, control: bool, horizontal: i32, vertical: i32) void {
        if (!self.panel_pinned and !self.panel_hold) self.closePanel();
        if (!self.documentClip().contains(horizontal, vertical)) return;
        self.stopPlayback();
        const point = self.position(horizontal, vertical);
        if (point.x < 0 or point.y < 0 or point.x >= self.image_width or point.y >= self.image_height) return;
        if (self.tool == .eyedropper) {
            var rgba: u32 = undefined;
            const sample = if (control) &api.pz_sample_rgba else &api.pz_sample_active_rgba;
            if (self.check(sample(self.context, point.x, point.y, &rgba))) {
                self.editColor(right_button);
                self.setColor(rgba);
                var label: [9]u8 = undefined;
                self.tell(self.hexLabel(&label));
            }
            return;
        }
        if (self.tool == .wand) {
            var buffer: [160]u8 = undefined;
            self.command(std.fmt.bufPrint(&buffer, "{{\"op\":\"select_wand\",\"sample_merged\":{},\"horizontal\":{d},\"vertical\":{d},\"tolerance\":{d}}}", .{ control, point.x, point.y, self.parameters[2] }) catch unreachable);
            return;
        }
        self.stroke_color = self.mouseColor(right_button);
        self.stroke_color = (self.stroke_color & 0xffffff00) | ((self.stroke_color & 255) * self.parameters[0] / 100);
        self.stroke_right = right_button;
        self.start_x = point.x;
        self.start_y = point.y;
        self.last_x = point.x;
        self.last_y = point.y;
        self.dragging = true;
        if (self.tool.freehand()) {
            self.stroke_input_state = .{ .mode = if (self.tool == .brush or self.tool == .tone) self.path_mode else .direct, .zoom = self.zoom };
            if (!self.check(self.beginStroke())) {
                self.dragging = false;
                return;
            }
            _ = self.appendStroke(horizontal, vertical);
        } else if (self.tool == .fill) self.buttonUp(right_button, horizontal, vertical);
    }

    pub fn dialogClick(self: *App, canvas: anytype, horizontal: i32, vertical: i32) void {
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        if (self.dialog == .market) {
            if (self.market.click(self, canvas, horizontal, vertical)) self.cancelDialog();
            return;
        }
        const message = self.dialogMessage();
        const layout = self.dialogLayout(canvas, canvas.labelText(self.text(message), Catalog.english(message)));
        if (!self.dialogVisible(layout)) return;
        if (self.dialog == .save and self.save_as) {
            if (self.format_menu) {
                self.format_menu = false;
                for (std.enums.values(SaveFormat)) |format| {
                    if (format == .plugin and self.extensions.image_format == null) continue;
                    if (layout.formatItem(format).contains(horizontal, vertical)) return self.chooseFormat(format);
                }
                return;
            }
            for (layout.options(), 0..) |area, index| {
                if (!area.contains(horizontal, vertical)) continue;
                self.pressed_control = area;
                self.dialog_error = null;
                switch (index) {
                    0, 1 => self.layer_only = index == 1,
                    2 => self.format_menu = true,
                    3 => {
                        self.default_format = self.pathFormat(self.path.items) orelse {
                            self.dialog_error = .dialog_extension_required;
                            return;
                        };
                        self.default_suffix = @splat(0);
                        if (self.default_format == .plugin) @memcpy(self.default_suffix[0..self.extensions.format.length], self.extensions.format.name());
                    },
                    else => unreachable,
                }
                return;
            }
        }
        if (layout.cancel.contains(horizontal, vertical)) self.cancelDialog() else if (layout.accept.contains(horizontal, vertical)) self.acceptDialog();
    }

    pub fn move(self: *App, horizontal: i32, vertical: i32) bool {
        if (self.panning) {
            self.pan_x += @floatFromInt(horizontal - self.pointer_x);
            self.pan_y += @floatFromInt(vertical - self.pointer_y);
            self.pointer_x = horizontal;
            self.pointer_y = vertical;
            if (self.view != null) self.refreshImage();
            return true;
        }
        self.pointer_x = horizontal;
        self.pointer_y = vertical;
        if (self.layer_drag != null) return true;
        if (self.color_drag != null) {
            self.pickColor(horizontal, vertical);
            return true;
        }
        if (self.radial_open) return true;
        if (!self.dragging) {
            if (self.dialog == .none and !self.hex_editing) {
                const toolbar_controls = self.toolbar();
                if (toolbar_controls.hit(horizontal, vertical)) |action| {
                    if (action == .panel and self.boundsFor(action.panel) == null) self.showPanel(action.panel);
                }
                self.updatePanelDismissal(horizontal, vertical, self.nowMs());
            }
            return true;
        }
        if (self.tool.freehand()) return self.appendStroke(horizontal, vertical);
        const point = self.position(horizontal, vertical);
        self.last_x = point.x;
        self.last_y = point.y;
        return true;
    }

    pub fn up(self: *App, horizontal: i32, vertical: i32) void {
        self.buttonUp(false, horizontal, vertical);
    }

    pub fn buttonUp(self: *App, right_button: bool, horizontal: i32, vertical: i32) void {
        if (!right_button) if (self.layer_drag) |drag| {
            self.layer_drag = null;
            if (@abs(horizontal - drag.x) + @abs(vertical - drag.y) >= 6) if (self.boundsFor(.layers)) |bounds| {
                if (self.controlsFor(.layers, bounds).hit(horizontal, vertical)) |action| {
                    if (action == .layer_row) {
                        var buffer: [128]u8 = undefined;
                        self.command(std.fmt.bufPrint(&buffer, "{{\"op\":\"move_layer\",\"index\":{d},\"destination\":{d}}}", .{ drag.index, self.rows[action.layer_row].index }) catch unreachable);
                    }
                }
            };
            return;
        };
        if (!right_button) self.pressed_control = null;
        if (self.color_drag != null) {
            if (right_button) return;
            _ = self.move(horizontal, vertical);
            self.color_drag = null;
            self.updatePanelDismissal(horizontal, vertical, self.nowMs());
            return;
        }
        if (!self.dragging or self.stroke_right != right_button) return;
        if (!self.move(horizontal, vertical)) return;
        if (self.tool.freehand()) {
            var samples: [16]api.pz_stroke_sample = undefined;
            if (!self.paintSamples(self.stroke_input_state.finish(&samples))) return;
            self.dragging = false;
            if (self.check(api.pz_stroke_end(self.context, 1))) {
                self.dirty = true;
                self.rows[self.active_row].refresh(self.context);
                self.history.stale = true;
                self.recoverChanged();
            } else self.refresh();
        } else {
            self.dragging = false;
            var buffer: [512]u8 = undefined;
            const json = if (self.tool == .line)
                std.fmt.bufPrint(&buffer, "{{\"op\":\"line\",\"points\":[{{\"horizontal\":{d},\"vertical\":{d},\"pressure\":1}},{{\"horizontal\":{d},\"vertical\":{d},\"pressure\":1}}],\"diameter\":{d},\"color\":\"#{x:0>8}\"}}", .{ self.start_x, self.start_y, self.last_x, self.last_y, self.diameter, self.stroke_color }) catch unreachable
            else blk: {
                const left = @min(self.start_x, self.last_x);
                const top = @min(self.start_y, self.last_y);
                const right = @max(self.start_x, self.last_x) + 1;
                const bottom = @max(self.start_y, self.last_y) + 1;
                break :blk std.fmt.bufPrint(&buffer, "{{\"op\":\"{s}\",\"horizontal\":{d},\"vertical\":{d},\"right\":{d},\"bottom\":{d},\"diameter\":{d},\"color\":\"#{x:0>8}\"}}", .{ if (self.tool == .fill) "flood" else @tagName(self.tool), left, top, right, bottom, self.diameter, self.stroke_color }) catch unreachable;
            };
            self.command(json);
        }
    }

    pub fn cancelStroke(self: *App) void {
        self.pointer_pressure = 1;
        defer {
            if (self.tablet_tool) |tool| self.tool = tool;
            self.tablet_tool = null;
        }
        self.focused = null;
        self.layer_drag = null;
        self.pressed_control = null;
        self.panning = false;
        self.color_drag = null;
        if (self.radial_open) self.updatePanelDismissal(self.pointer_x, self.pointer_y, self.nowMs());
        self.radial_open = false;
        self.radial_keyboard = null;
        if (!self.dragging) return;
        self.dragging = false;
        if (self.tool.freehand()) {
            _ = api.pz_stroke_end(self.context, 0);
            self.refresh();
        }
    }

    fn selectLayer(self: *App, next: bool) void {
        self.selectLayerIndex((if (next) self.next_layer else self.previous_layer) orelse return);
    }

    fn selectLayerIndex(self: *App, index: usize) void {
        self.selected_layers.clearRetainingCapacity();
        self.setActiveLayer(index);
    }

    fn setActiveLayer(self: *App, index: usize) void {
        self.stopPlayback();
        self.cancelStroke();
        var buffer: [80]u8 = undefined;
        const json = std.fmt.bufPrint(&buffer, "{{\"op\":\"layer\",\"index\":{d}}}", .{index}) catch unreachable;
        if (self.check(api.pz_apply(self.context, json.ptr, json.len, null, 0))) self.refresh();
    }

    fn newDocument(self: *App) void {
        self.stopPlayback();
        self.cancelStroke();
        if (self.dirty) {
            self.dialog_error = null;
            self.dialog = .confirm_new;
            return;
        }
        self.history = .{};
        self.command("{\"op\":\"new\",\"width\":800,\"height\":600}");
        self.dirty = false;
        self.save_path.clearRetainingCapacity();
        self.source_path.clearRetainingCapacity();
        if (self.recovery) |*store| if (!store.previous) store.discard(self.io) catch {
            self.status_key = .recovery_failed;
        };
        self.pan_x = 0;
        self.pan_y = 0;
    }

    fn openDialog(self: *App) void {
        self.stopPlayback();
        self.cancelStroke();
        self.dialog_error = null;
        self.dialog = if (self.dirty) .confirm_open else .open;
        self.path.clearRetainingCapacity();
    }

    fn saveProject(self: *App) void {
        self.saveDialog(false);
        if (self.save_path.items.len != 0 and self.dialog_error == null) self.acceptDialog();
    }

    fn saveDialog(self: *App, as_copy: bool) void {
        self.stopPlayback();
        self.cancelStroke();
        self.dialog_error = null;
        self.dialog = .save;
        self.save_as = as_copy;
        self.layer_only = false;
        self.path.clearRetainingCapacity();
        const saved = if (self.save_path.items.len > 0) self.save_path.items else self.source_path.items;
        if (!as_copy and self.save_path.items.len > 0) {
            self.path.appendSlice(allocator, saved) catch {
                self.dialog_error = .dialog_save_failed;
            };
            return;
        }
        const stem = if (saved.len == 0) "untitled" else saved[0 .. saved.len - std.fs.path.extension(saved).len];
        const format: SaveFormat = if (as_copy) self.preferredFormat() else .pzdoc;
        self.path.print(allocator, "{s}{s}.{s}", .{ stem, if (as_copy and saved.len != 0) "-copy" else "", self.formatName(format) }) catch {
            self.dialog_error = .dialog_save_failed;
        };
    }

    fn pathFormat(self: *const App, path: []const u8) ?SaveFormat {
        const extension = std.fs.path.extension(path);
        if (self.extensions.image_format != null and extension.len > 1 and std.ascii.eqlIgnoreCase(extension[1..], self.extensions.format.name())) return .plugin;
        return SaveFormat.fromPath(path);
    }

    fn preferredFormat(self: *const App) SaveFormat {
        if (self.default_format != .plugin) return self.default_format;
        if (self.extensions.image_format == null or !std.ascii.eqlIgnoreCase(std.mem.sliceTo(&self.default_suffix, 0), self.extensions.format.name())) return .png;
        return .plugin;
    }

    fn formatName(self: *const App, format: SaveFormat) []const u8 {
        return if (format == .plugin) self.extensions.format.name() else @tagName(format);
    }

    fn chooseFormat(self: *App, next: SaveFormat) void {
        const suffix = self.formatName(next);
        const length = self.path.items.len - std.fs.path.extension(self.path.items).len;
        self.path.ensureTotalCapacity(allocator, length + 1 + suffix.len) catch return;
        self.path.shrinkRetainingCapacity(length);
        self.path.appendAssumeCapacity('.');
        self.path.appendSliceAssumeCapacity(suffix);
        self.dialog_error = null;
    }

    fn exportDialog(self: *App, mp4: bool) void {
        self.stopPlayback();
        self.cancelStroke();
        self.dialog_error = null;
        self.dialog = if (mp4) .export_mp4 else .export_gif;
        self.path.clearRetainingCapacity();
        const stem = if (self.save_path.items.len != 0) std.fs.path.stem(self.save_path.items) else "untitled";
        self.path.appendSlice(allocator, stem) catch return;
        self.path.appendSlice(allocator, if (mp4) ".mp4" else ".gif") catch {};
    }

    fn load(self: *App, path: []const u8) !void {
        const data = try std.Io.Dir.cwd().readFileAlloc(self.io, path, allocator, .limited(512 * 1024 * 1024));
        defer allocator.free(data);
        const project = std.mem.startsWith(u8, data, "PZDOC") and SaveFormat.fromPath(path) == .pzdoc;
        const target = if (project) &self.save_path else &self.source_path;
        try target.ensureTotalCapacity(allocator, path.len);
        const converted = if (self.pathFormat(path) == .plugin) blk: {
            if (self.export_job) |job| if (job.codec != null) return error.ExportAlreadyRunning;
            break :blk try self.extensions.image_format.?.convertImage(allocator, false, data);
        } else null;
        defer if (converted) |bytes| allocator.free(bytes);
        const input = converted orelse data;
        if (api.pz_open(self.context, input.ptr, input.len, 0) == 0) return error.OpenFailed;
        self.selected_layers.clearRetainingCapacity();
        if (self.recovery) |*store| if (!store.previous) store.discard(self.io) catch {
            self.status_key = .recovery_failed;
        };
        self.history = .{};
        self.save_path.clearRetainingCapacity();
        self.source_path.clearRetainingCapacity();
        target.appendSliceAssumeCapacity(path);
        self.dirty = false;
        self.pan_x = 0;
        self.pan_y = 0;
        self.refresh();
        if (self.frame_count > 1) self.timeline_open = true;
        self.status_key = .status_opened;
    }

    fn matchesFile(self: *App, other: []const u8) !bool {
        if (other.len == 0) return false;
        if (std.mem.eql(u8, self.path.items, other)) return true;
        const folder = std.Io.Dir.cwd();
        const destination = folder.statFile(self.io, self.path.items, .{}) catch |err| return if (err == error.FileNotFound) false else err;
        const original = folder.statFile(self.io, other, .{}) catch |err| return if (err == error.FileNotFound) false else err;
        return destination.inode == original.inode;
    }

    fn save(self: *App, overwrite: bool) !void {
        const extension = std.fs.path.extension(self.path.items);
        if (extension.len < 2) return error.MissingExtension;
        const layer = self.dialog == .save and self.save_as and self.layer_only;
        const project = !layer and SaveFormat.fromPath(self.path.items) == .pzdoc;
        if (self.dialog == .save and !self.save_as and !project) return error.ProjectOnly;
        if (try self.matchesFile(self.source_path.items) or (!project and try self.matchesFile(self.save_path.items))) return error.ProtectedSource;
        if (project) try self.save_path.ensureTotalCapacity(allocator, self.path.items.len);
        if (self.dialog == .export_gif and !std.ascii.eqlIgnoreCase(extension, ".gif")) return error.MissingExtension;
        if (self.dialog == .export_mp4 and !std.ascii.eqlIgnoreCase(extension, ".mp4")) return error.MissingExtension;
        const replace = overwrite or (self.dialog == .save and !self.save_as and std.mem.eql(u8, self.path.items, self.save_path.items));
        if (!replace) {
            if (std.Io.Dir.cwd().statFile(self.io, self.path.items, .{})) |_| return error.ConfirmReplace else |err| if (err != error.FileNotFound) return err;
        }
        const codec = if (self.pathFormat(self.path.items) == .plugin) self.extensions.image_format else null;
        const encoder = if (!project and std.ascii.eqlIgnoreCase(extension[1..], self.video_extension)) self.extensions.video_encoder else null;
        if (encoder != null and layer) return error.LayerVideoUnsupported;
        if (self.background_exports and !project) {
            if (self.export_job != null) return error.ExportAlreadyRunning;
            self.export_job = try ExportJob.start(self.io, self.context, self.path.items, self.frame_delays[0..self.frame_count], layer, replace, codec, encoder);
            self.status_key = .export_running;
            return;
        }
        if (encoder) |plugin| {
            motion.exportWithPlugin(self.io, allocator, self.context, self.path.items, self.frame_delays[0..self.frame_count], self.video_extension, plugin, replace, null) catch |err| return if (err == error.PathAlreadyExists) error.ConfirmReplace else err;
        } else if (!layer and std.ascii.eqlIgnoreCase(extension, ".mp4")) {
            motion.exportMp4(self.io, allocator, self.context, self.path.items, self.frame_delays[0..self.frame_count], replace) catch |err| return if (err == error.PathAlreadyExists) error.ConfirmReplace else err;
        } else {
            ExportJob.writeImage(self.io, self.context, self.path.items, layer, replace, codec, null) catch |err| return if (err == error.PathAlreadyExists) error.ConfirmReplace else err;
        }
        if (project) {
            self.save_path.clearRetainingCapacity();
            self.save_path.appendSliceAssumeCapacity(self.path.items);
            self.dirty = false;
            if (self.recovery) |*store| try store.discard(self.io);
            self.status_key = .status_saved;
        } else self.status_key = .status_exported;
    }

    pub fn close(self: *App) void {
        self.stopPlayback();
        self.cancelStroke();
        self.dialog_error = null;
        if (self.dirty) self.dialog = .confirm_quit else self.quit = true;
    }

    fn settings(self: *const App) ![]u8 {
        var fixed: [panels.len]bool = undefined;
        var opened: [panels.len]bool = undefined;
        for (panels, 0..) |panel, index| {
            fixed[index] = self.isPinned(panel);
            opened[index] = self.parked.contains(panel) or (self.panel == panel and self.panel_hold);
        }
        return std.json.Stringify.valueAlloc(allocator, Settings{
            .version = 1,
            .default_format = self.default_format,
            .default_suffix = self.default_suffix,
            .tool_keys = self.tool_keys,
            .parameters = self.parameters,
            .tablet_button = self.tablet_button,
            .tool = self.tool,
            .color = self.mouseColor(false),
            .secondary_color = self.mouseColor(true),
            .editing_right = self.editing_right,
            .color_mode = self.color_mode,
            .diameter = self.diameter,
            .pencil_diameter = self.pencil_diameter,
            .preset = self.preset,
            .path_mode = self.path_mode,
            .mode = self.mode,
            .zoom = self.zoom,
            .radial_trigger = self.radial_trigger,
            .timeline_open = self.timeline_open,
            .onion_enabled = self.onion_enabled,
            .pinned = fixed,
            .opened = opened,
            .favorites = self.favorites,
        }, .{});
    }

    fn restoreSettings(self: *App, bytes: []const u8) !void {
        const parsed = try std.json.parseFromSlice(Settings, allocator, bytes, .{});
        defer parsed.deinit();
        const value = parsed.value;
        if (value.version != 1 or value.favorites.len > value.favorites.colors.len) return error.InvalidSettings;
        for ([_]f64{ value.diameter, value.pencil_diameter }) |size| if (!(size >= 1 and size <= 256)) return error.InvalidSettings;
        if (!(value.zoom >= 0.125 and value.zoom <= 8)) return error.InvalidSettings;
        for (value.tool_keys, 0..) |code, index| {
            if (code < 'A' or code > 'Z' or std.mem.findScalar(u32, value.tool_keys[0..index], code) != null) return error.InvalidSettings;
        }
        for (value.parameters, 0..) |parameter, index| if (parameter > (if (index == 2 or index == 4) @as(u16, 255) else if (index == 3) @as(u16, 1000) else 100) or (index == 3 and parameter == 0)) return error.InvalidSettings;
        self.tool_keys = value.tool_keys;
        self.parameters = value.parameters;
        self.tablet_button = value.tablet_button;
        var favorites: preferences.Swatches = .{};
        for (value.favorites.colors[0..value.favorites.len]) |color| _ = try favorites.add(color);
        self.tool = value.tool;
        self.default_format = value.default_format;
        self.default_suffix = value.default_suffix;
        self.editing_right = false;
        self.hsv = .{};
        self.setColor(value.color);
        self.other_color = value.secondary_color;
        self.other_hsv = picker.Hsv.fromColor(self.other_color, .{});
        self.editColor(value.editing_right);
        self.color_mode = value.color_mode;
        self.compact_channels = false;
        self.diameter = value.diameter;
        self.pencil_diameter = value.pencil_diameter;
        self.preset = value.preset;
        self.pen_index = null;
        self.pen_page = 0;
        self.path_mode = value.path_mode;
        self.mode = value.mode;
        self.zoom = value.zoom;
        self.radial_trigger = value.radial_trigger;
        self.timeline_open = value.timeline_open;
        self.onion_enabled = value.onion_enabled;
        self.favorites = favorites;
        self.favorite_row = 0;
        self.closePanel();
        self.parked = .empty;
        self.pinned = .empty;
        for (panels, value.pinned, value.opened) |panel, fixed, opened| {
            if (fixed or opened) self.parked.insert(panel);
            if (fixed) self.pinned.insert(panel);
        }
        self.refresh();
    }

    fn saveSettings(self: *App, path: []const u8) !void {
        const data = try self.settings();
        defer allocator.free(data);
        try preferences.write(self.io, path, data);
    }

    fn passwordField(self: *const App) bool {
        return self.dialog == .unlock or self.dialog == .encrypt;
    }

    fn transfer(self: *App) !void {
        const path = self.path.items;
        const password = self.password[0..self.password_len];
        switch (self.dialog) {
            .import_palette => {
                const bytes = try preferences.read(self.io, path);
                defer allocator.free(bytes);
                self.favorites = try preferences.Swatches.parse(bytes);
                self.favorite_row = 0;
            },
            .export_palette => {
                const bytes = try self.favorites.encode();
                defer allocator.free(bytes);
                try preferences.write(self.io, path, bytes);
            },
            .unlock => {
                const bytes = try preferences.read(self.io, path);
                defer allocator.free(bytes);
                const plain = try preferences.unseal(self.io, password, bytes);
                defer allocator.free(plain);
                try self.restoreSettings(plain);
            },
            .encrypt => {
                const data = try self.settings();
                defer allocator.free(data);
                const bytes = try preferences.seal(self.io, password, data);
                defer allocator.free(bytes);
                try preferences.write(self.io, path, bytes);
            },
            else => unreachable,
        }
    }

    fn clearPassword(self: *App) void {
        std.crypto.secureZero(u8, &self.password);
        self.password_len = 0;
    }

    fn cancelDialog(self: *App) void {
        if (self.dialog == .recovery) if (self.recovery) |*store| {
            store.discard(self.io) catch {
                self.dialog_error = .backup_failed;
                return;
            };
        };
        self.format_menu = false;
        self.clearPassword();
        self.dialog = .none;
        self.dialog_error = null;
    }

    fn acceptDialog(self: *App) void {
        const overwrite = self.dialog_error == .confirm_replace;
        self.dialog_error = null;
        switch (self.dialog) {
            .recovery => {
                const store = if (self.recovery) |*value| value else return;
                const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, store.path, allocator, .limited(512 * 1024 * 1024)) catch {
                    self.dialog_error = .dialog_open_failed;
                    return;
                };
                defer allocator.free(bytes);
                if (!self.check(api.pz_open(self.context, bytes.ptr, bytes.len, 0))) return;
                store.previous = false;
                self.path.clearRetainingCapacity();
                self.save_path.clearRetainingCapacity();
                self.source_path.clearRetainingCapacity();
                self.selected_layers.clearRetainingCapacity();
                self.dirty = true;
                self.history = .{};
                self.refresh();
                self.dialog = .none;
            },
            .import_brushes => {
                const first = self.case.importPath(self.io, std.mem.trim(u8, self.path.items, "\"\r\n")) catch {
                    self.dialog_error = .brush_import_failed;
                    return;
                };
                const index = self.firstImport() + first;
                self.pen_page = 1 + index / 3;
                for (index..self.penCount()) |candidate| {
                    if (!self.available(.{ .pen = candidate })) continue;
                    self.selectPen(candidate);
                    break;
                }
                var report: [320]u8 = undefined;
                const message = std.fmt.bufPrint(&report, "{s}: {d}; {s}: {d}. {s}", .{
                    self.text(.brush_imported),                                                                      self.case.pens.items.len - first,
                    self.text(.brush_skipped),                                                                       self.case.skipped,
                    if (self.case.sampled_only) self.text(.brush_sampled_only) else self.text(.brush_native_import),
                }) catch self.text(.status_opened);
                self.tell(message);
                self.cancelDialog();
            },
            .import_settings, .export_settings => {
                if (self.path.items.len == 0) {
                    self.dialog_error = .dialog_file_missing;
                    return;
                }
                self.clearPassword();
                self.dialog = if (self.dialog == .import_settings) .unlock else .encrypt;
            },
            .unlock, .encrypt, .import_palette, .export_palette => {
                self.transfer() catch {
                    self.dialog_error = .backup_failed;
                    self.clearPassword();
                    return;
                };
                self.status_key = if (self.dialog == .unlock or self.dialog == .import_palette) .status_opened else .status_exported;
                self.cancelDialog();
            },
            .confirm_new => {
                self.dirty = false;
                self.cancelDialog();
                self.newDocument();
            },
            .confirm_open => self.dialog = .open,
            .confirm_quit => self.quit = true,
            .open => {
                if (self.path.items.len == 0) {
                    self.dialog_error = .dialog_file_missing;
                    return;
                }
                self.load(self.path.items) catch |err| {
                    self.dialog_error = if (err == error.FileNotFound) .dialog_file_missing else .dialog_open_failed;
                    return;
                };
                self.cancelDialog();
            },
            .save, .export_gif, .export_mp4 => {
                self.save(overwrite) catch |err| {
                    self.dialog_error = switch (err) {
                        error.ConfirmReplace => .confirm_replace,
                        error.MissingFfmpeg => .dialog_missing_ffmpeg,
                        error.Mp4EncodeFailed => .dialog_mp4_failed,
                        error.MissingExtension => .dialog_extension_required,
                        error.ProjectOnly => .save_project,
                        error.ProtectedSource => .protected_source,
                        else => .dialog_save_failed,
                    };
                    return;
                };
                self.cancelDialog();
            },
            .frame_duration => {
                const ms = std.fmt.parseInt(u32, self.path.items, 10) catch 0;
                if (ms < 10 or ms > 60000 or ms % 10 != 0) {
                    self.dialog_error = .dialog_invalid_duration;
                    return;
                }
                var buffer: [80]u8 = undefined;
                const json = std.fmt.bufPrint(&buffer, "{{\"op\":\"frame_delay\",\"delay\":{d}}}", .{ms / 10}) catch unreachable;
                self.command(json);
                self.cancelDialog();
            },
            .none, .market => {},
        }
    }

    pub fn clipboardReady(self: *const App) bool {
        return self.dialog == .none and !self.hex_editing and !self.dragging and !self.radial_open and !self.panning and self.color_drag == null;
    }

    pub fn copyImage(self: *App) ?[]const u8 {
        if (!self.clipboardReady() or !self.check(api.pz_copy_png(self.context))) return null;
        var length: usize = 0;
        const data = api.pz_result(self.context, &length) orelse return null;
        return data[0..length];
    }

    pub fn pasteImage(self: *App, data: []const u8) bool {
        if (!self.clipboardReady()) return false;
        self.stopPlayback();
        if (!self.check(api.pz_paste_image(self.context, data.ptr, data.len))) return false;
        self.dirty = true;
        self.refresh();
        self.status_key = .status_pasted;
        self.recoverChanged();
        return true;
    }

    pub fn focusTargets(self: *const App) FocusTargets {
        var targets: FocusTargets = .{};
        if (self.dialog != .none or self.radial_open) return targets;
        targets.append(self, self.toolbar(), .none);
        for (panels) |panel| if (self.boundsFor(panel)) |bounds| {
            if (bounds.width >= 74 and bounds.height >= 40) targets.append(self, self.controlsFor(panel, bounds), panel);
        };
        targets.append(self, self.dockControls(), .none);
        return targets;
    }

    pub fn focusName(self: *const App, item: Control, buffer: []u8) []const u8 {
        const fallback = self.text(.window_title);
        return switch (item.action) {
            .pin, .dismiss => std.fmt.bufPrint(buffer, "{s}: {s}", .{ self.text(panelTitle(item.owner)), self.text(if (item.action == .dismiss) .panel_close else if (item.icon == .unpin) .panel_unpin else .panel_pin) }) catch fallback,
            .smaller => self.text(.hud_size_down),
            .larger => self.text(.hud_size_up),
            .cycle_path => self.text(path_modes[@backingInt(self.path_mode)].hint),
            .pen => |index| if (index < special_labels.len) self.text(special_labels[index]) else if (self.penAt(index)) |pen| pen.name() else self.pluginName(),
            .layer_row => |slot| blk: {
                const row = &self.rows[slot];
                break :blk std.fmt.bufPrint(buffer, "{s} {d}: {s}", .{ self.text(.layer), row.index + 1, row.name[0..row.length] }) catch self.text(.layer);
            },
            .history_row => |index| blk: {
                const step = &self.history.steps[index];
                const label = if (step.label) |message| self.text(message) else std.mem.sliceTo(&step.fallback, 0);
                break :blk std.fmt.bufPrint(buffer, "{d}: {s}", .{ step.id, label }) catch self.text(.panel_history);
            },
            .parameter => |param| std.fmt.bufPrint(buffer, "{s}: {d} {s}", .{ self.text(parameterKey(param.kind)), self.parameters[@backingInt(param.kind)], if (param.increase) "+" else "-" }) catch fallback,
            .plugin_step => |increase| std.fmt.bufPrint(buffer, "{s}: {d} {s}", .{ self.text(.plugin_command), self.extensions.command_value, if (increase) "+" else "-" }) catch fallback,
            .color_mode => |mode| if (mode) |model| if (model == .rgb) "RGB" else "HSV" else "HEX",
            .channel => |channel| std.fmt.bufPrint(buffer, "{s}: {d}", .{ @tagName(channel), channel.read(self.color, self.hsv) }) catch fallback,
            .hex_edit => std.fmt.bufPrint(buffer, "HEX #{X:0>8}", .{self.color}) catch "HEX",
            .swatch => |index| std.fmt.bufPrint(buffer, "#{X:0>8}", .{self.swatchColor(index)}) catch fallback,
            .frame => |frame| if (item.label) |label| self.text(label) else std.fmt.bufPrint(buffer, "{s} {d}", .{ self.text(.timeline), frame + 1 }) catch fallback,
            else => if (item.label) |label| self.text(label) else fallback,
        };
    }

    pub const Field = struct { bounds: Rect, name: []const u8, protected: bool };

    pub fn focusField(self: *const App, canvas: anytype) ?Field {
        if (self.dialog == .market) {
            const bounds = self.market.tokenBounds(canvas.width, canvas.height) orelse return null;
            return .{ .bounds = bounds, .name = self.text(.market_token), .protected = true };
        }
        if (!self.dialogHasPath() or self.format_menu) return null;
        const message = self.dialogMessage();
        const layout = self.dialogLayout(canvas, canvas.labelText(self.text(message), Catalog.english(message)));
        if (!self.dialogVisible(layout)) return null;
        return .{ .bounds = layout.field, .name = self.text(message), .protected = self.dialog == .encrypt or self.dialog == .unlock };
    }

    pub fn key(self: *App, key_code: u32, control: bool) void {
        self.keyWithShift(key_code, control, false);
    }

    pub fn keyWithShift(self: *App, key_code: u32, control: bool, shift: bool) void {
        if (self.binding_tool) {
            self.binding_tool = false;
            if (!control and key_code >= 'A' and key_code <= 'Z') {
                const index = @backingInt(self.tool);
                if (std.mem.findScalar(u32, &self.tool_keys, key_code)) |previous| self.tool_keys[previous] = self.tool_keys[index];
                self.tool_keys[index] = key_code;
            }
            return;
        }
        if (key_code == 27) if (self.export_job) |job| {
            job.cancel(self.io);
            self.status_key = .export_cancelled;
            return;
        };
        if (self.format_menu) {
            if (key_code == 27 or key_code == 13) self.format_menu = false;
            return;
        }
        if (self.panning and key_code != 27) return;
        if (self.dialog == .market) {
            if (key_code == 27) {
                if (self.market.confirmation != null) self.market.confirmation = null else self.cancelDialog();
            } else self.market.editKey(key_code, control);
            return;
        }
        if (self.dialog == .none and self.hex_editing) {
            self.hexKey(key_code, control);
            return;
        }
        if (self.dialog == .none and !self.dragging and !control) {
            if (key_code == 9) {
                const targets = self.focusTargets();
                const count = targets.count;
                if (count > 0) {
                    var next: usize = if (shift) count - 1 else 0;
                    if (targets.current) |index| next = if (shift) (index + count - 1) % count else (index + 1) % count;
                    self.focused = targets.entries[next];
                }
                return;
            }
            if ((key_code == 13 or key_code == ' ') and self.focused != null and !self.radial_open) {
                const targets = self.focusTargets();
                self.focused = null;
                const focused = targets.entries[targets.current orelse return];
                if (focused.owner != .none) self.showPanel(focused.owner);
                self.activate(focused.action);
                return;
            }
        }
        if (key_code == 27) {
            if (self.dialog != .none) {
                self.cancelDialog();
                return;
            }
            if (!self.radial_open and !self.dragging) self.closePanel();
            self.stopPlayback();
            self.cancelStroke();
            return;
        }
        if (self.dialog != .none) {
            if (self.passwordField()) {
                if (control and key_code == 'A') self.clearPassword();
                if (key_code == 8 and self.password_len != 0) {
                    self.password_len -= 1;
                    while (self.password_len > 0 and self.password[self.password_len] & 0xc0 == 0x80) self.password_len -= 1;
                    std.crypto.secureZero(u8, self.password[self.password_len..]);
                }
                if (key_code == 13) self.acceptDialog();
                return;
            }
            if (control and key_code == 'A' and self.dialogHasPath()) {
                self.path.clearRetainingCapacity();
                self.dialog_error = null;
            }
            if (key_code == 8 and self.dialogHasPath() and self.path.items.len != 0) {
                var start = self.path.items.len - 1;
                while (start > 0 and self.path.items[start] & 0xc0 == 0x80) start -= 1;
                self.path.shrinkRetainingCapacity(start);
                self.dialog_error = null;
            }
            if (key_code == 13) self.acceptDialog();
            return;
        }
        if (self.radial_keyboard) |selected| {
            switch (key_code) {
                0x100, 0x102 => self.radial_keyboard = (selected + self.radialCount() - 1) % self.radialCount(),
                0x101, 0x103 => self.radial_keyboard = (selected + 1) % self.radialCount(),
                13 => self.endRadial(self.pointer_x, self.pointer_y),
                else => {},
            }
            return;
        }
        if (key_code == 0x108 and self.mode == .immersive and !self.dragging and !self.radial_open) {
            self.beginRadial(@divTrunc(self.viewport_width, 2), @divTrunc(self.viewport_height, 2));
            self.radial_keyboard = self.radialCurrent() orelse 0;
            return;
        }
        if (key_code == 0x70 and self.panel != .none and !self.dragging and !self.radial_open) {
            self.togglePin();
            return;
        }
        if (!control and key_code == 'Q' and self.mode == .immersive and !self.dragging) {
            self.radial_open = false;
            self.radial_trigger = switch (self.radial_trigger) {
                .middle => .back,
                .back => .forward,
                .forward => .middle,
            };
            self.status_key = switch (self.radial_trigger) {
                .middle => .status_wheel_middle,
                .back => .status_wheel_back,
                .forward => .status_wheel_forward,
            };
            self.updatePanelDismissal(self.pointer_x, self.pointer_y, self.nowMs());
            return;
        }
        if (!control and key_code == 'M' and !self.dragging) {
            self.radial_open = false;
            self.activate(.mode);
            return;
        }
        if (!control and key_code == 'C' and self.mode == .immersive and !self.dragging and !self.radial_open) {
            self.activate(.{ .panel = .colors });
            return;
        }
        if (self.dragging or self.radial_open) return;
        self.cancelStroke();
        if (control) {
            switch (key_code) {
                'N' => self.newDocument(),
                'O' => self.openDialog(),
                'S' => if (shift) self.saveDialog(true) else self.saveProject(),
                'Z' => self.command("{\"op\":\"undo\"}"),
                'Y' => self.command("{\"op\":\"redo\"}"),
                'D' => self.activate(.deselect),
                'U' => self.activate(.auto_light),
                else => {},
            }
        } else if (std.mem.findScalar(u32, &self.tool_keys, key_code)) |index| {
            self.tool = @fromBackingInt(@intCast(index));
        } else switch (key_code) {
            'B' => self.tool = .brush,
            'P' => self.tool = .pencil,
            'E' => self.tool = .eraser,
            'L' => self.tool = .line,
            'R' => self.tool = .rectangle,
            'O' => self.tool = .ellipse,
            'F' => self.tool = .fill,
            'W' => self.tool = .wand,
            'I' => self.tool = .eyedropper,
            'U' => self.tool = .tone,
            'T' => self.activate(.timeline),
            ' ' => if (self.timeline_open) self.activate(.playback),
            '[' => self.changeDiameter(-1),
            ']' => self.changeDiameter(1),
            '+', '=' => self.zoom = @min(8, self.zoom * 1.25),
            '-' => self.zoom = @max(0.125, self.zoom / 1.25),
            else => {},
        }
    }

    pub fn character(self: *App, codepoint: u32) void {
        if (self.format_menu) return;
        if (self.dialog == .market) {
            if (codepoint >= 32 and codepoint < 127) self.market.input(&.{@intCast(codepoint)});
            return;
        }
        if (self.dialog == .none and self.hex_editing) {
            if (codepoint < 32 or codepoint >= 127) return;
            if (self.editing_channel != null and (!std.ascii.isDigit(@intCast(codepoint)) or (!self.hex_selected and self.hex_len >= 3))) return;
            if (self.hex_selected) self.removeHex(0, self.hex_len);
            if (self.hex_len == self.hex_buffer.len) return;
            const remaining = self.hex_len - self.hex_caret;
            std.mem.copyBackwards(u8, self.hex_buffer[self.hex_caret + 1 ..][0..remaining], self.hex_buffer[self.hex_caret..self.hex_len]);
            self.hex_buffer[self.hex_caret] = @intCast(codepoint);
            self.hex_len += 1;
            self.hex_caret += 1;
            self.hex_error = false;
            return;
        }
        if (!self.dialogHasPath() or codepoint < 32 or codepoint > 0x10ffff or self.path.items.len >= 4096) return;
        self.dialog_error = null;
        var encoded: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(@intCast(codepoint), &encoded) catch return;
        if (self.passwordField()) {
            defer std.crypto.secureZero(u8, &encoded);
            if (self.password_len + length > self.password.len) return;
            @memcpy(self.password[self.password_len..][0..length], encoded[0..length]);
            self.password_len += length;
            return;
        }
        self.path.appendSlice(allocator, encoded[0..length]) catch {};
    }
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 1 and std.mem.eql(u8, args[1], "--encoder-worker")) {
        if (args.len != 5 or !validVideoExtension(args[4])) return error.InvalidVideoExtension;
        return motion.encoderWorker(init.io, allocator, args[2], args[3], args[4]);
    }
    var app = try App.init(init.io);
    defer app.deinit();
    if (args.len > 1 and std.mem.eql(u8, args[1], "--help")) {
        var buffer: [512]u8 = undefined;
        var stdout = std.Io.File.Writer.init(.stdout(), init.io, &buffer);
        try stdout.interface.writeAll("paint-z-gui [--safe-mode] [image/project] | --smoke-test | --window-smoke-test\nNative Windows/Linux painting UI. Ctrl+O open, Ctrl+S save, Ctrl+Z/Y undo/redo.\n");
        try stdout.interface.flush();
        return;
    }
    var locale_buffer: [128]u8 = undefined;
    const locale = init.environ_map.get("PAINTZ_LOCALE") orelse platform.preferredLocale(init.environ_map, &locale_buffer);
    app.catalog = Catalog.load(init.io, init.gpa, locale);
    defer app.catalog.deinit();
    if (args.len == 5 and std.mem.eql(u8, args[1], "--extension-smoke-test")) {
        try smokeExtensions(&app, args[2], args[3], args[4]);
        return;
    }
    if (args.len == 4 and std.mem.eql(u8, args[1], "--market-smoke-test")) {
        app.resize(ui.min_window_width, ui.min_window_height);
        try testClick(&app, app.toolbar(), .market);
        if (app.dialog != .market) return error.MarketControlMissing;
        try app.market.smoke(init.io, args[2], args[3]);
        return;
    }
    if (args.len > 1 and std.mem.eql(u8, args[1], "--smoke-test")) {
        const left = app.imageLeft();
        const top = app.imageTop();
        app.down(left + 10, top + 26);
        _ = app.move(left + 40, top + 46);
        if (!app.dragging) return error.SmokeStrokeFailed;
        app.up(left + 40, top + 46);
        if (!app.dirty or app.dragging) return error.SmokeCommitFailed;
        const preview = try allocator.dupe(u32, app.image);
        defer allocator.free(preview);
        app.refresh();
        if (!std.mem.eql(u32, preview, app.image)) return error.SmokePreviewMismatch;
        app.command("{\"op\":\"undo\"}");
        if (std.mem.eql(u32, preview, app.image)) return error.SmokeUndoFailed;
        return;
    }
    const window_smoke = args.len > 1 and std.mem.eql(u8, args[1], "--window-smoke-test");
    if (window_smoke) {
        app.activate(.market);
        return platform.run(&app, true);
    }
    app.market.open(init.io, init.environ_map);
    app.background_exports = true;
    var safe_mode = false;
    var image_path: ?[]const u8 = null;
    for (args[1..]) |argument| {
        if (std.mem.eql(u8, argument, "--safe-mode")) safe_mode = true else if (!std.mem.startsWith(u8, argument, "--")) image_path = argument else return error.UnknownArgument;
    }
    var settings_path: ?[]const u8 = null;
    if (@import("market_store.zig").dataPath(init.arena.allocator(), init.environ_map)) |plugins| {
        app.recovery = Recovery.init(init.io, std.fs.path.dirname(plugins).?) catch recovery: {
            app.status_key = .recovery_failed;
            break :recovery null;
        };
        if (app.recovery) |*store| {
            safe_mode = safe_mode or store.unsafe_plugins;
            if (!safe_mode) try store.markPlugins(init.io);
        }
        const path = try std.fs.path.join(init.arena.allocator(), &.{ std.fs.path.dirname(plugins).?, "workspace.json" });
        const brush_path = try std.fs.path.join(init.arena.allocator(), &.{ std.fs.path.dirname(plugins).?, "brushes.pzb" });
        app.case.load(init.io, brush_path) catch |err| if (err != error.FileNotFound) {
            app.status_key = .brush_import_failed;
        };
        if (preferences.read(init.io, path)) |data| {
            defer allocator.free(data);
            if (app.restoreSettings(data)) |_| settings_path = path else |_| app.status_key = .backup_failed;
        } else |err| if (err == error.FileNotFound) {
            settings_path = path;
        }
    } else |_| {}
    const slots = .{
        .{ "PAINTZ_PLUGIN_BRUSH", .brush },
        .{ "PAINTZ_PLUGIN_THEME", .theme },
        .{ "PAINTZ_PLUGIN_LAYOUT", .layout },
        .{ "PAINTZ_PLUGIN_RADIAL_MENU", .radial_menu },
        .{ "PAINTZ_PLUGIN_VIDEO_ENCODER", .video_encoder },
        .{ "PAINTZ_PLUGIN_TYPOGRAPHY", .typography },
        .{ "PAINTZ_PLUGIN_CONTROLS", .controls },
        .{ "PAINTZ_PLUGIN_STROKE_FILTER", .stroke_filter },
        .{ "PAINTZ_PLUGIN_COMMAND", .command },
        .{ "PAINTZ_PLUGIN_IMAGE_FORMAT", .image_format },
    };
    inline for (slots) |slot| {
        if (!safe_mode) {
            if (init.environ_map.get(slot[0])) |path| {
                app.extensions.load(init.io, init.gpa, path, slot[1]) catch |err| {
                    if (slot[1] == .typography or slot[1] == .controls or slot[1] == .stroke_filter or slot[1] == .command or slot[1] == .image_format) {
                        std.log.warn("{s}: {s}; using built-in defaults", .{ slot[0], @errorName(err) });
                    } else {
                        std.log.err("{s}: {s}", .{ slot[0], @errorName(err) });
                        return err;
                    }
                };
            } else app.market.load(&app.extensions, slot[1]);
        }
    }
    if (app.extensions.video_encoder != null) if (init.environ_map.get("PAINTZ_VIDEO_EXTENSION")) |extension| {
        if (!validVideoExtension(extension) or std.ascii.eqlIgnoreCase(extension, app.extensions.format.name())) return error.InvalidVideoExtension;
        app.video_extension = extension;
    };
    app.resize(app.viewport_width, app.viewport_height);
    if (image_path) |path| try app.load(path);
    if (app.recovery) |store| if (store.previous) {
        app.dialog = .recovery;
    };
    app.safe_mode = safe_mode;
    if (safe_mode) app.status_key = .safe_mode;
    try platform.run(&app, false);
    if (settings_path) |path| try app.saveSettings(path);
    if (app.recovery) |*store| try store.cleanExit(init.io);
}

fn validVideoExtension(extension: []const u8) bool {
    if (extension.len == 0 or extension.len > 16) return false;
    if (extension.len <= 8 and !std.ascii.eqlIgnoreCase(extension, "mp4")) {
        var format = plugin_abi.ImageFormat{ .length = @intCast(extension.len) };
        @memcpy(format.suffix[0..extension.len], extension);
        return format.valid();
    }
    for (extension) |byte| if (!std.ascii.isAlphanumeric(byte)) return false;
    return true;
}

fn smokeExtensions(app: *App, path: []const u8, output: []const u8, image_output: []const u8) !void {
    for (std.enums.values(plugin_abi.ExtensionKind)) |kind| try app.extensions.load(app.io, allocator, path, kind);
    if (app.extensions.theme.accent != 0x8bd3c7) return error.SmokeThemeFailed;
    if (app.extensions.font == null or app.extensions.controls == null) return error.SmokeUiExtensionsFailed;
    app.resize(1200, 800);
    const toolbar = app.toolbar();
    const button = toolbar.items()[0];
    try testClick(app, toolbar, button.action);
    const pressed = app.controlStyle(button, true, true, 0, 0, 0);
    if (pressed.surface != 0x395b59 or pressed.radius != 4) return error.SmokeControlStyleFailed;
    app.up(app.pointer_x, app.pointer_y);
    app.closePanel();
    if (app.insets.left != 96 or app.documentClip().left < 96) return error.SmokeLayoutFailed;
    app.tool = .pencil;
    app.key(0x108, false);
    app.key(13, false);
    if (app.tool != .brush or app.radial_open) return error.SmokeRadialFailed;
    app.showPersistentPanel(.tools);
    try testClick(app, app.panelControls(app.panelBounds()), .{ .preset = .soft });
    if (app.usingPlugin()) return error.SmokeBuiltInOverridden;
    for (0..2) |_| try testClick(app, app.panelControls(app.panelBounds()), .pen_next);
    try testClick(app, app.panelControls(app.panelBounds()), .{ .pen = brushes.specials.len });
    if (!app.usingPlugin() or app.pen_index == null) return error.SmokePluginNotSelected;
    app.closePanel();
    const x = app.imageLeft() + 20;
    const y = app.imageTop() + 20;
    app.down(x, y);
    app.up(x, y);
    if (!app.dirty or testPixel(app, 20, 20) == testPixel(app, 0, 0) or testPixel(app, 23, 20) != testPixel(app, 0, 0)) return error.SmokePluginBrushFailed;
    app.down(x, y);
    const start = app.stroke_input_state.raw orelse return error.SmokeFilterMissingStart;
    if (!app.move(x + 8, y) or app.stroke_input_state.raw.?.horizontal != start.horizontal + 6) return error.SmokeFilterFailed;
    app.cancelStroke();
    const painted = testPixel(app, 20, 20);
    app.showPersistentPanel(.tools);
    try testClick(app, app.panelControls(app.panelBounds()), .tool_options);
    try testClick(app, app.panelControls(app.panelBounds()), .plugin_options);
    try testClick(app, app.panelControls(app.panelBounds()), .{ .plugin_step = true });
    if (app.extensions.command_value != 55) return error.SmokeCommandParameterFailed;
    try testClick(app, app.panelControls(app.panelBounds()), .plugin_execute);
    if (testPixel(app, 20, 20) == painted) return error.SmokeCommandFailed;
    app.activate(.undo);
    if (testPixel(app, 20, 20) != painted) return error.SmokeCommandUndoFailed;
    app.closePanel();
    try app.path.appendSlice(allocator, image_output);
    if (app.pathFormat(image_output) != .plugin) return error.SmokeFormatMissing;
    try app.save(false);
    try app.load(image_output);
    if (testPixel(app, 20, 20) != painted) return error.SmokeFormatRoundTripFailed;
    try std.testing.expectError(error.ProtectedSource, app.save(true));
    app.path.clearRetainingCapacity();
    app.video_extension = "y4m";
    try app.path.appendSlice(allocator, output);
    app.background_exports = true;
    try app.save(false);
    const video_job = app.export_job orelse return error.SmokeVideoNotQueued;
    video_job.future.?.await(app.io);
    try video_job.result;
    video_job.deinit(app.io);
    app.export_job = null;
    app.background_exports = false;
    const folder = std.Io.Dir.cwd();
    const encoded = try folder.readFileAlloc(app.io, output, allocator, .limited(500_000));
    defer allocator.free(encoded);
    const header = "YUV4MPEG2 W800 H600 F100:10 Ip A1:1 Cmono\nFRAME\n";
    if (!std.mem.startsWith(u8, encoded, header) or encoded.len != header.len + 800 * 600) return error.SmokePluginVideoFailed;
    const encoder = app.extensions.video_encoder orelse return error.SmokeVideoMissingEncoder;
    var changed = encoder;
    changed.digest[0] = if (changed.digest[0] == '0') '1' else '0';
    if (motion.exportWithPlugin(app.io, allocator, app.context, output, &.{11}, app.video_extension, changed, true, null)) |_| return error.SmokeVideoAcceptedChangedEncoder else |err| {
        if (err != error.PluginCallFailed) return err;
    }
    var cancellation: motion.Cancellation = .{};
    cancellation.cancel(app.io);
    if (motion.exportWithPlugin(app.io, allocator, app.context, output, &.{11}, app.video_extension, encoder, true, &cancellation)) |_| return error.SmokeVideoIgnoredCancellation else |err| {
        if (err != error.Cancelled) return err;
    }
    app.command("{\"op\":\"add_frame\"}");
    if (app.frame_count != 2) return error.SmokeVideoMissingFrame;
    app.frame_delays[1] = 12;
    if (app.save(true)) |_| return error.SmokeVideoAcceptedUnevenTiming else |err| {
        if (err != error.PluginCallFailed) return err;
    }
    const preserved = try folder.readFileAlloc(app.io, output, allocator, .limited(500_000));
    defer allocator.free(preserved);
    if (!std.mem.eql(u8, preserved, encoded)) return error.SmokePluginVideoReplacedOnFailure;
}

fn testPixel(app: *const App, x: i32, y: i32) u32 {
    return app.image[@as(usize, @intCast(y)) * app.image_width + @as(usize, @intCast(x))];
}

fn testDrag(app: *App, start_x: i32, start_y: i32, end_x: i32, end_y: i32) !struct { before: []u32 } {
    const top = app.imageTop();
    const left = app.imageLeft();
    app.down(left + start_x, top + start_y);
    defer app.dragging = false;
    try std.testing.expect(app.dragging);
    const before = try allocator.dupe(u32, app.image);
    errdefer allocator.free(before);
    _ = app.move(left + end_x, top + end_y);
    try std.testing.expectEqualSlices(u32, before, app.image);
    app.up(left + end_x, top + end_y);
    try std.testing.expect(app.dirty);
    try std.testing.expect(!std.mem.eql(u32, before, app.image));
    return .{ .before = before };
}

fn testChanged(before: []const u32, app: *const App, x: i32, y: i32) !void {
    const index = @as(usize, @intCast(y)) * app.image_width + @as(usize, @intCast(x));
    try std.testing.expect(before[index] != app.image[index]);
}

fn testUnchanged(before: []const u32, app: *const App, x: i32, y: i32) !void {
    const index = @as(usize, @intCast(y)) * app.image_width + @as(usize, @intCast(x));
    try std.testing.expectEqual(before[index], app.image[index]);
}

fn testClick(app: *App, controls: Controls, action: Action) !void {
    for (controls.items()) |control| {
        if (!std.meta.eql(control.action, action)) continue;
        const bounds = control.bounds;
        app.down(bounds.left + @divTrunc(bounds.width, 2), bounds.top + @divTrunc(bounds.height, 2));
        return;
    }
    return error.ExpectedVisibleControl;
}

test "pressed control highlights only during the primary press and leaves canvas input alone" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(1100, 900);
    const toolbar = app.toolbar();
    const button = for (toolbar.items()) |control| {
        if (control.action == .larger) break control;
    } else return error.MissingSizeButton;
    const normal = app.controlStyle(button, false, true, 0, 0, 0);
    try std.testing.expectEqual(@as(u16, 5), normal.radius);
    try testClick(&app, toolbar, .larger);
    const pressed = app.controlStyle(button, false, true, 0, 0, 0);
    try std.testing.expect(pressed.surface != normal.surface and pressed.outline == app.extensions.theme.accent);
    app.buttonUp(true, 0, 0);
    try std.testing.expect(app.pressed_control != null);
    _ = app.move(500, 500);
    try std.testing.expectEqual(normal, app.controlStyle(button, false, true, 0, 0, 0));
    app.up(500, 500);
    try std.testing.expect(app.pressed_control == null);
    try testClick(&app, toolbar, .larger);
    app.pointerLeft();
    try std.testing.expect(app.pressed_control == null);
    try testClick(&app, toolbar, .larger);
    app.cancelStroke();
    try std.testing.expect(app.pressed_control == null);
    app.down(500, 500);
    try std.testing.expect(app.dragging and app.pressed_control == null);
    app.cancelStroke();
}

test "large canvas updates the visible stroke and only the edited layer revision" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 520);
    app.command("{\"op\":\"new\",\"width\":3072,\"height\":2048}");
    app.activate(.add_layer);
    const ink = app.rows[0].revision;
    const base = app.rows[1].revision;
    app.pan_x = -800;
    app.pan_y = -500;
    app.zoom = 1;
    app.refreshImage();
    const view = app.view orelse return error.ExpectedViewport;
    try std.testing.expect(view.left > 0 and view.top > 0);
    try std.testing.expect(app.cache_width <= 641 and app.cache_height <= 521);
    try std.testing.expectEqual(app.cache_width * app.cache_height, app.image.len);
    const point = app.position(320, 260);
    const column: usize = @intCast(point.x - view.left);
    const row: usize = @intCast(point.y - view.top);
    const offset = row * app.cache_width + column;
    app.tool = .pencil;
    app.setColor(0xff3311ff);
    app.down(320, 260);
    try std.testing.expectEqual(0xff3311, app.image[offset]);
    app.up(320, 260);
    try std.testing.expectEqual(0xff3311, app.image[offset]);
    try std.testing.expect(ink != app.rows[0].revision);
    try std.testing.expectEqual(base, app.rows[1].revision);
    app.zoom = 0.5;
    app.refreshImage();
    try std.testing.expectEqual(2, app.view_step);
    try std.testing.expect(app.image.len > 0 and app.image.len <= 642 * 522);
}

test "layer selection matches batch visibility and locking and clears on drag" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(1100, 900);
    app.command("{\"op\":\"new\",\"width\":32,\"height\":32}");
    app.activate(.add_layer);
    app.activate(.add_layer);
    app.command("{\"op\":\"layer\",\"name\":\"Ink\"}");
    app.showPersistentPanel(.layers);
    const controls = app.panelControls(app.panelBounds());
    var cards: [3]Control = undefined;
    var found: usize = 0;
    for (controls.items()) |control| {
        if (control.action != .layer_row) continue;
        cards[control.action.layer_row] = control;
        found += 1;
    }
    try std.testing.expectEqual(3, found);
    const left = cards[0].bounds.left + 10;
    const middle = cards[1].bounds.top + 10;
    app.pointerDown(true, left, middle);
    app.up(left, middle);
    try std.testing.expectEqual(2, app.selected_layers.items.len);
    try std.testing.expect(app.focusSelected(cards[0]) and app.focusSelected(cards[1]) and !app.focusSelected(cards[2]));
    app.activate(.layer_visibility);
    try std.testing.expect(!app.rows[0].visible and !app.rows[1].visible and app.rows[2].visible);
    app.activate(.layer_visibility);
    app.activate(.layer_lock);
    try std.testing.expect(app.layer_locked);
    app.down(left, cards[0].bounds.top + 10);
    app.up(left, cards[2].bounds.top + 10);
    try std.testing.expectEqual(0, app.selected_layers.items.len);
    try std.testing.expectEqual(0, app.active_layer);
    try std.testing.expectEqualStrings("Ink", app.rows[2].name[0..app.rows[2].length]);
    app.activate(.next_layer);
    try std.testing.expect(!app.layer_locked);
    app.activate(.next_layer);
    try std.testing.expect(app.layer_locked);
    for ([_]usize{ 1, 2, 0 }) |slot| {
        const top = cards[slot].bounds.top + 10;
        app.pointerDown(true, left, top);
        app.up(left, top);
    }
    try std.testing.expectEqual(1, app.active_layer);
    try std.testing.expectEqualSlices(usize, &.{ 1, 0 }, app.selected_layers.items);
    try std.testing.expect(!app.focusSelected(cards[0]) and app.focusSelected(cards[1]) and app.focusSelected(cards[2]));
    app.activate(.previous_layer);
    try std.testing.expectEqual(0, app.selected_layers.items.len);
    try std.testing.expectEqual(0, app.active_layer);
}

test "visible layer cards switch actual indices and delete only the selected layer" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(1100, 900);
    app.command("{\"op\":\"new\",\"width\":32,\"height\":32}");
    app.activate(.new_frame);
    const bottom = app.active_layer;
    app.command("{\"op\":\"layer\",\"name\":\"底色\"}");
    app.setColor(0xff3311ff);
    app.down(app.imageLeft() + 8, app.imageTop() + 8);
    app.up(app.imageLeft() + 8, app.imageTop() + 8);
    app.activate(.add_layer);
    app.command("{\"op\":\"layer\",\"name\":\"Ink\"}");
    app.showPersistentPanel(.layers);
    try std.testing.expectEqualStrings("Ink", app.rows[0].name[0..app.rows[0].length]);
    try std.testing.expectEqualStrings("底色", app.rows[1].name[0..app.rows[1].length]);
    try std.testing.expectEqual(64, app.rows[1].width);
    const offset = 16 * app.rows[1].width + 16;
    try std.testing.expectEqual(0xff3311, app.rows[1].pixels[offset]);
    try std.testing.expect(app.rows[0].pixels[offset] != app.rows[1].pixels[offset]);
    app.dirty = false;
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .layer_row = 1 });
    try std.testing.expect(!app.dirty);
    try std.testing.expectEqual(bottom, app.active_layer);
    try testClick(&app, app.panelControls(app.panelBounds()), .delete_layer);
    try std.testing.expect(app.dirty and !app.available(.delete_layer));
    try std.testing.expectEqual(1, app.layer_count);
    try std.testing.expectEqualStrings("Ink", app.rows[0].name[0..app.rows[0].length]);
    try testClick(&app, app.panelControls(app.panelBounds()), .delete_layer);
    app.key('Z', true);
    try std.testing.expectEqual(2, app.layer_count);
    try std.testing.expectEqual(1, app.active_frame);
    try std.testing.expectEqual(0xff3311, testPixel(&app, 8, 8));
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .layer_row = 1 });
    app.activate(.merge_up);
    try std.testing.expect(app.layer_joined and !app.available(.delete_layer));
    app.activate(.add_layer);
    try std.testing.expectEqual(2, app.layer_count);
    app.activate(.delete_layer);
    try std.testing.expect(app.layer_joined and app.layer_count == 1);
    app.activate(.add_layer);
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .layer_row = 1 });
    try std.testing.expect(app.layer_joined and !app.available(.delete_layer));
    app.activate(.split_layer);
    try std.testing.expectEqual(3, app.layer_count);
    for (0..4) |_| app.activate(.add_layer);
    try std.testing.expectEqual(7, app.layer_count);
    app.resize(ui.min_window_width, ui.min_window_height);
    app.mode = .studio;
    app.dirty = false;
    const active = app.active_layer;
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .layer_page = true });
    try std.testing.expectEqual(active, app.active_layer);
    try std.testing.expectEqual(active, app.rows[app.active_row].index);
    try std.testing.expect(!app.available(.{ .layer_page = true }));
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .layer_row = 2 });
    try std.testing.expectEqual(0, app.layer_position);
    try std.testing.expectEqual(1, app.layer_page);
    try std.testing.expect(!app.dirty);
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .layer_page = false });
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .layer_row = 3 });
    try std.testing.expectEqual(3, app.layer_position);
}

test "minimum workspace can draw across frames and manage a joined layer" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(ui.min_window_width, ui.min_window_height);
    for ([_]WorkspaceMode{ .immersive, .studio }) |mode| {
        app.command("{\"op\":\"new\",\"width\":32,\"height\":32}");
        app.closePanel();
        app.mode = mode;
        app.timeline_open = false;
        app.onion_enabled = false;
        app.tool = .pencil;
        const horizontal = app.imageLeft() + 8;
        const vertical = app.imageTop() + 8;
        app.down(horizontal, vertical);
        app.up(horizontal, vertical);
        const row = &app.rows[app.active_row];
        try std.testing.expect(row.pixels[16 * row.width + 16] != App.displayPixel(.{ 0, 0, 0, 0 }, 16, 16));
        try testClick(&app, app.dockControls(), .timeline);
        const dock = app.dockControls();
        for (dock.items(), 0..) |control, index| {
            try std.testing.expect(control.bounds.top >= app.canvasBottom() and control.bounds.bottom() <= app.statusTop());
            for (dock.items()[index + 1 ..]) |other| try std.testing.expect(!control.bounds.overlaps(other.bounds));
        }
        try testClick(&app, dock, .new_frame);
        try std.testing.expectEqual(2, app.frame_count);
        try std.testing.expectEqual(1, app.active_frame);
        const blank = testPixel(&app, 8, 8);
        try testClick(&app, app.dockControls(), .onion);
        try std.testing.expect(testPixel(&app, 8, 8) != blank);
        try testClick(&app, app.dockControls(), .duplicate_frame);
        try std.testing.expectEqual(3, app.frame_count);
        try testClick(&app, app.dockControls(), .delete_frame);
        try testClick(&app, app.dockControls(), .{ .frame = 0 });
        try std.testing.expectEqual(0, app.active_frame);
        const layer_card = app.dockControls().entries[1].bounds;
        app.rightDown(false, layer_card.left + 1, layer_card.top + 1);
        try std.testing.expectEqual(RecallPanel.layers, app.panel);
        const bounds = app.panelBounds();
        for (app.dockControls().items()) |control| try std.testing.expect(!bounds.overlaps(control.bounds));
        try testClick(&app, app.panelControls(bounds), .add_layer);
        try testClick(&app, app.panelControls(bounds), .merge_down);
        try std.testing.expect(app.layer_joined);
        try std.testing.expectEqual(1, app.layer_count);
        try testClick(&app, app.panelControls(bounds), .split_layer);
        try std.testing.expect(!app.layer_joined);
        try std.testing.expectEqual(2, app.layer_count);
    }
}

test "drawers coexist with timeline and route input independently" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(1100, 900);
    for (panels) |panel| app.showPersistentPanel(panel);
    try testClick(&app, app.dockControls(), .timeline);
    try std.testing.expectEqual(dock_expanded_height, app.dockHeight());
    for (panels, 0..) |panel, index| {
        const bounds = app.boundsFor(panel) orelse return error.MissingPanel;
        try std.testing.expect(bounds.bottom() <= app.canvasBottom());
        for (panels[0..index]) |other| try std.testing.expect(!bounds.overlaps(app.boundsFor(other).?));
    }
    try testClick(&app, app.controlsFor(.history, app.boundsFor(.history).?), .dismiss);
    try std.testing.expect(app.boundsFor(.history) == null and app.boundsFor(.colors) != null and app.boundsFor(.layers) != null);
}

test "favorite colors scroll in place, export and import without replacing a valid palette on error" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var absolute: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(app.io, &absolute);
    const path = try std.fs.path.join(allocator, &.{ absolute[0..length], "favorite colors.hex" });
    defer allocator.free(path);
    app.showPersistentPanel(.colors);
    for (0..37) |index| {
        app.setColor(0x112200cc + @as(u32, @intCast(index)) * 256);
        try testClick(&app, app.panelControls(app.panelBounds()), .add_color);
    }
    try std.testing.expectEqual(@as(usize, 2), app.favorite_row);
    const palette_bounds = app.panelBounds();
    const layout = PaletteLayout.init(palette_bounds) orelse return error.MissingPaletteLayout;
    try std.testing.expectEqual(@as(usize, 2), layout.maxRow(app.favorites.len));
    const grid = layout.grid;
    app.scrollWithControl(false, -120, grid.left + 2, grid.top + 2);
    try std.testing.expectEqual(@as(usize, 2), app.favorite_row);
    app.scrollWithControl(false, 120, grid.left + 2, grid.top + 2);
    try std.testing.expectEqual(@as(usize, 1), app.favorite_row);
    const zoom = app.zoom;
    const diameter = app.toolDiameter();
    app.scrollWithControl(true, 120, grid.left + 2, grid.top + 2);
    try std.testing.expectEqual(@as(usize, 0), app.favorite_row);
    try std.testing.expectEqual(zoom, app.zoom);
    try std.testing.expectEqual(diameter, app.toolDiameter());
    var visible: usize = 0;
    const controls = app.panelControls(palette_bounds);
    for (controls.items()) |control| {
        if (control.action != .swatch or control.action.swatch < palette.len) continue;
        try std.testing.expectEqual(grid.top + @as(i32, @intCast(visible / 6)) * favorite_pitch, control.bounds.top);
        visible += 1;
    }
    try std.testing.expectEqual(30, visible);
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .swatch = palette.len });
    try std.testing.expectEqual(0x112200cc, app.color);
    try testClick(&app, app.panelControls(app.panelBounds()), .remove_color);
    try std.testing.expectEqual(36, app.favorites.len);
    const favorites = app.favorites;
    for ([_]Dialog{ .export_palette, .import_palette, .import_palette }) |dialog| {
        try testClick(&app, app.panelControls(app.panelBounds()), .{ .backup = dialog });
        app.path.clearRetainingCapacity();
        try app.path.appendSlice(allocator, path);
        app.key(13, false);
        if (dialog == .export_palette) {
            app.favorites = .{};
        } else {
            try std.testing.expectEqualDeep(favorites, app.favorites);
            if (app.dialog == .import_palette) {
                try std.testing.expectEqual(.backup_failed, app.dialog_error.?);
            } else try preferences.write(app.io, path, "#112233\nnot a color\n");
        }
    }
    try std.testing.expectEqual(Dialog.import_palette, app.dialog);
}

test "settings dialog protects backups and restores workspace across starts" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var absolute: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(app.io, &absolute);
    const path = try std.fs.path.join(allocator, &.{ absolute[0..length], "settings.pzset" });
    defer allocator.free(path);
    const local = try std.fs.path.join(allocator, &.{ absolute[0..length], "workspace.json" });
    defer allocator.free(local);
    app.resize(1100, 900);
    app.showPersistentPanel(.colors);
    app.activate(.timeline);
    app.setColor(0x131415ff);
    app.editColor(true);
    app.color_mode = .hsv;
    app.default_format = .webp;
    app.setColor(0x891234aa);
    _ = try app.favorites.add(app.color);
    app.zoom = 2;
    app.key('I', false);
    app.activate(.market);
    app.market.tab = .token;
    for ("github_test_credential_abcd") |byte| app.character(byte);
    app.cancelDialog();
    try app.saveSettings(local);
    const saved = try preferences.read(app.io, local);
    defer allocator.free(saved);
    try std.testing.expect(std.mem.indexOf(u8, saved, "credential") == null);
    var reopened = try App.init(std.testing.io);
    defer reopened.deinit();
    try reopened.restoreSettings(saved);
    try std.testing.expectEqual(app.color, reopened.color);
    try std.testing.expectEqual(0x131415ff, reopened.mouseColor(false));
    try std.testing.expect(reopened.editing_right and reopened.color_mode == .hsv);
    try std.testing.expectEqual(SaveFormat.webp, reopened.default_format);
    try std.testing.expectEqual(app.tool, reopened.tool);
    try std.testing.expect(reopened.timeline_open and reopened.parked.contains(.colors));
    try std.testing.expectEqual(0, reopened.market.token.len);
    app.activate(.{ .backup = .export_settings });
    app.path.clearRetainingCapacity();
    try app.path.appendSlice(allocator, path);
    app.key(13, false);
    try std.testing.expectEqual(Dialog.encrypt, app.dialog);
    for ("test-password") |byte| app.character(byte);
    app.key(13, false);
    try std.testing.expectEqual(Dialog.none, app.dialog);
    const encrypted = try preferences.read(app.io, path);
    defer allocator.free(encrypted);
    try std.testing.expect(std.mem.startsWith(u8, encrypted, "PZSET001"));
    try std.testing.expect(std.mem.indexOf(u8, encrypted, "\"version\"") == null);
    app.setColor(0xabcdef01);
    app.zoom = 1;
    app.favorites = .{};
    app.timeline_open = false;
    app.activate(.{ .backup = .import_settings });
    app.path.clearRetainingCapacity();
    try app.path.appendSlice(allocator, path);
    app.key(13, false);
    try std.testing.expectEqual(Dialog.unlock, app.dialog);
    for ("wrong-password") |byte| app.character(byte);
    app.key(13, false);
    try std.testing.expectEqual(Dialog.unlock, app.dialog);
    try std.testing.expectEqual(.backup_failed, app.dialog_error.?);
    try std.testing.expectEqual(0xabcdef01, app.color);
    for ("test-password") |byte| app.character(byte);
    app.key(13, false);
    try std.testing.expectEqual(Dialog.none, app.dialog);
    try std.testing.expectEqual(0x891234aa, app.color);
    try std.testing.expectEqual(0x131415ff, app.mouseColor(false));
    try std.testing.expect(app.editing_right and app.color_mode == .hsv);
    try std.testing.expectEqual(2, app.zoom);
    try std.testing.expect(app.timeline_open and app.parked.contains(.colors));
    try std.testing.expectEqual(1, app.favorites.len);
    try std.testing.expectEqualSlices(u8, &@as([128]u8, @splat(0)), &app.password);
}

test "project saves and single layer exports have independent destinations and dirty state" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var absolute: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(app.io, &absolute);
    const project = try std.fs.path.join(allocator, &.{ absolute[0..length], "my art.pzdoc" });
    defer allocator.free(project);
    app.command("{\"op\":\"new\",\"width\":16,\"height\":16}");
    app.command("{\"op\":\"rectangle\",\"right\":16,\"bottom\":16,\"filled\":true,\"color\":\"#ff0000\"}");
    app.key('S', true);
    try std.testing.expect(!app.save_as and app.dialog == .save);
    app.key('A', true);
    try app.path.appendSlice(allocator, project);
    app.key(13, false);
    try std.testing.expect(!app.dirty and app.dialog == .none);
    try std.testing.expectEqualStrings(project, app.save_path.items);
    app.activate(.add_layer);
    app.command("{\"op\":\"rectangle\",\"right\":4,\"bottom\":4,\"filled\":true,\"color\":\"#3366cc80\"}");
    app.keyWithShift('S', true, true);
    try std.testing.expect(app.save_as and !app.layer_only and !app.clipboardReady());
    const canvas: DialogTestCanvas = .{};
    app.resize(canvas.width, canvas.height);
    app.mode = .studio;
    const layout = app.dialogLayout(canvas, app.text(app.dialogMessage()));
    const options = layout.options();
    try std.testing.expect(app.dialogVisible(layout) and layout.bounds.top >= 0);
    for (options, 0..) |item, index| {
        try std.testing.expect(item.top >= layout.field.bottom() and item.bottom() <= layout.failure.top);
        for (options[0..index]) |previous| try std.testing.expect(!previous.overlaps(item));
    }
    app.dialogClick(canvas, options[1].left, options[1].top);
    app.dialogClick(canvas, options[2].left, options[2].top);
    try std.testing.expect(app.format_menu);
    for (std.enums.values(SaveFormat), 0..) |format, index| {
        const item = layout.formatItem(format);
        try std.testing.expect(item.left >= 0 and item.top >= 0 and item.right() <= canvas.width and item.bottom() <= canvas.height);
        for (std.enums.values(SaveFormat)[0..index]) |previous| try std.testing.expect(!item.overlaps(layout.formatItem(previous)));
    }
    app.key(27, false);
    try std.testing.expect(!app.format_menu and app.dialog == .save);
    app.dialogClick(canvas, options[2].left, options[2].top);
    const project_format = layout.formatItem(.pzdoc);
    app.dialogClick(canvas, project_format.left, project_format.top);
    try std.testing.expect(!app.format_menu and app.layer_only and SaveFormat.fromPath(app.path.items) == .pzdoc and app.default_format == .png);
    app.dialogClick(canvas, options[3].left, options[3].top);
    try std.testing.expectEqual(SaveFormat.pzdoc, app.default_format);
    const layer = try allocator.dupe(u8, app.path.items);
    defer allocator.free(layer);
    app.dialogClick(canvas, layout.accept.left, layout.accept.top);
    try std.testing.expect(app.dirty and app.dialog == .none);
    var opened = try App.init(std.testing.io);
    defer opened.deinit();
    try opened.load(layer);
    try std.testing.expectEqual(1, opened.layer_count);
    var sample: u32 = undefined;
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(opened.context, 8, 8, &sample));
    try std.testing.expectEqual(0, sample);
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(opened.context, 2, 2, &sample));
    try std.testing.expectEqual(0x3366cc80, sample);
    app.activate(.save_as);
    try std.testing.expectEqualStrings(layer, app.path.items);
    app.layer_only = true;
    app.key('A', true);
    try app.path.appendSlice(allocator, project);
    app.key(13, false);
    try std.testing.expect(app.dialog_error == .protected_source and app.dirty);
    try opened.load(project);
    try std.testing.expectEqual(1, opened.layer_count);
    app.key(27, false);
    app.key('S', true);
    try std.testing.expect(!app.dirty and app.dialog == .none);
    try opened.load(project);
    try std.testing.expectEqual(2, opened.layer_count);
    try std.testing.expectEqualStrings(project, opened.save_path.items);
}

test "system PNG clipboard targets only the active layer and undo restores it" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.command("{\"op\":\"new\",\"width\":16,\"height\":16}");
    app.command("{\"op\":\"rectangle\",\"right\":16,\"bottom\":16,\"filled\":true,\"color\":\"#ff0000\"}");
    app.activate(.add_layer);
    app.command("{\"op\":\"rectangle\",\"right\":4,\"bottom\":4,\"filled\":true,\"color\":\"#3366cc80\"}");
    const png = try allocator.dupe(u8, app.copyImage() orelse return error.CopyFailed);
    defer allocator.free(png);
    app.activate(.add_layer);
    app.dirty = false;
    try std.testing.expect(!app.pasteImage(png[0..10]) and !app.dirty);
    try std.testing.expect(app.pasteImage(png) and app.dirty);
    try std.testing.expectEqual(3, app.layer_count);
    var sample: u32 = undefined;
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(app.context, 8, 8, &sample));
    try std.testing.expectEqual(0, sample);
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(app.context, 2, 2, &sample));
    try std.testing.expectEqual(0x3366cc80, sample);
    app.key('Z', true);
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(app.context, 2, 2, &sample));
    try std.testing.expectEqual(0, sample);
    app.selectLayerIndex(0);
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(app.context, 2, 2, &sample));
    try std.testing.expectEqual(0xff0000ff, sample);
}

test "native SVG open, vector fill, export and undo retain source markup" {
    const source = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 40 40\"><path id=\"sample\" d=\"M4 4H30V30H4Z\"/><text>Keep me</text></svg>";
    var app = try App.init(std.testing.io);
    defer app.deinit();
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var absolute: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(app.io, &absolute);
    const path = try std.fs.path.join(allocator, &.{ absolute[0..length], "vector.svg" });
    defer allocator.free(path);
    try preferences.write(app.io, path, source);
    try app.load(path);
    try std.testing.expectEqual(2, app.layer_count);
    app.selectLayer(false);
    app.key('F', false);
    app.setColor(0x3366ccff);
    app.down(app.imageLeft() + 10, app.imageTop() + 10);
    app.up(app.imageLeft() + 10, app.imageTop() + 10);
    app.default_format = .svg;
    app.keyWithShift('S', true, true);
    const copy_path = try allocator.dupe(u8, app.path.items);
    defer allocator.free(copy_path);
    app.key(13, false);
    try std.testing.expectEqual(Dialog.none, app.dialog);
    const exported = try preferences.read(app.io, copy_path);
    defer allocator.free(exported);
    try std.testing.expectEqualStrings("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 40 40\"><path fill=\"#3366CC\" id=\"sample\" d=\"M4 4H30V30H4Z\"/><text>Keep me</text></svg>", exported);
    app.key('Z', true);
    app.activate(.save_as);
    app.key(13, false);
    try std.testing.expect(app.dialog_error == .confirm_replace);
    app.key(13, false);
    const undone = try preferences.read(app.io, copy_path);
    defer allocator.free(undone);
    try std.testing.expectEqualStrings(source, undone);
    app.selectLayerIndex(0);
    try std.testing.expectEqual(1, api.pz_encode_layer(app.context, "svg", 3));
    var svg_length: usize = 0;
    const vector_only = api.pz_result(app.context, &svg_length) orelse return error.EncodeFailed;
    try std.testing.expectEqualStrings(source, vector_only[0..svg_length]);
    app.activate(.save_as);
    app.key('A', true);
    try app.path.appendSlice(allocator, path);
    app.key(13, false);
    try std.testing.expect(app.dialog_error == .protected_source);
    const original = try preferences.read(app.io, path);
    defer allocator.free(original);
    try std.testing.expectEqualStrings(source, original);
}

test "timeline export buttons accept paths with spaces and write real animated files" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var absolute: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(app.io, &absolute);
    app.activate(.timeline);
    try testClick(&app, app.dockControls(), .new_frame);
    for ([_]Action{ .export_gif, .export_mp4 }, [_][]const u8{ "test frames.gif", "test frames.mp4" }) |action, name| {
        try testClick(&app, app.dockControls(), action);
        app.key('A', true);
        app.character('x');
        app.key(13, false);
        try std.testing.expect(app.dialog_error == .dialog_extension_required);
        app.key('A', true);
        const path = try std.fs.path.join(allocator, &.{ absolute[0..length], name });
        defer allocator.free(path);
        var chars = (try std.unicode.Utf8View.init(path)).iterator();
        while (chars.nextCodepoint()) |point| app.character(point);
        app.key(13, false);
        if (app.dialog_error == .dialog_missing_ffmpeg) return error.SkipZigTest;
        try std.testing.expectEqual(Dialog.none, app.dialog);
        const bytes = try directory.dir.readFileAlloc(app.io, name, allocator, .limited(16 * 1024 * 1024));
        defer allocator.free(bytes);
        if (action == .export_gif) {
            try app.load(path);
            try std.testing.expectEqual(2, app.frame_count);
        } else try std.testing.expectEqualStrings("ftyp", bytes[4..8]);
    }
}

test "compact timeline handle opens frames beside even a pinned drawer" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(ui.min_window_width, ui.min_window_height);
    app.mode = .studio;
    app.showPanel(.colors);
    try std.testing.expectEqual(dock_handle_height, app.dockHeight());
    const controls = app.dockControls();
    try std.testing.expectEqual(1, controls.count);
    const handle = controls.items()[0].bounds;
    try std.testing.expectEqual(app.viewport_width, handle.left + handle.right());
    try std.testing.expectEqual(app.statusTop(), handle.bottom());
    try std.testing.expect(!handle.overlaps(app.documentClip()) and !handle.overlaps(app.panelBounds()));
    app.panel_close_at = 1;
    _ = app.move(handle.left + 1, handle.top + 1);
    try std.testing.expectEqual(@as(?i64, 1), app.panel_close_at);
    try testClick(&app, app.panelControls(app.panelBounds()), .pin);
    try std.testing.expect(app.panel_pinned);
    try testClick(&app, controls, .timeline);
    try std.testing.expectEqual(dock_expanded_height, app.dockHeight());
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    try std.testing.expect(!app.dragging and !app.dirty);

    app.showPersistentPanel(.colors);
    try std.testing.expectEqual(dock_handle_height, app.dockHeight());
    try testClick(&app, app.dockControls(), .timeline);
    try std.testing.expectEqual(dock_expanded_height, app.dockHeight());
    app.key('T', false);
    try std.testing.expectEqual(dock_row_height, app.dockHeight());
    app.key('T', false);
    try std.testing.expectEqual(dock_expanded_height, app.dockHeight());
    try testClick(&app, app.dockControls(), .timeline);
    try std.testing.expectEqual(dock_row_height, app.dockHeight());
}

test "toolbar hover temporarily recalls drawers and window edges remain paintable" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    for ([_]i32{ ui.min_window_width, 1100 }) |width| {
        app.resize(width, ui.min_window_height);
        for ([_]bool{ false, true }) |timeline_open| {
            app.timeline_open = timeline_open;
            for (panels) |panel| {
                app.closePanel();
                const button = try app.panelButton(panel);
                const horizontal = button.left + @divTrunc(button.width, 2);
                const vertical = button.top + @divTrunc(button.height, 2);
                _ = app.move(horizontal, vertical);
                try std.testing.expectEqual(panel, app.panel);
                try std.testing.expect(!app.panel_hold and !app.dragging and !app.dirty);
                const bounds = app.panelBounds();
                _ = app.move(bounds.left + 2, bounds.top + 2);
                try std.testing.expect(app.panel_close_at == null);
                app.pointerLeft();
                try std.testing.expect(app.expirePanelAt(app.panel_close_at orelse return error.ExpectedDismissal));
                _ = app.move(horizontal, vertical);
                app.down(horizontal, vertical);
                app.up(horizontal, vertical);
                app.pointerLeft();
                try std.testing.expect(app.panel_hold and app.panel_close_at == null);
            }
        }
    }
    app.closePanel();
    app.resize(640, 480);
    app.pan_x = -30;
    _ = app.move(320, 0);
    _ = app.move(639, 180);
    _ = app.move(320, 479);
    _ = app.move(0, 180);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    try std.testing.expect(app.documentClip().contains(0, 180));
    app.down(0, 180);
    const tools = try app.panelButton(.tools);
    _ = app.move(tools.left + 2, tools.top + 2);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.up(0, 180);
    try std.testing.expect(app.dirty);
    app.mode = .studio;
    for (panels) |panel| {
        const button = try app.panelButton(panel);
        _ = app.move(button.left + @divTrunc(button.width, 2), button.top + @divTrunc(button.height, 2));
        try std.testing.expectEqual(panel, app.panel);
    }
}

test "native line commits the dragged endpoints in both directions" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.tool = .line;
    app.diameter = 1;
    app.color = palette[2];
    const drag = try testDrag(&app, 20, 10, 4, 30);
    defer allocator.free(drag.before);
    try testChanged(drag.before, &app, 20, 10);
    try testChanged(drag.before, &app, 4, 30);
    try testChanged(drag.before, &app, 12, 20);
    try testUnchanged(drag.before, &app, 4, 10);
    app.command("{\"op\":\"undo\"}");
    try std.testing.expectEqualSlices(u32, drag.before, app.image);
}

test "automatic lighting, radial tone brush, live cancel and button ownership preserve paint colors" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.command("{\"op\":\"new\",\"width\":80,\"height\":80}");
    app.command("{\"op\":\"rectangle\",\"horizontal\":10,\"vertical\":10,\"right\":70,\"bottom\":70,\"filled\":true,\"color\":\"#808080\"}");
    app.showPersistentPanel(.tools);
    try testClick(&app, app.panelControls(app.panelBounds()), .auto_light);
    const bright = testPixel(&app, 10, 10);
    try std.testing.expect(bright > 0x808080 and testPixel(&app, 69, 69) < 0x808080);
    try std.testing.expectEqual(0x808080, testPixel(&app, 40, 40));
    app.key('Z', true);
    try std.testing.expectEqual(0x808080, testPixel(&app, 10, 10));
    app.key('U', true);
    try std.testing.expectEqual(bright, testPixel(&app, 10, 10));
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .tool = .tone });
    try std.testing.expectEqual(Tool.tone, app.tool);
    app.key(27, false);
    app.key('O', false);
    try std.testing.expectEqual(Tool.ellipse, app.tool);
    app.key('U', false);
    const sector = app.radialCurrent() orelse return error.MissingToneSector;
    app.key('B', false);
    app.radialDown(.middle, 300, 200);
    const icon = app.radialFace().iconBounds(sector);
    app.radialUp(.middle, icon.left + 12, icon.top + 12);
    try std.testing.expectEqual(Tool.tone, app.tool);
    const horizontal = app.imageLeft() + 40;
    const vertical = app.imageTop() + 40;
    app.setColor(0xff000000);
    app.editColor(true);
    app.setColor(0x00ff0080);
    app.diameter = 16;
    app.down(horizontal, vertical);
    try std.testing.expectEqual(0xb2b2b2, testPixel(&app, 40, 40));
    app.key(27, false);
    try std.testing.expectEqual(0x808080, testPixel(&app, 40, 40));
    app.rightDown(false, horizontal, vertical);
    app.up(horizontal, vertical);
    try std.testing.expect(app.dragging);
    try std.testing.expectEqual(0x4e4e4e, testPixel(&app, 40, 40));
    app.buttonUp(true, horizontal, vertical);
    app.key('Z', true);
    try std.testing.expectEqual(0x808080, testPixel(&app, 40, 40));
    app.key('Y', true);
    try std.testing.expectEqual(0x4e4e4e, testPixel(&app, 40, 40));
    try std.testing.expectEqual(0xff000000, app.mouseColor(false));
    try std.testing.expectEqual(0x00ff0080, app.mouseColor(true));
}

test "button owns its stroke regardless of editing target or other button releases" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.command("{\"op\":\"new\",\"width\":80,\"height\":80}");
    app.setColor(0xaa1122ff);
    app.editColor(true);
    app.setColor(0x2288ccff);
    const left = app.imageLeft();
    const top = app.imageTop();
    app.diameter = 5;
    app.down(left + 10, top + 10);
    app.rightDown(false, left + 10, top + 10);
    app.buttonUp(true, left + 10, top + 10);
    try std.testing.expect(app.dragging);
    app.up(left + 10, top + 10);
    try std.testing.expectEqual(0xaa1122, testPixel(&app, 10, 10));
    app.editColor(false);
    for ([_]Tool{ .pencil, .brush, .line, .rectangle }, 0..) |tool, index| {
        app.tool = tool;
        const row: i32 = 20 + 10 * @as(i32, @intCast(index));
        app.rightDown(false, left + 10, top + row);
        app.up(left + 20, top + row);
        try std.testing.expect(app.dragging);
        app.buttonUp(true, left + 25, top + row);
        try std.testing.expect(!app.dragging);
        try std.testing.expectEqual(0x2288cc, testPixel(&app, 15, row));
    }
    app.tool = .fill;
    app.rightDown(false, left + 70, top + 70);
    try std.testing.expect(!app.dragging);
    try std.testing.expectEqual(0x2288cc, testPixel(&app, 70, 70));
    app.tool = .eyedropper;
    app.rightDown(true, left + 10, top + 10);
    try std.testing.expectEqual(0xaa1122ff, app.mouseColor(true));
    app.activate(.add_layer);
    app.tool = .pencil;
    app.setColor(0x12cd3480);
    app.rightDown(false, left + 8, top + 8);
    app.cancelStroke();
    var sample: u32 = undefined;
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(app.context, 8, 8, &sample));
    try std.testing.expectEqual(0, sample);
    app.rightDown(false, left + 8, top + 8);
    app.buttonUp(true, left + 8, top + 8);
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(app.context, 8, 8, &sample));
    try std.testing.expectEqual(0x12cd3480, sample);
}

test "native rectangle, ellipse, fill and eraser commit their geometry" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.diameter = 1;
    app.color = palette[2];
    app.tool = .rectangle;
    const rectangle = try testDrag(&app, 30, 30, 10, 10);
    defer allocator.free(rectangle.before);
    try testChanged(rectangle.before, &app, 10, 10);
    try testChanged(rectangle.before, &app, 30, 30);
    try testChanged(rectangle.before, &app, 10, 30);
    try testUnchanged(rectangle.before, &app, 20, 20);
    app.command("{\"op\":\"undo\"}");
    try std.testing.expectEqualSlices(u32, rectangle.before, app.image);

    app.tool = .ellipse;
    const ellipse = try testDrag(&app, 10, 10, 50, 40);
    defer allocator.free(ellipse.before);
    try testChanged(ellipse.before, &app, 30, 10);
    try testChanged(ellipse.before, &app, 30, 40);
    try testUnchanged(ellipse.before, &app, 11, 11);
    app.command("{\"op\":\"undo\"}");
    try std.testing.expectEqualSlices(u32, ellipse.before, app.image);

    const before_fill = try allocator.dupe(u32, app.image);
    defer allocator.free(before_fill);
    app.tool = .fill;
    app.down(app.imageLeft() + 25, app.imageTop() + 25);
    try testChanged(before_fill, &app, 25, 25);
    try testChanged(before_fill, &app, 0, 0);

    app.tool = .eraser;
    app.diameter = 8;
    app.down(app.imageLeft() + 25, app.imageTop() + 25);
    _ = app.move(app.imageLeft() + 25, app.imageTop() + 25);
    app.up(app.imageLeft() + 25, app.imageTop() + 25);
    try std.testing.expectEqual(before_fill[@as(usize, 25) * app.image_width + 25], testPixel(&app, 25, 25));
}

test "keyboard and accessibility targets distinguish the same action on parked panels" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(1440, 1000);
    app.showPersistentPanel(.colors);
    app.showPersistentPanel(.layers);
    const targets = app.focusTargets();
    var dismiss: ?usize = null;
    for (targets.entries[0..targets.count], 0..) |item, index| {
        var buffer: [512]u8 = undefined;
        try std.testing.expect(app.focusName(item, &buffer).len != 0);
        app.key(9, false);
        try std.testing.expectEqual(index, app.focusTargets().current.?);
        if (item.action == .dismiss and item.owner == .colors) dismiss = index;
    }
    for (0..targets.count - 1 - (dismiss orelse return error.NoDismiss)) |_| app.keyWithShift(9, false, true);
    try std.testing.expectEqual(dismiss, app.focusTargets().current);
    app.key(13, false);
    try std.testing.expect(app.boundsFor(.colors) == null and app.boundsFor(.layers) != null);
    app.dialog = .market;
    app.market.tab = .token;
    app.market.input("private");
    const canvas = DialogTestCanvas{ .width = 1440, .height = 1000 };
    const field = app.focusField(canvas).?;
    try std.testing.expect(field.protected and field.bounds.height > 0);
    try std.testing.expectEqualStrings(app.text(.market_token), field.name);
    try std.testing.expectEqual(0, app.focusTargets().count);
    app.dialog = .encrypt;
    try std.testing.expect(app.focusField(canvas).?.protected);
}

test "immersive workspace uses canvas coordinates and keeps pinned panels reachable" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    try std.testing.expectEqual(WorkspaceMode.immersive, app.mode);
    app.resize(640, 480);
    const tools_button = try app.panelButton(.tools);
    _ = app.move(tools_button.left + 2, tools_button.top + 2);
    try std.testing.expectEqual(RecallPanel.tools, app.panel);
    const layers_button = try app.panelButton(.layers);
    _ = app.move(layers_button.left + 2, layers_button.top + 2);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    _ = app.move(80, 100);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    _ = app.move(320, 200);
    const deadline = app.panel_close_at orelse return error.ExpectedDismissal;
    try std.testing.expect(!app.expirePanelAt(deadline - 1));
    _ = app.move(80, 100);
    try std.testing.expect(!app.expirePanelAt(deadline + 1));
    app.pointerLeft();
    try std.testing.expect(app.expirePanelAt(app.panel_close_at orelse return error.ExpectedDismissal));
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    _ = app.move(layers_button.left + 2, layers_button.top + 2);
    app.key(0x70, false);
    _ = app.move(320, 0);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    _ = app.move(320, 200);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    app.key('M', false);
    try std.testing.expectEqual(WorkspaceMode.studio, app.mode);
    try std.testing.expectEqual(@as(i32, 132), app.canvasTop());
    app.key('M', false);
    try std.testing.expectEqual(@as(i32, 50), app.canvasTop());
}

test "radial palette stays open until explicitly closed" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.radialDown(.middle, 300, 200);
    app.radialUp(.middle, 220, 120);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    try std.testing.expect(app.panel_hold);
    _ = app.move(40, 120);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    try std.testing.expect(app.panel_close_at == null);
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .swatch = 1 });
    try std.testing.expectEqual(palette[1], app.color);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    app.key(27, false);
    try std.testing.expectEqual(RecallPanel.none, app.panel);

    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    _ = app.move(320, 200);
    try std.testing.expect(app.panel_hold);
    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.none, app.panel);

    app.key(0x108, false);
    app.key(0x100, false);
    try std.testing.expect(app.radial_keyboard != null);
    app.key(13, false);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    try std.testing.expect(app.panel_hold);
}

test "wand and eyedropper sample the committed frame through zoom and pan" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.command("{\"op\":\"new\",\"width\":32,\"height\":24}");
    app.zoom = 2;
    app.pan_x = 12;
    app.pan_y = -6;
    const left = app.imageLeft() + 12;
    const top = app.imageTop() - 6;
    app.key('P', false);
    app.setColor(0x2478caff);
    for ([_]i32{ 8, 9, 14 }) |column| {
        app.down(left + column * 2, top + 16);
        app.up(left + column * 2, top + 16);
    }
    app.command("{\"op\":\"add_layer\"}");
    try std.testing.expectEqual(2, app.layer_count);
    app.key('W', false);
    app.down(left + 16, top + 16);
    try std.testing.expectEqual(255, app.selection_mask[8 * 32 + 14]);
    app.pointerDown(true, left + 16, top + 16);
    try std.testing.expect(app.has_selection and !app.dragging);
    try std.testing.expectEqual(32 * 24, app.selection_mask.len);
    try std.testing.expectEqual(255, app.selection_mask[8 * 32 + 8]);
    try std.testing.expectEqual(255, app.selection_mask[8 * 32 + 9]);
    try std.testing.expectEqual(0, app.selection_mask[8 * 32 + 14]);
    try std.testing.expectEqual(0xffffff, testPixel(&app, 8, 8));
    try std.testing.expectEqual(App.overPixel(.{ 43, 32, 75, 148 }, 0x2478ca), testPixel(&app, 14, 8));
    app.setColor(0xee3030ff);
    app.key('P', false);
    app.down(left + 16, top + 16);
    app.up(left + 28, top + 16);
    app.key('I', false);
    app.down(left + 28, top + 16);
    try std.testing.expectEqual(0, app.color);
    app.pointerDown(true, left + 28, top + 16);
    try std.testing.expectEqual(0x2478caff, app.color);
    app.down(left + 16, top + 16);
    try std.testing.expectEqual(0xee3030ff, app.color);
    try std.testing.expect(!app.dragging and app.brushPreview() == null);
    app.key('D', true);
    try std.testing.expect(!app.has_selection and app.selection_mask.len == 0);
    try std.testing.expectEqual(0x2478ca, testPixel(&app, 14, 8));
    app.key('Z', true);
    try std.testing.expect(app.has_selection);
    try std.testing.expectEqual(0, app.selection_mask[8 * 32 + 14]);
}

test "eyedropper ignores the checkerboard and preserves alpha without creating history" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    const input = [_]u8{ 0x30, 0x60, 0x90, 0x80, 0, 0, 0, 0 };
    const json = "{\"op\":\"image\",\"width\":2,\"height\":1,\"as_layer\":false}";
    try std.testing.expect(api.pz_apply(app.context, json.ptr, json.len, &input, input.len) != 0);
    app.refresh();
    app.key('I', false);
    app.down(app.imageLeft(), app.imageTop());
    try std.testing.expectEqual(0x30609080, app.color);
    app.down(app.imageLeft() + 1, app.imageTop());
    try std.testing.expectEqual(0, app.color & 255);
    try std.testing.expect(!app.dirty);
    const undo = "{\"op\":\"undo\"}";
    try std.testing.expectEqual(0, api.pz_apply(app.context, undo.ptr, undo.len, null, 0));
    try std.testing.expectEqualStrings("NothingToUndo", std.mem.span(api.pz_error(app.context)));
}

test "control wheel zooms around the pointer independently of brush size scrolling" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    const horizontal = 350;
    const vertical = 320;
    app.pan_x = 13;
    app.pan_y = -9;
    const document_x = (@as(f64, @floatFromInt(horizontal - app.imageLeft())) - app.pan_x) / app.zoom;
    const document_y = (@as(f64, @floatFromInt(vertical - app.imageTop())) - app.pan_y) / app.zoom;
    app.scrollWithControl(true, 60, horizontal, vertical);
    app.scroll(60, horizontal, vertical);
    try std.testing.expectEqual(1, app.zoom);
    try std.testing.expectEqual(8, app.diameter);
    app.scrollWithControl(true, 60, horizontal, vertical);
    try std.testing.expectEqual(1.25, app.zoom);
    try std.testing.expectApproxEqAbs(document_x, (@as(f64, @floatFromInt(horizontal - app.imageLeft())) - app.pan_x) / app.zoom, 0.000001);
    try std.testing.expectApproxEqAbs(document_y, (@as(f64, @floatFromInt(vertical - app.imageTop())) - app.pan_y) / app.zoom, 0.000001);
    app.scroll(60, horizontal, vertical);
    try std.testing.expectEqual(9, app.diameter);
    app.scrollWithControl(true, 2400, horizontal, vertical);
    try std.testing.expectEqual(8, app.zoom);
    app.scrollWithControl(true, -2400, horizontal, vertical);
    try std.testing.expectEqual(0.125, app.zoom);
    app.dialog = .open;
    app.scrollWithControl(true, 120, horizontal, vertical);
    try std.testing.expectEqual(0.125, app.zoom);
    app.dialog = .none;
    app.dragging = true;
    app.scrollWithControl(true, 120, horizontal, vertical);
    try std.testing.expectEqual(0.125, app.zoom);
    app.dragging = false;
}

test "history shows alternate branches and caches only visible session previews" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(1100, 900);
    app.command("{\"op\":\"new\",\"width\":16,\"height\":16}");
    app.command("{\"op\":\"rectangle\",\"right\":16,\"bottom\":16,\"filled\":true,\"color\":\"#ff0000\"}");
    const parent = app.history.steps[app.history.current].id;
    app.command("{\"op\":\"rectangle\",\"right\":16,\"bottom\":16,\"filled\":true,\"color\":\"#00ff00\"}");
    const abandoned = app.history.steps[app.history.current].id;
    app.activate(.undo);
    app.command("{\"op\":\"rectangle\",\"right\":16,\"bottom\":16,\"filled\":true,\"color\":\"#0000ff\"}");
    const alternate = app.history.steps[app.history.current].id;
    app.showPanel(.history);
    const bounds = app.boundsFor(.history).?;
    app.ensureHistory(bounds);
    try std.testing.expectEqual(4, app.history.count);
    for (app.history.steps[0..app.history.count], 0..) |step, index| {
        if (step.id != abandoned and step.id != alternate) continue;
        try std.testing.expect(step.parent == parent and step.fork and step.indent > 0);
        const preview = app.history.preview(step.id).?;
        try std.testing.expectEqual(@as(u32, if (step.id == abandoned) 0x00ff00 else 0x0000ff), preview.pixels[0]);
        try testClick(&app, app.controlsFor(.history, bounds), .{ .history_row = index });
        try std.testing.expectEqual(step.id, app.history.steps[app.history.current].id);
        var sample: u32 = undefined;
        try std.testing.expectEqual(1, api.pz_sample_active_rgba(app.context, 8, 8, &sample));
        try std.testing.expectEqual(@as(u32, if (step.id == abandoned) 0x00ff00ff else 0x0000ffff), sample);
    }
    for (0..8) |_| app.command("{\"op\":\"add_layer\"}");
    app.ensureHistory(bounds);
    const area = History.list(bounds);
    try std.testing.expect(app.history.offset > 0);
    app.scroll(2400, area.left, area.top);
    try std.testing.expectEqual(0, app.history.offset);
    app.ensureHistory(bounds);
    for (app.history.previews) |preview| if (preview.id) |id| {
        var found = false;
        for (app.history.steps[0..app.history.visible(bounds)]) |step| found = found or step.id == id;
        try std.testing.expect(found);
    };
    app.dirty = false;
    app.newDocument();
    app.ensureHistory(bounds);
    try std.testing.expectEqual(1, app.history.count);
    try std.testing.expectEqual(0, app.history.steps[0].id);
    try std.testing.expect(app.history.preview(abandoned) == null);
    try std.testing.expect(app.history.preview(0).?.pixels[0] != 0xff0000);
}

test "wheel sizes freehand tools without moving the view or changing a live stroke" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.zoom = 2;
    app.scroll(60, 350, 320);
    try std.testing.expectEqual(16, app.brushPreview().?.width);
    app.scroll(60, 350, 320);
    const preview = app.brushPreview().?;
    try std.testing.expectEqual(18, preview.width);
    try std.testing.expectEqual(341, preview.left);
    try std.testing.expectEqual(311, preview.top);
    app.down(350, 320);
    app.scroll(120, 350, 320);
    try std.testing.expectEqual(9, app.toolDiameter());
    app.cancelStroke();
    app.key('P', false);
    app.scroll(240, 350, 320);
    try std.testing.expectEqual(6, app.brushPreview().?.width);
    app.scroll(-480, 350, 320);
    try std.testing.expectEqual(1, app.toolDiameter());
    app.key('E', false);
    app.scroll(-120, 350, 320);
    try std.testing.expectEqual(16, app.brushPreview().?.width);
    app.scroll(120, 350, 5);
    app.key('I', false);
    app.scroll(120, 350, 320);
    try std.testing.expectEqual(8, app.diameter);
    try std.testing.expectEqual(2, app.zoom);
    try std.testing.expect(app.pan_x == 0 and app.pan_y == 0 and !app.dirty);
}

test "only control middle drag pans and releasing either input stops it" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.middleDown(false, 400, 320);
    try std.testing.expect(app.radial_open and !app.panning);
    app.middleUp(false, 400, 320);
    app.key(0x100, false);
    app.key(0x103, false);
    app.pointerMotion(true, 420, 350);
    try std.testing.expect(app.pan_x == 0 and app.pan_y == 0);
    app.middleDown(true, 400, 320);
    try std.testing.expect(app.panning and !app.radial_open and app.brushPreview() == null);
    app.pointerMotion(true, 421, 305);
    app.middleUp(true, 425, 300);
    app.pointerMotion(true, 450, 330);
    try std.testing.expect(!app.panning and app.pan_x == 25 and app.pan_y == -20);
    app.middleDown(true, 425, 300);
    app.pointerMotion(false, 430, 310);
    app.middleUp(false, 430, 310);
    try std.testing.expect(!app.panning and !app.radial_open and app.pan_x == 25 and app.pan_y == -20);
    app.middleDown(true, 425, 300);
    app.cancelStroke();
    try std.testing.expect(!app.panning and !app.dirty);
}

test "brush and eraser previews follow zoomed diameter inside the canvas" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.tool = .brush;
    app.diameter = 8;
    app.zoom = 2;
    _ = app.move(16 + 32, app.canvasTop() + 40);
    const brush = app.brushPreview() orelse return error.ExpectedBrushPreview;
    try std.testing.expectEqual(@as(i32, 16), brush.width);
    try std.testing.expectEqual(@as(i32, 16), brush.height);
    try std.testing.expectEqual(@as(i32, 40), brush.left);
    try std.testing.expectEqual(@as(i32, app.canvasTop() + 32), brush.top);
    const clip = app.documentClip();
    try std.testing.expectEqual(@as(i32, 16), clip.left);
    try std.testing.expectEqual(@as(i32, app.canvasTop()), clip.top);
    try std.testing.expectEqual(app.viewport_width, clip.right());
    try std.testing.expectEqual(@as(i32, 362), clip.height);

    _ = app.move(16, app.canvasTop() + 40);
    const edge = app.brushPreview() orelse return error.ExpectedEdgeBrushPreview;
    try std.testing.expect(edge.left < clip.left);
    try std.testing.expect(edge.left + edge.width > clip.left);

    app.tool = .eraser;
    const eraser = app.brushPreview() orelse return error.ExpectedEraserPreview;
    try std.testing.expectEqual(@as(i32, 16), eraser.width);
    _ = app.move(16 + @as(i32, @intCast(app.image_width)) * 2, app.canvasTop() + 40);
    try std.testing.expect(app.brushPreview() == null);
    app.tool = .line;
    _ = app.move(16 + 32, app.canvasTop() + 40);
    try std.testing.expect(app.brushPreview() == null);
}

test "pen case imports a folder, previews the actual mask, commits and reopens without source files" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var absolute: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(app.io, &absolute);
    const target = try std.fs.path.join(allocator, &.{ absolute[0..length], "brushes.pzb" });
    defer allocator.free(target);
    app.case.cache = target;
    const gbr = "\x00\x00\x00\x20\x00\x00\x00\x02\x00\x00\x00\x02\x00\x00\x00\x02\x00\x00\x00\x01GIMP\x00\x00\x00\x64Dot\x00\xff\x00\x00\x00";
    try directory.dir.writeFile(app.io, .{ .sub_path = "bad.gbr", .data = gbr[0..21] });
    try directory.dir.writeFile(app.io, .{ .sub_path = "dot.GBR", .data = gbr });
    try directory.dir.writeFile(app.io, .{ .sub_path = "repeat.gih", .data = "reel\n2 ncells:2\n" ++ gbr ++ gbr[0..32] ++ "\x00\x00\x00\xff" });
    app.command("{\"op\":\"new\",\"width\":64,\"height\":64}");
    app.showPersistentPanel(.tools);
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .backup = .import_brushes });
    try app.path.appendSlice(allocator, absolute[0..length]);
    app.acceptDialog();
    try std.testing.expectEqual(Dialog.none, app.dialog);
    try std.testing.expectEqual(2, app.case.pens.items.len);
    try std.testing.expectEqual(0, app.case.pens.items[0].custom);
    try std.testing.expectEqual(100, app.case.pens.items[0].spacing());
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .pen = app.firstImport() });
    app.diameter = 12;
    app.setColor(0x178841ff);
    app.path_mode = .direct;
    app.closePanel();
    const left = app.imageLeft() + 16;
    const top = app.imageTop() + 16;
    const blank = testPixel(&app, 18, 18);
    app.down(left, top);
    try std.testing.expectEqual(0x178841, testPixel(&app, 14, 14));
    try std.testing.expectEqual(blank, testPixel(&app, 18, 18));
    _ = app.move(left + 7, top);
    app.up(left + 26, top);
    app.refresh();
    try std.testing.expectEqual(0x178841, testPixel(&app, 26, 14));
    try std.testing.expectEqual(blank, testPixel(&app, 21, 14));
    app.key('Z', true);
    try std.testing.expectEqual(blank, testPixel(&app, 14, 14));
    app.diameter = 1;
    app.down(left, top);
    app.up(left, top);
    try std.testing.expect(testPixel(&app, 16, 16) != blank);
    var other: brushes.Library = .{};
    defer other.deinit();
    try other.load(app.io, target);
    try std.testing.expectEqualDeep(app.case.pens.items, other.pens.items);
    try std.testing.expectError(error.NoNewBrushes, other.importPath(app.io, absolute[0..length]));
}

test "native sample supplies separate appearance, mask, optional plugin and fallback parts" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    _ = try app.case.importPath(app.io, "examples/brushes/lagoon.pzbrush");
    _ = try app.case.importPath(app.io, "examples/brushes/velvet.pzbrush");
    const lagoon = &app.case.pens.items[0];
    try std.testing.expectEqual(7, lagoon.custom);
    try std.testing.expectEqual(4, app.case.pens.items[1].custom);
    try std.testing.expectEqual(0, lagoon.tip[0]);
    try std.testing.expect(lagoon.tip[32 * 64 + 32] > 0);
    try std.testing.expect(!app.available(.{ .pen = app.firstImport() + 1 }));
    const illustration = brushes.Illustration{ .bounds = .{ .width = 20, .height = 72 }, .shape = .soft, .tint = 0xffffff, .pen = lagoon };
    try std.testing.expectEqual(0x4ab5ba, illustration.sample(10, 14).rgb);
    try std.testing.expectEqual(0xc78b45, illustration.sample(10, 32).rgb);
    try std.testing.expectEqual(0xffe4a6, illustration.sample(10, 54).rgb);
    app.showPersistentPanel(.tools);
    try testClick(&app, app.panelControls(app.panelBounds()), .pen_next);
    for (0..3) |index| {
        try testClick(&app, app.panelControls(app.panelBounds()), .{ .pen = index });
        try std.testing.expectEqual(index, app.pen_index.?);
        try std.testing.expect(app.penAt(index).?.textured != 0);
    }
    try testClick(&app, app.panelControls(app.panelBounds()), .pen_previous);
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .preset = .round });
    try std.testing.expect(app.pen_index == null);
}

test "pencil size stays independent while brush tip and path controls switch" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(ui.min_window_width, ui.min_window_height);
    app.mode = .studio;
    app.panel = .tools;
    app.tool = .pencil;
    try std.testing.expectEqual(@as(usize, 17), app.panelControls(app.panelBounds()).count);
    try testClick(&app, app.panelControls(app.panelBounds()), .larger);
    try std.testing.expectEqual(@as(f64, 2), app.pencil_diameter);
    try std.testing.expectEqual(@as(f64, 8), app.diameter);
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .tool = .brush });
    for ([_]Preset{ .flat, .soft, .round }) |preset| {
        try testClick(&app, app.panelControls(app.panelBounds()), .{ .preset = preset });
        try std.testing.expectEqual(preset, app.preset);
    }
    for ([_]stroke_input.Mode{ .stabilized, .direct, .spline }) |mode| {
        try testClick(&app, app.panelControls(app.panelBounds()), .cycle_path);
        try std.testing.expectEqual(mode, app.path_mode);
    }
}

test "radial tool selection cancels at center and selects by direction" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.tool = .ellipse;
    app.radialDown(.middle, 4, 4);
    try std.testing.expect(app.radial_open);
    app.radialUp(.middle, 4, 4);
    try std.testing.expectEqual(Tool.ellipse, app.tool);
    try std.testing.expect(!app.radial_open);
    app.radialDown(.middle, 300, 200);
    app.radialUp(.middle, 300, 120);
    try std.testing.expectEqual(Tool.brush, app.tool);
    app.radialDown(.middle, 300, 200);
    app.radialUp(.middle, 380, 120);
    try std.testing.expectEqual(Tool.eraser, app.tool);
    app.mode = .studio;
    app.radialDown(.middle, 300, 200);
    try std.testing.expect(!app.radial_open);
    app.mode = .immersive;
    app.key('Q', false);
    try std.testing.expectEqual(RadialTrigger.back, app.radial_trigger);
    app.radialDown(.middle, 300, 200);
    try std.testing.expect(!app.radial_open);
    app.radialDown(.back, 300, 200);
    try std.testing.expect(app.radial_open);
    app.radialUp(.forward, 220, 200);
    try std.testing.expect(app.radial_open);
    app.radialUp(.back, 220, 280);
    try std.testing.expectEqual(Tool.fill, app.tool);
    app.radialDown(.back, 300, 200);
    app.key('Q', false);
    try std.testing.expectEqual(RadialTrigger.forward, app.radial_trigger);
    try std.testing.expect(!app.radial_open);
    app.radialDown(.forward, 300, 200);
    app.cancelStroke();
    try std.testing.expect(!app.radial_open);
}

test "immersive panel bounds remain valid in tiny windows" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(8, 40);
    _ = app.move(0, 20);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.showPanel(.layers);
    const bounds = app.panelBounds();
    try std.testing.expect(bounds.left >= 0);
    try std.testing.expect(bounds.width >= 1);
    try std.testing.expect(bounds.left + bounds.width <= app.viewport_width);
    app.radialDown(.middle, 0, 0);
    try std.testing.expect(app.radial_open);
    try std.testing.expect(app.radial_x >= 0 and app.radial_x <= app.viewport_width);
    try std.testing.expect(app.radial_y >= 0 and app.radial_y <= app.viewport_height);
    app.radialUp(.middle, 0, 0);
}

test "recall panel actions use visible rows and outside clicks return to canvas" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.tool = .fill;
    app.showPanel(.tools);
    try testClick(&app, app.panelControls(app.panelBounds()), .{ .tool = .brush });
    try std.testing.expectEqual(Tool.brush, app.tool);
    try std.testing.expectEqual(RecallPanel.tools, app.panel);
    app.down(300, 200);
    try std.testing.expect(app.dragging);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.up(304, 204);
    try std.testing.expect(app.dirty);
}

test "panel hit testing ends at the visible clipped panel boundary" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 140);
    app.panel = .colors;
    const bounds = app.panelBounds();
    try std.testing.expectEqual(@as(i32, 51), bounds.height);
    try std.testing.expect(bounds.bottom() < app.statusTop());
    _ = app.move(bounds.left + 12, bounds.top + bounds.height + 1);
    try std.testing.expect(app.expirePanelAt(app.panel_close_at orelse return error.ExpectedDismissal));
    try std.testing.expectEqual(RecallPanel.none, app.panel);

    app.panel = .colors;
    const bottom = bounds.top + bounds.height;
    app.down(bounds.left + 12, bottom + 1);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    try std.testing.expect(app.dragging);
    try std.testing.expectEqual(palette[0], app.color);
    app.cancelStroke();
}

test "immersive HUD routes colors and studio toggle and live outlines track the canvas" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    try std.testing.expectEqual(@as(i32, 50), app.canvasTop());
    try testClick(&app, app.toolbar(), .{ .panel = .colors });
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);
    try testClick(&app, app.toolbar(), .{ .panel = .tools });
    try std.testing.expectEqual(palette[0], app.color);
    try std.testing.expectEqual(RecallPanel.tools, app.panel);
    app.key('C', false);
    try std.testing.expect(app.boundsFor(.tools) != null and app.boundsFor(.colors) == null);
    app.closePanel();

    app.tool = .rectangle;
    app.down(16 + 10, app.canvasTop() + 12);
    _ = app.move(16 + 40, app.canvasTop() + 32);
    const outline = app.liveOutline() orelse return error.ExpectedLiveOutline;
    try std.testing.expectEqual(@as(i32, 50 + 12), outline.top);
    try std.testing.expectEqual(@as(i32, 31), outline.width);
    try std.testing.expectEqual(@as(i32, 21), outline.height);
    app.cancelStroke();
    try std.testing.expect(app.liveOutline() == null);

    app.panel = .layers;
    app.key(0x70, false);
    _ = app.move(320, 200);
    try std.testing.expectEqual(RecallPanel.layers, app.panel);
    app.key(0x70, false);
    _ = app.move(320, 200);
    try std.testing.expect(app.expirePanelAt(app.panel_close_at orelse return error.ExpectedDismissal));
    try std.testing.expectEqual(RecallPanel.none, app.panel);

    try testClick(&app, app.toolbar(), .mode);
    try std.testing.expectEqual(WorkspaceMode.studio, app.mode);
    app.key('C', false);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.key('M', false);
    try std.testing.expectEqual(WorkspaceMode.immersive, app.mode);
    app.tool = .line;
    app.down(16 + 12, app.canvasTop() + 14);
    _ = app.move(16 + 44, app.canvasTop() + 34);
    const studio_line = app.liveOutline() orelse return error.ExpectedLiveOutline;
    try std.testing.expectEqual(@as(i32, 50 + 14), studio_line.start_y);
    try std.testing.expectEqual(@as(i32, 50 + 34), studio_line.end_y);
    app.key('M', false);
    try std.testing.expectEqual(WorkspaceMode.immersive, app.mode);
    app.cancelStroke();
    app.key('M', false);
    try std.testing.expectEqual(@as(i32, 132), app.canvasTop());
    app.cancelStroke();
}

test "narrow toolbar keeps drawer entries reachable without overlapping" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    for ([_]i32{ 240, 300, 320, 370, 589, 590, 640, 850, 1100 }) |width| {
        app.resize(width, 480);
        for ([_]WorkspaceMode{ .immersive, .studio }) |mode| {
            app.mode = mode;
            const controls = app.toolbar();
            try testClick(&app, controls, .market);
            try std.testing.expectEqual(Dialog.market, app.dialog);
            app.key(27, false);
            try std.testing.expectEqual(Dialog.none, app.dialog);
            for (controls.items(), 0..) |control, index| {
                try std.testing.expect(control.bounds.height <= 29 and control.bounds.bottom() < app.canvasTop());
                try std.testing.expect(control.bounds.left >= 0 and control.bounds.right() <= width);
                for (controls.items()[index + 1 ..]) |other| {
                    try std.testing.expect(control.bounds.right() <= other.bounds.left or other.bounds.right() <= control.bounds.left or
                        control.bounds.bottom() <= other.bounds.top or other.bounds.bottom() <= control.bounds.top);
                }
            }
            for ([_]RecallPanel{ .document, .layers, .tools, .colors, .history }) |panel| {
                try testClick(&app, controls, .{ .panel = panel });
                try std.testing.expectEqual(panel, app.panel);
                try std.testing.expect(!app.dragging);
                if (panel == .tools and width < compact_toolbar_width) {
                    const tools = app.panelControls(app.panelBounds());
                    const diameter = app.diameter;
                    try testClick(&app, tools, .larger);
                    try std.testing.expectEqual(diameter + 1, app.diameter);
                    try testClick(&app, tools, .smaller);
                    try std.testing.expectEqual(diameter, app.diameter);
                }
                try testClick(&app, controls, .{ .panel = panel });
                try std.testing.expectEqual(RecallPanel.none, app.panel);
            }
        }
    }
    app.mode = .immersive;
    try testClick(&app, app.toolbar(), .mode);
    try std.testing.expectEqual(WorkspaceMode.studio, app.mode);
}

test "window layout keeps all controls and hints apart at supported boundary sizes" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    for (0..4) |_| app.activate(.add_layer);
    for ([_]i32{ ui.min_window_width, 320, 589, 590, 639, 640, 849, 850, 1100, 1600 }) |width| {
        for ([_]i32{ ui.min_window_height, 480, 820 }) |height| {
            app.resize(width, height);
            for ([_]WorkspaceMode{ .immersive, .studio }) |mode| {
                app.mode = mode;
                const toolbar_controls = app.toolbar();
                for ([_]RecallPanel{ .layers, .history, .tools, .document, .colors }) |panel| {
                    app.panel = panel;
                    const bounds = app.panelBounds();
                    const controls = app.panelControls(bounds);
                    const count: usize = switch (panel) {
                        .layers => 23,
                        .document => 8,
                        .history => 4 + app.history.visible(bounds),
                        .tools => 24,
                        .colors => if (bounds.height < full_palette_height) 23 else 26,
                        .none => unreachable,
                    };
                    try std.testing.expectEqual(count, controls.count);
                    try std.testing.expect(bounds.top >= app.canvasTop() and bounds.bottom() < app.statusTop());
                    for (controls.items(), 0..) |control, index| {
                        try std.testing.expect(bounds.contains(control.bounds.left, control.bounds.top));
                        try std.testing.expect(bounds.contains(control.bounds.right() - 1, control.bounds.bottom() - 1));
                        for (controls.items()[index + 1 ..]) |other| try std.testing.expect(!control.bounds.overlaps(other.bounds));
                        const hint = app.hintBounds(control.bounds, 112, true) orelse {
                            std.debug.print("No hint at {d}x{d} {t} {t}: {any}\n", .{ width, height, mode, panel, bounds });
                            return error.ExpectedDrawerHint;
                        };
                        try std.testing.expect(!hint.overlaps(bounds));
                    }
                    for (toolbar_controls.items()) |control| {
                        try std.testing.expect(!control.bounds.overlaps(bounds));
                        const hint = app.hintBounds(control.bounds, 132, false) orelse return error.ExpectedToolbarHint;
                        try std.testing.expect(!hint.overlaps(bounds) and hint.top >= app.canvasTop() and hint.bottom() < app.viewport_height - status_info_height);
                    }
                }
            }
            app.mode = .immersive;
            for ([_][2]i32{ .{ 0, 0 }, .{ width - 1, height - 1 } }) |point| {
                app.placeRadial(point[0], point[1]);
                const face = app.radialFace();
                const ring = face.bounds();
                try std.testing.expect(ring.left >= 0 and ring.right() <= width);
                try std.testing.expect(ring.top >= app.canvasTop() and ring.bottom() <= app.statusTop());
                for (wheel, 0..) |_, index| {
                    const bounds = face.iconBounds(index);
                    try std.testing.expect(ring.contains(bounds.left, bounds.top));
                    try std.testing.expect(ring.contains(bounds.right() - 1, bounds.bottom() - 1));
                    for (index + 1..wheel.len) |other| try std.testing.expect(!bounds.overlaps(face.iconBounds(other)));
                }
            }
        }
    }
}

test "version one settings with only a primary color still restore" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.editColor(true);
    app.setColor(0xff000080);
    try app.restoreSettings(
        \\{"version":1,"tool":"brush","color":1234,"diameter":8,"pencil_diameter":2,
        \\"preset":"round","path_mode":"spline","mode":"studio","timeline_open":false,
        \\"onion_enabled":false,"pinned":[false,false,false,false,false],"favorites":{}}
    );
    try std.testing.expect(!app.editing_right and app.color_mode == .rgb);
    try std.testing.expectEqual(1234, app.mouseColor(false));
    try std.testing.expectEqual(palette[1], app.mouseColor(true));
}

test "RGB and HSV fields, sliders and alpha target just one mouse button at both panel sizes" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.mode = .studio;
    app.showPersistentPanel(.colors);
    for ([_][2]i32{ .{ 240, 400 }, .{ 1100, 900 } }) |size| {
        app.resize(size[0], size[1]);
        const bounds = app.panelBounds();
        const layout = PaletteLayout.init(bounds).?;
        try testClick(&app, app.panelControls(bounds), .{ .edit_right = true });
        app.setColor(0x000000ff);
        try testClick(&app, app.panelControls(bounds), .{ .color_mode = .rgb });
        const controls = app.panelControls(bounds);
        try std.testing.expectEqual(if (layout.compact) @as(usize, 15) else 26, controls.count);
        for (controls.items(), 0..) |control, index| {
            try std.testing.expect(bounds.contains(control.bounds.right() - 1, control.bounds.bottom() - 1));
            for (controls.items()[index + 1 ..]) |other| try std.testing.expect(!control.bounds.overlaps(other.bounds));
            for (0..4) |row| try std.testing.expect(!control.bounds.overlaps(layout.track(row)));
        }
        const track = layout.track(0);
        app.down(track.left, track.top);
        app.buttonUp(true, track.left, track.top);
        try std.testing.expect(app.color_drag != null);
        app.up(track.right() - 1, track.top);
        try std.testing.expectEqual(0xff0000ff, app.color);
        try testClick(&app, app.panelControls(bounds), .{ .channel = .alpha });
        for ("128") |digit| app.character(digit);
        app.key(13, false);
        try std.testing.expectEqual(0xff000080, app.color);
        try testClick(&app, app.panelControls(bounds), .{ .color_mode = .hsv });
        try std.testing.expectEqual(0xff000080, app.color);
        try testClick(&app, app.panelControls(bounds), .{ .channel = .hue });
        for ("361") |digit| app.character(digit);
        app.key(13, false);
        try std.testing.expect(app.hex_error and app.hex_editing);
        app.key('A', true);
        for ("120") |digit| app.character(digit);
        app.key(13, false);
        try std.testing.expectEqual(0x00ff0080, app.color);
        const alpha = layout.track(3);
        app.down(alpha.right() - 1, alpha.top);
        app.up(alpha.left, alpha.top);
        try std.testing.expectEqual(0x00ff0000, app.color);
        if (layout.compact) try testClick(&app, app.panelControls(bounds), .{ .color_mode = null });
        try testClick(&app, app.panelControls(bounds), .{ .edit_right = false });
        try std.testing.expectEqual(palette[0], app.color);
        try std.testing.expectEqual(0x00ff0000, app.mouseColor(true));
        try std.testing.expect(!app.dirty and !app.dragging);
    }
}

test "HEX drafts and color drags keep the active color synchronized without painting" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(ui.min_window_width, ui.min_window_height);
    app.mode = .studio;
    app.showPersistentPanel(.colors);
    const layout = PaletteLayout.init(app.panelBounds()) orelse return error.ExpectedPalette;
    app.down(layout.hex.left + 5, layout.hex.top + 5);
    for ("#BEEF00zz") |character| {
        app.key(std.ascii.toUpper(character), false);
        app.character(character);
    }
    app.key(13, false);
    try std.testing.expect(app.hex_error and app.hex_editing);
    try std.testing.expectEqual(palette[0], app.color);
    try std.testing.expectEqual(Tool.brush, app.tool);
    app.key('A', true);
    for ("FF000080") |character| app.character(character);
    app.down(layout.apply.left + 5, layout.apply.top + 5);
    try std.testing.expectEqual(@as(u32, 0xff000080), app.color);
    try std.testing.expectEqual(app.color >> 8, app.hsv.rgb());
    app.down(layout.hex.left + 5, layout.hex.top + 5);
    app.character('F');
    app.key(27, false);
    try std.testing.expectEqual(@as(u32, 0xff000080), app.color);
    try std.testing.expectEqual(RecallPanel.colors, app.panel);

    const center_x = layout.disc.left + @divTrunc(layout.disc.width, 2);
    const center_y = layout.disc.top + @divTrunc(layout.disc.height, 2);
    app.down(center_x, center_y);
    try std.testing.expectEqual(@as(u32, 0xffffff80), app.color);
    app.up(-100, center_y);
    try std.testing.expectEqual(@as(u32, 0x00ffff80), app.color);
    app.down(layout.value.left + 5, layout.value.top + 5);
    app.up(layout.value.left - 50, layout.value.top);
    try std.testing.expectEqual(@as(u32, 0x00000080), app.color);
    var buffer: [9]u8 = undefined;
    try std.testing.expectEqualStrings("#00000080", app.hexLabel(&buffer));
    const swatch = layout.swatch(7);
    app.rightDown(false, swatch.left + 5, swatch.top + 5);
    try std.testing.expectEqual(palette[7], app.mouseColor(true));
    try std.testing.expectEqual(0x00000080, app.mouseColor(false));
    app.editColor(false);
    app.down(swatch.left + 5, swatch.top + 5);
    try std.testing.expectEqual(palette[7], app.color);
    try std.testing.expectEqual(app.color >> 8, app.hsv.rgb());
    try std.testing.expect(!app.dragging and !app.dirty and app.color_drag == null);
}

test "annulus has a transparent center and its icons match pointer selection" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(ui.min_window_width, ui.min_window_height);
    for ([_][2]i32{ .{ 120, 185 }, .{ 4, 4 }, .{ 239, 399 } }) |origin| {
        app.beginRadial(origin[0], origin[1]);
        const face = app.radialFace();
        const horizontal = ui.number(face.horizontal);
        const vertical = ui.number(face.vertical);
        try std.testing.expectEqual(@as(f32, 0), face.sample(horizontal, vertical).alpha);
        try std.testing.expectEqual(@as(f32, 0.5), face.sample(horizontal, vertical - radial_inner).alpha);
        try std.testing.expectEqual(@as(f32, 0.5), face.sample(horizontal, vertical - radial_outer).alpha);
        try std.testing.expect(app.radialSelection() == null);
        _ = app.move(face.horizontal, face.vertical);
        try std.testing.expect(app.radialSelection() == null);
        for (wheel, 0..) |_, index| {
            const bounds = face.iconBounds(index);
            _ = app.move(bounds.left + 12, bounds.top + 12);
            try std.testing.expectEqual(@as(?usize, index), app.radialSelection());
        }
        app.cancelStroke();
    }
}

test "button icons and full labels form one centered group" {
    const bounds: Rect = .{ .left = 13, .top = 20, .width = 101, .height = 34 };
    const content = App.controlContent(bounds, 46);
    try std.testing.expect(content.label);
    try std.testing.expectEqual(bounds.right() - content.icon.right() - 6 - 46, content.icon.left - bounds.left);
    try std.testing.expectEqual(bounds.top + 8, content.icon.top);
    const compact = App.controlContent(.{ .width = 37, .height = 34 }, 46);
    try std.testing.expect(!compact.label);
    try std.testing.expectEqual(@as(i32, 10), compact.icon.left);
}

const DialogTestCanvas = struct {
    width: i32 = ui.min_window_width,
    height: i32 = ui.min_window_height,

    pub fn textWidth(_: DialogTestCanvas, value: []const u8) i32 {
        var width: i32 = 0;
        for (value) |byte| {
            if (byte < 0x80) width += 8 else if (byte >= 0xc0) width += 15;
        }
        return width;
    }

    pub fn labelText(_: DialogTestCanvas, value: []const u8, _: []const u8) []const u8 {
        return value;
    }
};

test "minimum window fits wrapped dialog content and shares hit targets with rendering" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    const canvas: DialogTestCanvas = .{};
    app.resize(canvas.width, canvas.height);
    app.mode = .studio;
    const cases = [_]struct { dialog: Dialog, message: []const u8 }{
        .{ .dialog = .open, .message = "Introduce la ruta del archivo" },
        .{ .dialog = .save, .message = "输入保存路径\n.pzdoc, .png, .ora…" },
        .{ .dialog = .confirm_new, .message = "Discard unsaved changes?" },
        .{ .dialog = .confirm_open, .message = "Niet-opgeslagen wijzigingen verwerpen?" },
        .{ .dialog = .confirm_quit, .message = "未保存の変更を破棄しますか？" },
    };
    for (cases) |example| {
        const dialog = example.dialog;
        app.dialog = dialog;
        const message = example.message;
        const layout = app.dialogLayout(canvas, message);
        errdefer std.debug.print("Dialog {t} layout: {any}\n", .{ dialog, layout });
        try std.testing.expect(layout.bounds.top >= app.canvasTop() and layout.bounds.bottom() + 5 <= app.statusTop());
        var remaining = message;
        var line_count: i32 = 0;
        while (remaining.len != 0) : (line_count += 1) {
            const line = ui.wrapLine(canvas, layout.message.width, &remaining);
            try std.testing.expect(canvas.textWidth(line) <= layout.message.width);
        }
        try std.testing.expectEqual(line_count * dialog_line_height, layout.message.height);
        try std.testing.expect(layout.message.bottom() <= layout.cancel.top);
        if (app.dialogHasPath()) {
            try std.testing.expect(layout.message.bottom() < layout.field.top);
            try std.testing.expect(layout.field.bottom() < layout.cancel.top);
        }
        try std.testing.expect(!layout.cancel.overlaps(layout.accept));
        const actual = app.dialogLayout(canvas, app.text(app.dialogMessage()));
        app.dialogClick(canvas, actual.cancel.left + 1, actual.cancel.top + 1);
        try std.testing.expectEqual(Dialog.none, app.dialog);
    }
    app.dialog = .confirm_open;
    const confirmation = app.dialogLayout(canvas, app.text(app.dialogMessage()));
    var discard_label: []const u8 = "변경 버리기";
    const label_width = confirmation.accept.width - 10;
    try std.testing.expect(canvas.textWidth(discard_label) > label_width);
    try std.testing.expectEqual(2 * status_line_height, confirmation.accept.height);
    try std.testing.expectEqualStrings("변경", ui.wrapLine(canvas, label_width, &discard_label));
    try std.testing.expectEqualStrings("버리기", ui.wrapLine(canvas, label_width, &discard_label));
    try std.testing.expectEqualStrings("", discard_label);
    app.dialogClick(canvas, confirmation.accept.left + 1, confirmation.accept.top + 1);
    try std.testing.expectEqual(Dialog.open, app.dialog);
    app.key(13, false);
    try std.testing.expectEqual(Dialog.open, app.dialog);
    try std.testing.expectEqual(@as(?Key, .dialog_file_missing), app.dialog_error);
    const failed = app.dialogLayout(canvas, app.text(app.dialogMessage()));
    try std.testing.expect(failed.field.bottom() < failed.failure.top and failed.failure.bottom() < failed.cancel.top);
    var failure_text: []const u8 = "No se pudo guardar el archivo";
    _ = ui.wrapLine(canvas, failed.failure.width, &failure_text);
    try std.testing.expect(failure_text.len != 0);
    _ = ui.wrapLine(canvas, failed.failure.width, &failure_text);
    try std.testing.expectEqualStrings("", failure_text);
    app.key(27, false);
    try std.testing.expectEqual(Dialog.none, app.dialog);
    try std.testing.expectEqual(@as(?Key, null), app.dialog_error);
}

test "compact status reserves room for two translated lines and the document summary" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    const canvas: DialogTestCanvas = .{};
    app.resize(canvas.width, canvas.height);
    const detail_height = canvas.height - status_info_height - app.statusTop();
    try std.testing.expectEqual(2 * status_line_height, detail_height);
    var detail: []const u8 = "Ctrl+Z rückgängig  Ctrl+S speichern";
    const available = canvas.width - 24;
    try std.testing.expectEqualStrings("Ctrl+Z rückgängig", ui.wrapLine(canvas, available, &detail));
    try std.testing.expectEqualStrings("Ctrl+S speichern", ui.wrapLine(canvas, available, &detail));
    try std.testing.expectEqualStrings("", detail);
    app.resize(compact_status_width, canvas.height);
    try std.testing.expectEqual(canvas.height - status_info_height, app.statusTop());
}

test "drawer pin, close and blank surface do not paint over the document" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.showPersistentPanel(.tools);
    const unpinned = app.panelControls(app.panelBounds());
    try std.testing.expectEqual(icons.Icon.pin, unpinned.items()[0].icon);
    try testClick(&app, unpinned, .pin);
    try std.testing.expect(app.panel_pinned);
    try std.testing.expectEqual(icons.Icon.unpin, app.panelControls(app.panelBounds()).items()[0].icon);
    app.pointerLeft();
    try std.testing.expect(app.panel_close_at == null);
    const bounds = app.panelBounds();
    app.down(bounds.left + 24, bounds.top + 28);
    try std.testing.expect(!app.dragging and !app.dirty);
    const status = app.statusTop() + 3;
    app.down(app.imageLeft() + 10, status);
    try std.testing.expect(!app.dragging and !app.dirty);
    try testClick(&app, app.panelControls(bounds), .dismiss);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    try std.testing.expect(!app.panel_pinned and !app.dragging and !app.dirty);
}

test "edge recall stays suppressed throughout canvas and radial gestures" {
    var app = try App.init(std.testing.io);
    defer app.deinit();
    app.resize(640, 480);
    app.down(40, 100);
    try std.testing.expect(app.dragging);
    _ = app.move(0, 200);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.cancelStroke();
    app.radialDown(.middle, 200, 200);
    _ = app.move(0, 200);
    try std.testing.expect(app.radial_open);
    try std.testing.expectEqual(RecallPanel.none, app.panel);
    app.radialUp(.middle, 0, 200);
}
