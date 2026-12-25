const std = @import("std");
const builtin = @import("builtin");
const abi = @import("plugin_abi");
const paintz = @import("paintz");
const frontend = @import("frontend");

const WindowsLibrary = struct {
    const Windows = std.os.windows;
    const search_plugin_directory = 0x100;
    const search_system32 = 0x800;

    extern "kernel32" fn LoadLibraryExW([*:0]const u16, ?Windows.HANDLE, u32) callconv(.winapi) ?Windows.HMODULE;
    extern "kernel32" fn GetProcAddress(Windows.HMODULE, [*:0]const u8) callconv(.winapi) ?abi.Query;
    extern "kernel32" fn FreeLibrary(Windows.HMODULE) callconv(.winapi) c_int;

    handle: Windows.HMODULE,

    fn open(allocator: std.mem.Allocator, path: []const u8) !WindowsLibrary {
        const wide = try std.unicode.wtf8ToWtf16LeAllocZ(allocator, path);
        defer allocator.free(wide);
        return .{ .handle = LoadLibraryExW(wide, null, search_plugin_directory | search_system32) orelse return error.PluginLoadFailed };
    }

    fn query(self: *WindowsLibrary) ?abi.Query {
        return GetProcAddress(self.handle, abi.query_symbol);
    }

    fn close(self: *WindowsLibrary) void {
        _ = FreeLibrary(self.handle);
    }
};

const LinuxLibrary = struct {
    handle: std.DynLib,

    fn open(_: std.mem.Allocator, path: []const u8) !LinuxLibrary {
        return .{ .handle = std.DynLib.open(path) catch return error.PluginLoadFailed };
    }

    fn query(self: *LinuxLibrary) ?abi.Query {
        return self.handle.lookup(abi.Query, abi.query_symbol);
    }

    fn close(self: *LinuxLibrary) void {
        self.handle.close();
    }
};

const Library = if (builtin.os.tag == .windows) WindowsLibrary else LinuxLibrary;

fn negotiate(query: abi.Query) !abi.Render {
    var effect: abi.Effect = .{ .abi_version = 0, .struct_size = 0 };
    if (query(abi.version, @sizeOf(abi.Effect), &effect) != abi.success) return error.PluginAbiRejected;
    if (effect.abi_version != abi.version or effect.struct_size != @sizeOf(abi.Effect)) return error.PluginAbiMismatch;
    return effect.render orelse error.PluginMissingRender;
}

pub fn apply(io: std.Io, editor: *paintz.Editor, path: []const u8) !void {
    var edit = try editor.begin("Native plugin effect");
    defer edit.deinit();
    const document = &edit.document;
    const pixels = try document.editablePixels();
    var local_selection: ?paintz.Selection = null;
    defer if (local_selection) |*mask| mask.deinit();
    if (document.selection) |*mask| {
        const offset = document.offset(document.active);
        if (offset.horizontal != 0 or offset.vertical != 0) {
            local_selection = try mask.inLayer(document.allocator, offset.horizontal, offset.vertical);
        }
    }
    const selection: ?*const paintz.Selection = if (local_selection) |*mask| mask else if (document.selection) |*mask| mask else null;
    if (selection) |mask| if (mask.bounds() == null) return;

    if (path.len == 0 or std.mem.findScalar(u8, path, 0) != null) return error.InvalidPluginPath;
    const allocator = document.allocator;
    const absolute = try std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator);
    defer allocator.free(absolute);
    var library = try Library.open(allocator, absolute);
    defer library.close();
    const render = try negotiate(library.query() orelse return error.PluginMissingEntry);
    const replacement = try renderPixels(allocator, render, pixels.*, selection);
    pixels.deinit();
    pixels.* = replacement;
    try edit.commit();
}

fn renderPixels(allocator: std.mem.Allocator, render: abi.Render, source: paintz.Surface, selection: ?*const paintz.Selection) !paintz.Surface {
    const input = try frontend.surfaceToRgba(allocator, source);
    defer allocator.free(input);
    const destination = try allocator.dupe(u8, input);
    defer allocator.free(destination);
    if (render(source.width, source.height, input.ptr, destination.ptr, destination.len) != abi.success) return error.PluginRenderFailed;
    if (selection) |mask| {
        for (0..source.height) |row| for (0..source.width) |column| {
            const coverage = mask.coverage(@intCast(column), @intCast(row));
            if (coverage == 255) continue;
            const offset = (row * source.width + column) * 4;
            const pixel = destination[offset..][0..4];
            const original = input[offset..][0..4];
            const color = paintz.effects.mix(paintz.Color.rgba(original[0], original[1], original[2], original[3]), paintz.Color.rgba(pixel[0], pixel[1], pixel[2], pixel[3]), coverage);
            pixel.* = .{ color.red, color.green, color.blue, color.alpha };
        };
    }
    return frontend.surfaceFromRgba(allocator, source.width, source.height, destination);
}

const Probe = struct {
    fn reject(_: u32, _: u32, _: *abi.Effect) callconv(.c) u32 {
        return 0;
    }

    fn describe(comptime effect: abi.Effect) abi.Query {
        return &struct {
            fn query(version: u32, size: u32, output: *abi.Effect) callconv(.c) u32 {
                if (version != abi.version or size != @sizeOf(abi.Effect)) return 0;
                output.* = effect;
                return abi.success;
            }
        }.query;
    }

    fn paint(width: u32, height: u32, input: [*]const u8, output: [*]u8, length: usize) callconv(.c) u32 {
        if (width != 2 or height != 1 or length != 8 or input == @as([*]const u8, output)) return 0;
        output[0] = 200;
        output[4] = 200;
        return abi.success;
    }

    fn fail(_: u32, _: u32, _: [*]const u8, output: [*]u8, _: usize) callconv(.c) u32 {
        output[0] = 200;
        return 0;
    }
};

test "plugin ABI rejects refusal, wrong versions or sizes, and absent callbacks" {
    try std.testing.expectError(error.PluginAbiRejected, negotiate(Probe.reject));
    try std.testing.expectError(error.PluginAbiMismatch, negotiate(Probe.describe(.{ .abi_version = abi.version + 1, .render = Probe.paint })));
    try std.testing.expectError(error.PluginAbiMismatch, negotiate(Probe.describe(.{ .struct_size = 0, .render = Probe.paint })));
    try std.testing.expectError(error.PluginMissingRender, negotiate(Probe.describe(.{})));
    try std.testing.expectEqual(@as(abi.Render, Probe.paint), try negotiate(Probe.describe(.{ .render = Probe.paint })));
}

test "plugin receives independent borrowed buffers and only successful selected pixels survive" {
    const allocator = std.testing.allocator;
    const original = paintz.Color.rgba(20, 40, 60, 255);
    var source = try paintz.Surface.init(allocator, 2, 1);
    defer source.deinit();
    try source.set(0, 0, original);
    try source.set(1, 0, original);
    var selection = try paintz.Selection.init(allocator, 2, 1);
    defer selection.deinit();
    try selection.mask.set(0, 0, paintz.Color.rgba(0, 0, 0, 128));
    var rendered = try renderPixels(allocator, Probe.paint, source, &selection);
    defer rendered.deinit();
    try std.testing.expectEqual(paintz.effects.mix(original, paintz.Color.rgba(200, 40, 60, 255), 128), rendered.get(0, 0));
    try std.testing.expectEqual(original, rendered.get(1, 0));
    try std.testing.expectError(error.PluginRenderFailed, renderPixels(allocator, Probe.fail, source, null));
    try std.testing.expectEqual(original, source.get(0, 0));
}
