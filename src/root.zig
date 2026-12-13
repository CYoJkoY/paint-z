pub const Color = @import("color.zig").Color;
pub const blend = @import("blend.zig");
pub const Surface = @import("surface.zig").Surface;
pub const Document = @import("document.zig").Document;
pub const Editor = @import("history.zig").Editor;
pub const tools = @import("tools.zig");
pub const codec = @import("codec.zig");
pub const project = @import("project.zig");
pub const transform = @import("transform.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
