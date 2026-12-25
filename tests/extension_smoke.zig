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
