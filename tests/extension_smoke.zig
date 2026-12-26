const std = @import("std");
const host = @import("plugin_host");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.InvalidArguments;

    var brush = try host.loadExtension(init.io, init.gpa, args[1], .brush);
    defer brush.deinit();
    const coverage = try brush.brushSample(.{ .x = 12, .y = 24, .pressure = 0.8, .diameter = 16, .hardness = 0.5 });
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), coverage.coverage, 0.0001);

    var theme = try host.loadExtension(init.io, init.gpa, args[1], .theme);
    defer theme.deinit();
    const palette = try theme.themePalette(.{ .dark = 1, .high_contrast = 0 });
    try std.testing.expectEqual(@as(u32, 0x8bd3c7), palette.accent);

    var layout = try host.loadExtension(init.io, init.gpa, args[1], .layout);
    defer layout.deinit();
    const insets = try layout.layoutInsets(.{ .width = 1200, .height = 800 });
    try std.testing.expectEqual(@as(u16, 96), insets.left);

    var radial = try host.loadExtension(init.io, init.gpa, args[1], .radial_menu);
    defer radial.deinit();
    const menu = try radial.radialMenu();
    try std.testing.expectEqual(@as(u8, 1), menu.count);
    try std.testing.expectEqualStrings("Brush", menu.items[0].label[0..menu.items[0].label_length]);

    var typography = try host.loadExtension(init.io, init.gpa, args[1], .typography);
    defer typography.deinit();
    const font = try typography.fontStyle(.{ .platform = .linux });
    try std.testing.expectEqualStrings("DejaVu Sans", font.family[0..font.family_length]);
    var controls = try host.loadExtension(init.io, init.gpa, args[1], .controls);
    defer controls.deinit();
    const style = try controls.controlStyle(.{ .role = .tool, .width = 90, .height = 27, .state = 9, .surface = 0, .outline = 1, .foreground = 2 });
    try std.testing.expectEqual(@as(u32, 0x395b59), style.surface);
    var filter = try host.loadExtension(init.io, init.gpa, args[1], .stroke_filter);
    defer filter.deinit();
    const point = try filter.filterStroke(.{ .point = .{ .x = 32, .y = 8, .pressure = 0.75 }, .previous = .{ .x = 0, .y = 12, .pressure = 1 }, .first = 0 });
    try std.testing.expect(point.x == 30 and point.y == 9 and point.pressure == 0.75);

    var command = try host.loadExtension(init.io, init.gpa, args[1], .command);
    defer command.deinit();
    const spec = try command.commandSpec();
    try std.testing.expectEqual(@as(u32, 128), (try command.runCommand(spec.initial)).value);
    try std.testing.expectError(error.InvalidCommandValue, command.runCommand(101));
    var format = try host.loadExtension(init.io, init.gpa, args[1], .image_format);
    defer format.deinit();
    const registration = try format.imageFormat();
    try std.testing.expectEqualStrings("pzimg", registration.name());
    const payload = "\x89PNG\r\n\x1a\nexample";
    const wrapped = try format.convertImage(init.gpa, true, payload);
    defer init.gpa.free(wrapped);
    const restored = try format.convertImage(init.gpa, false, wrapped);
    defer init.gpa.free(restored);
    try std.testing.expectEqualStrings(payload, restored);
    try std.testing.expectError(error.PluginCallFailed, format.convertImage(init.gpa, false, "invalid"));

    var encoder = try host.loadExtension(init.io, init.gpa, args[1], .video_encoder);
    defer encoder.deinit();
    const frame = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    var response: [128]u8 = undefined;
    const header = try encoder.encoderMessage(.{ .operation = .begin, .width = 2, .height = 1, .frame_index = 1, .delay_centiseconds = 8, .payload_length = 3 }, "y4m", &response);
    try std.testing.expectEqualStrings("YUV4MPEG2 W2 H1 F100:8 Ip A1:1 Cmono\n", header);
    const encoded = try encoder.encoderMessage(.{ .operation = .frame, .width = 2, .height = 1, .frame_index = 0, .delay_centiseconds = 8, .payload_length = frame.len }, &frame, &response);
    try std.testing.expectEqualStrings("FRAME\n\xe8\xe4", encoded);
    try std.testing.expectError(error.PluginCallFailed, encoder.encoderMessage(.{ .operation = .frame, .width = 2, .height = 1, .frame_index = 1, .delay_centiseconds = 9, .payload_length = frame.len }, &frame, &response));
    const aborted = try encoder.encoderMessage(.{ .operation = .abort, .width = 2, .height = 1, .frame_index = 0, .delay_centiseconds = 0, .payload_length = 0 }, &.{}, &response);
    try std.testing.expectEqual(@as(usize, 0), aborted.len);
}
