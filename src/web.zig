const std = @import("std");
const frontend = @import("frontend");
const core = @import("paintz");
const allocator = std.heap.wasm_allocator;
var session: ?frontend.Session = null;
var output: ?[]u8 = null;

fn replaceOutput(bytes: []u8) void {
    if (output) |old| allocator.free(old);
    output = bytes;
}

fn failure(err: anyerror) u32 {
    replaceOutput(allocator.dupe(u8, @errorName(err)) catch return 0);
    return 0;
}

fn current() !*frontend.Session {
    if (session) |*active| return active;
    session = try frontend.Session.init(allocator, 800, 600);
    return &session.?;
}

export fn pz_alloc(length: usize) usize {
    const bytes = allocator.alloc(u8, length) catch return 0;
    return @intFromPtr(bytes.ptr);
}

export fn pz_free(pointer: usize, length: usize) void {
    if (pointer != 0) allocator.free(@as([*]u8, @ptrFromInt(pointer))[0..length]);
}

fn input(pointer: usize, length: usize) []const u8 {
    if (length == 0) return &.{};
    return @as([*]const u8, @ptrFromInt(pointer))[0..length];
}

export fn pz_apply(pointer: usize, length: usize, rgba_pointer: usize, rgba_length: usize) u32 {
    const active = current() catch |err| return failure(err);
    active.applyJson(input(pointer, length), input(rgba_pointer, rgba_length)) catch |err| return failure(err);
    return 1;
}

export fn pz_open(pointer: usize, length: usize) u32 {
    const active = current() catch |err| return failure(err);
    active.open(input(pointer, length)) catch |err| return failure(err);
    return 1;
}

export fn pz_open_preview_snapshot(pointer: usize, length: usize) u32 {
    const active = current() catch |err| return failure(err);
    active.open(input(pointer, length)) catch |err| return failure(err);
    return 1;
}

export fn pz_preview(pointer: usize, length: usize, rgba_pointer: usize, rgba_length: usize) u32 {
    const active = current() catch |err| return failure(err);
    var preview = frontend.Session.init(allocator, 1, 1) catch |err| return failure(err);
    defer preview.deinit();
    var snapshot = active.editor.document.clone() catch |err| return failure(err);
    preview.editor.replaceDocument(snapshot) catch |err| {
        snapshot.deinit();
        return failure(err);
    };
    preview.applyJson(input(pointer, length), input(rgba_pointer, rgba_length)) catch |err| return failure(err);
    replaceOutput(preview.render(allocator) catch |err| return failure(err));
    return 1;
}

export fn pz_state() u32 {
    const active = current() catch |err| return failure(err);
    replaceOutput(active.state(allocator) catch |err| return failure(err));
    return 1;
}

export fn pz_histogram() u32 {
    const active = current() catch |err| return failure(err);
    replaceOutput(active.histogram(allocator) catch |err| return failure(err));
    return 1;
}

export fn pz_render() u32 {
    const active = current() catch |err| return failure(err);
    replaceOutput(active.render(allocator) catch |err| return failure(err));
    return 1;
}

export fn pz_mask() u32 {
    const active = current() catch |err| return failure(err);
    const document = &active.editor.document;
    const bytes = allocator.alloc(u8, @as(usize, document.width) * document.height) catch |err| return failure(err);
    for (0..document.height) |row| for (0..document.width) |column| {
        bytes[row * document.width + column] = if (document.selection) |selection| selection.coverage(@intCast(column), @intCast(row)) else 0;
    };
    replaceOutput(bytes);
    return 1;
}

export fn pz_history_thumbnail(id: usize) u32 {
    const active = current() catch |err| return failure(err);
    replaceOutput(active.historyThumbnail(allocator, id) catch |err| return failure(err));
    return 1;
}

export fn pz_encode(format: u32) u32 {
    const active = current() catch |err| return failure(err);
    if (format == 0) {
        replaceOutput(core.project.encode(allocator, active.editor.document) catch |err| return failure(err));
    } else if (format == 5) {
        replaceOutput(core.openraster.encode(allocator, active.editor.document) catch |err| return failure(err));
    } else {
        const selected: core.codec.Format = switch (format) {
            1 => .png,
            2 => .bmp,
            3 => .tga,
            4 => .ppm,
            6 => .jpeg,
            7 => .gif,
            8 => .webp,
            else => return failure(error.UnsupportedOutput),
        };
        var pixels = active.editor.document.composite() catch |err| return failure(err);
        defer pixels.deinit();
        replaceOutput(core.codec.encode(allocator, pixels, selected) catch |err| return failure(err));
    }
    return 1;
}

export fn pz_result() usize {
    return if (output) |bytes| @intFromPtr(bytes.ptr) else 0;
}

export fn pz_length() usize {
    return if (output) |bytes| bytes.len else 0;
}

export fn pz_dispose() void {
    if (session) |*active| active.deinit();
    session = null;
    if (output) |bytes| allocator.free(bytes);
    output = null;
}
