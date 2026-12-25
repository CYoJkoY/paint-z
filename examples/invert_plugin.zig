const abi = @import("plugin_abi");

export fn paintz_effect_query(host_version: u32, output_size: u32, output: *abi.Effect) callconv(.c) u32 {
    if (host_version != abi.version or output_size != @sizeOf(abi.Effect)) return 0;
    output.* = .{ .render = invert };
    return abi.success;
}

fn invert(_: u32, _: u32, source: [*]const u8, destination: [*]u8, length: usize) callconv(.c) u32 {
    for (0..length / 4) |index| {
        const offset = index * 4;
        for (0..3) |channel| destination[offset + channel] = 255 - source[offset + channel];
    }
    return abi.success;
}
