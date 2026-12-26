const std = @import("std");
const windows = @import("builtin").os.tag == .windows;
const api = @import("paint_z_api");
const abi = @import("plugin_abi");
const host = @import("plugin_host");
const storage = @import("market_store.zig");

pub const Encoder = struct {
    path: [:0]u8,
    digest: [64]u8,

    pub fn init(io: std.Io, path: []const u8) !Encoder {
        const allocator = std.heap.page_allocator;
        const absolute = try std.Io.Dir.cwd().realPathFileAlloc(io, path, allocator);
        errdefer allocator.free(absolute);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, absolute, allocator, .limited(storage.max_bytes));
        defer allocator.free(bytes);
        return .{ .path = absolute, .digest = storage.digest(bytes) };
    }

    pub fn deinit(self: *Encoder) void {
        std.heap.page_allocator.free(self.path);
    }
};

pub const Cancellation = struct {
    const linux = std.os.linux;
    const win = std.os.windows;
    const Handle = if (windows) win.HANDLE else linux.fd_t;
    extern "kernel32" fn DuplicateHandle(win.HANDLE, win.HANDLE, win.HANDLE, *win.HANDLE, u32, i32, u32) callconv(.winapi) i32;
    extern "kernel32" fn TerminateProcess(win.HANDLE, u32) callconv(.winapi) i32;

    requested: std.atomic.Value(bool) = .init(false),
    mutex: std.Io.Mutex = .init,
    handle: ?Handle = null,

    fn attach(self: *Cancellation, io: std.Io, id: std.process.Child.Id) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (self.requested.load(.acquire)) return error.Cancelled;
        if (windows) {
            const owner = win.GetCurrentProcess();
            var copy: win.HANDLE = undefined;
            if (DuplicateHandle(owner, id, owner, &copy, 1, 0, 0) == 0) return error.ProcessHandleFailed;
            self.handle = copy;
        } else {
            const descriptor = linux.pidfd_open(id, 0);
            if (linux.errno(descriptor) == .SUCCESS) self.handle = @intCast(descriptor);
        }
    }

    fn detach(self: *Cancellation, io: std.Io) void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const handle = self.handle orelse return;
        if (windows) win.CloseHandle(handle) else _ = linux.close(handle);
        self.handle = null;
    }

    pub fn cancel(self: *Cancellation, io: std.Io) void {
        self.requested.store(true, .release);
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        const handle = self.handle orelse return;
        if (windows) {
            _ = TerminateProcess(handle, 1);
        } else {
            _ = linux.pidfd_send_signal(handle, .KILL, null, 0);
        }
    }
};

pub fn exportWithPlugin(io: std.Io, allocator: std.mem.Allocator, context: *api.pz_context, path: []const u8, delays: []const u16, format: []const u8, plugin: Encoder, replace: bool, cancelled: ?*Cancellation) !void {
    try checkCancellation(io, cancelled);
    if (delays.len == 0 or std.mem.findScalar(u16, delays, 0) != null) return error.InvalidFrameDelay;
    const executable = try std.process.executablePathAlloc(io, allocator);
    defer allocator.free(executable);
    var output = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = replace });
    defer output.deinit(io);
    var child = try std.process.spawn(io, .{
        .argv = &.{ executable, "--encoder-worker", plugin.path, &plugin.digest, format },
        .stdin = .pipe,
        .stdout = .{ .file = output.file },
        .stderr = .ignore,
        .create_no_window = true,
    });
    defer child.kill(io);
    if (cancelled) |token| try token.attach(io, child.id.?);
    defer if (cancelled) |token| token.detach(io);
    const pipe = child.stdin.?;
    const header = [_]u32{ api.pz_width(context), api.pz_height(context), @intCast(delays.len) };
    try pipe.writeStreamingAll(io, std.mem.asBytes(&header));
    try pipe.writeStreamingAll(io, std.mem.sliceAsBytes(delays));
    for (0..delays.len) |frame| {
        try checkCancellation(io, cancelled);
        if (api.pz_render_frame(context, frame) == 0) return error.FrameRenderFailed;
        var length: usize = 0;
        const pixels = api.pz_result(context, &length) orelse return error.FrameRenderFailed;
        if (length != @as(usize, header[0]) * header[1] * 4) return error.FrameRenderFailed;
        var offset: usize = 0;
        while (offset < length) {
            try checkCancellation(io, cancelled);
            const end = @min(length, offset + 65536);
            pipe.writeStreamingAll(io, pixels[offset..end]) catch return error.PluginCallFailed;
            offset = end;
        }
    }
    pipe.close(io);
    child.stdin = null;
    if (!(try child.wait(io)).success()) return error.PluginCallFailed;
    if (try output.file.length(io) == 0) return error.EmptyPluginVideo;
    try output.file.sync(io);
    try checkCancellation(io, cancelled);
    if (replace) try output.replace(io) else try output.link(io);
}

pub fn encoderWorker(io: std.Io, allocator: std.mem.Allocator, path: []const u8, expected: []const u8, format: []const u8) !void {
    var buffer: [8192]u8 = undefined;
    var input = std.Io.File.stdin().readerStreaming(io, &buffer);
    var header: [3]u32 = undefined;
    try input.interface.readSliceAll(std.mem.asBytes(&header));
    const width, const height, const count = header;
    if (width == 0 or height == 0 or width > 32768 or height > 32768 or count == 0 or count > 65536) return error.InvalidVideoDimensions;
    const size = std.math.cast(u32, @as(u64, width) * height * 4) orelse return error.FrameTooLarge;
    const delays = try allocator.alloc(u16, count);
    defer allocator.free(delays);
    try input.interface.readSliceAll(std.mem.sliceAsBytes(delays));
    if (std.mem.findScalar(u16, delays, 0) != null) return error.InvalidFrameDelay;
    var plugin = try Encoder.init(io, path);
    defer plugin.deinit();
    if (!std.mem.eql(u8, expected, &plugin.digest)) return error.PluginChanged;
    var encoder = try host.loadExtension(io, allocator, plugin.path, .video_encoder);
    defer encoder.deinit();
    const pixels = try allocator.alloc(u8, size);
    defer allocator.free(pixels);
    const response = try allocator.alloc(u8, abi.encoder_response_capacity);
    defer allocator.free(response);
    const output = std.Io.File.stdout();
    var message: abi.EncoderMessage = .{
        .operation = .begin,
        .width = width,
        .height = height,
        .frame_index = @intCast(delays.len),
        .delay_centiseconds = delays[0],
        .payload_length = @intCast(format.len),
    };
    var finished = false;
    errdefer if (!finished) {
        message.operation = .abort;
        message.payload_length = 0;
        message.frame_index = 0;
        message.delay_centiseconds = 0;
        _ = encoder.encoderMessage(message, &.{}, response) catch {};
    };
    var bytes = try encoder.encoderMessage(message, format, response);
    var has_output = bytes.len != 0;
    try output.writeStreamingAll(io, bytes);
    for (delays, 0..) |delay, frame| {
        try input.interface.readSliceAll(pixels);
        message.operation = .frame;
        message.frame_index = @intCast(frame);
        message.delay_centiseconds = delay;
        message.payload_length = size;
        bytes = try encoder.encoderMessage(message, pixels, response);
        has_output = has_output or bytes.len != 0;
        try output.writeStreamingAll(io, bytes);
    }
    message.operation = .finish;
    message.frame_index = @intCast(delays.len);
    message.delay_centiseconds = 0;
    message.payload_length = 0;
    bytes = try encoder.encoderMessage(message, &.{}, response);
    finished = true;
    if (!has_output and bytes.len == 0) return error.EmptyPluginVideo;
    try output.writeStreamingAll(io, bytes);
}

fn timestamps(allocator: std.mem.Allocator, delays: []const u16) ![]u8 {
    var expression: std.Io.Writer.Allocating = .init(allocator);
    defer expression.deinit();
    try expression.writer.writeAll("setpts=0");
    for (delays[0 .. delays.len - 1], 1..) |delay, index| {
        try expression.writer.print("+{d}*gte(N\\,{d})", .{ delay, index });
    }
    if (delays[delays.len - 1] > 1) try expression.writer.print("+{d}*gte(N\\,{d})", .{ delays[delays.len - 1] - 1, delays.len });
    try expression.writer.writeAll(",pad=ceil(iw/2)*2:ceil(ih/2)*2:0:0:white,format=yuv420p");
    return expression.toOwnedSlice();
}

pub fn exportMp4(io: std.Io, allocator: std.mem.Allocator, context: *api.pz_context, path: []const u8, delays: []const u16, replace: bool) !void {
    return exportMp4Cancellable(io, allocator, context, path, delays, replace, null);
}

pub fn exportMp4Cancellable(io: std.Io, allocator: std.mem.Allocator, context: *api.pz_context, path: []const u8, delays: []const u16, replace: bool, cancelled: ?*Cancellation) !void {
    try checkCancellation(io, cancelled);
    if (delays.len == 0 or std.mem.findScalar(u16, delays, 0) != null) return error.InvalidFrameDelay;
    const filter = try timestamps(allocator, delays);
    defer allocator.free(filter);
    var dimensions: [32]u8 = undefined;
    const size = try std.fmt.bufPrint(&dimensions, "{d}x{d}", .{ api.pz_width(context), api.pz_height(context) });
    var output = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = replace });
    defer output.deinit(io);
    var encoder = std.process.spawn(io, .{
        .argv = &.{ if (windows) "ffmpeg.exe" else "ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-f", "rawvideo", "-pixel_format", "rgba", "-video_size", size, "-framerate", "100", "-i", "pipe:0", "-vf", filter, "-fps_mode", "passthrough", "-enc_time_base", "1:100", "-c:v", "libx264", "-bf", "0", "-movflags", "+frag_keyframe+empty_moov+default_base_moof", "-f", "mp4", "pipe:1" },
        .stdin = .pipe,
        .stdout = .{ .file = output.file },
        .stderr = .ignore,
        .create_no_window = true,
    }) catch |err| return if (err == error.FileNotFound) error.MissingFfmpeg else err;
    defer encoder.kill(io);
    if (cancelled) |token| try token.attach(io, encoder.id.?);
    defer if (cancelled) |token| token.detach(io);
    const input = encoder.stdin.?;
    const row = try allocator.alloc(u8, @as(usize, api.pz_width(context)) * 4);
    defer allocator.free(row);
    var buffer: [32768]u8 = undefined;
    var pipe = input.writerStreaming(io, &buffer);
    for (delays, 0..) |delay, frame| {
        try checkCancellation(io, cancelled);
        if (api.pz_render_frame(context, frame) == 0) return error.FrameRenderFailed;
        var length: usize = 0;
        const pixels = api.pz_result(context, &length) orelse return error.FrameRenderFailed;
        if (length != row.len * api.pz_height(context)) return error.FrameRenderFailed;
        const data = pixels[0..length];
        const repeat: usize = if (frame == delays.len - 1 and delay > 1) 2 else 1;
        for (0..repeat) |_| {
            var offset: usize = 0;
            while (offset < data.len) : (offset += row.len) {
                try checkCancellation(io, cancelled);
                const source = data[offset..][0..row.len];
                for (0..row.len / 4) |pixel| {
                    const start = pixel * 4;
                    const alpha: u16 = source[start + 3];
                    for (0..3) |channel| row[start + channel] = @intCast((@as(u16, source[start + channel]) * alpha + 255 * (255 - alpha) + 127) / 255);
                    row[start + 3] = 255;
                }
                pipe.interface.writeAll(row) catch return error.Mp4EncodeFailed;
            }
        }
    }
    pipe.interface.flush() catch return error.Mp4EncodeFailed;
    input.close(io);
    encoder.stdin = null;
    if (!(try encoder.wait(io)).success()) return error.Mp4EncodeFailed;
    try output.file.sync(io);
    try checkCancellation(io, cancelled);
    if (replace) try output.replace(io) else try output.link(io);
}

fn checkCancellation(io: std.Io, cancelled: ?*Cancellation) !void {
    if (cancelled) |token| if (token.requested.load(.acquire)) return error.Cancelled;
    try io.checkCancel();
}

test "MP4 timestamps account for the final frame hold" {
    const filter = try timestamps(std.testing.allocator, &.{ 10, 22, 3 });
    defer std.testing.allocator.free(filter);
    try std.testing.expect(std.mem.startsWith(u8, filter, "setpts=0+10*gte(N\\,1)+22*gte(N\\,2)+2*gte(N\\,3),"));
}

test "MP4 exports variable frame timing and pads odd canvas dimensions when FFmpeg is installed" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const context = api.pz_create(3, 5) orelse return error.ContextCreationFailed;
    defer api.pz_destroy(context);
    for ([_][]const u8{ "{\"op\":\"add_frame\"}", "{\"op\":\"add_frame\"}" }) |command| {
        try std.testing.expectEqual(1, api.pz_apply(context, command.ptr, command.len, null, 0));
    }
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var absolute: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(io, &absolute);
    const path = try std.fs.path.join(allocator, &.{ absolute[0..length], "motion preview.mp4" });
    defer allocator.free(path);
    exportMp4(io, allocator, context, path, &.{ 10, 22, 3 }, false) catch |err| switch (err) {
        error.MissingFfmpeg => return error.SkipZigTest,
        else => return err,
    };
    const probe = std.process.run(allocator, io, .{ .argv = &.{ if (windows) "ffprobe.exe" else "ffprobe", "-v", "error", "-show_entries", "stream=codec_name,width,height,duration", "-of", "default=nw=1", path } }) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer allocator.free(probe.stdout);
    defer allocator.free(probe.stderr);
    try std.testing.expect(probe.term.success());
    var fields = std.mem.tokenizeAny(u8, probe.stdout, "\r\n");
    for ([_][]const u8{ "codec_name=h264", "width=4", "height=6", "duration=0.350000" }) |expected| {
        try std.testing.expectEqualStrings(expected, fields.next() orelse return error.MissingProbeField);
    }
    try std.testing.expect(fields.next() == null);
}
