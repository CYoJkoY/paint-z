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
