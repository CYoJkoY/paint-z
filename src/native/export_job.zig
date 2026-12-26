const std = @import("std");
const api = @import("paint_z_api");
const preferences = @import("preferences.zig");
const motion = @import("motion.zig");
const Extension = @import("plugin_host").LoadedExtension;
const allocator = std.heap.page_allocator;

pub const Job = struct {
    context: *api.pz_context,
    path: []u8,
    delays: []u16,
    layer: bool,
    replace: bool,
    codec: ?Extension = null,
    encoder: ?motion.Encoder = null,
    future: ?std.Io.Future(void) = null,
    done: std.atomic.Value(bool) = .init(false),
    cancellation: motion.Cancellation = .{},
    result: anyerror!void = {},

    pub fn start(io: std.Io, context: *api.pz_context, path: []const u8, delays: []const u16, layer: bool, replace: bool, codec: ?Extension, encoder: ?motion.Encoder) !*Job {
        const snapshot = api.pz_snapshot(context) orelse return error.SnapshotFailed;
        errdefer api.pz_destroy(snapshot);
        const owned_path = try allocator.dupe(u8, path);
        errdefer allocator.free(owned_path);
        const owned_delays = try allocator.dupe(u16, delays);
        errdefer allocator.free(owned_delays);
        const self = try allocator.create(Job);
        errdefer allocator.destroy(self);
        self.* = .{ .context = snapshot, .path = owned_path, .delays = owned_delays, .layer = layer, .replace = replace, .codec = codec };
        if (encoder) |plugin| self.encoder = .{ .path = try allocator.dupeSentinel(u8, plugin.path, 0), .digest = plugin.digest };
        errdefer if (self.encoder) |*plugin| plugin.deinit();
        self.future = try io.concurrent(run, .{ self, io });
        return self;
    }

    fn run(self: *Job, io: std.Io) void {
        self.result = self.encode(io) catch |err| if (self.cancellation.requested.load(.acquire)) error.Cancelled else err;
        self.done.store(true, .release);
    }

    fn encode(self: *Job, io: std.Io) !void {
        const extension = std.fs.path.extension(self.path);
        if (extension.len < 2) return error.MissingExtension;
        if (self.cancellation.requested.load(.acquire)) return error.Cancelled;
        if (self.encoder) |plugin| {
            if (self.layer) return error.LayerVideoUnsupported;
            var format: [16]u8 = undefined;
            if (extension.len > format.len + 1) return error.InvalidVideoExtension;
            return motion.exportWithPlugin(io, allocator, self.context, self.path, self.delays, std.ascii.lowerString(&format, extension[1..]), plugin, self.replace, &self.cancellation);
        }
        if (std.ascii.eqlIgnoreCase(extension, ".mp4")) {
            if (self.layer) return error.LayerVideoUnsupported;
            return motion.exportMp4Cancellable(io, allocator, self.context, self.path, self.delays, self.replace, &self.cancellation);
        }
        return writeImage(io, self.context, self.path, self.layer, self.replace, self.codec, &self.cancellation.requested);
    }

    pub fn writeImage(io: std.Io, context: *api.pz_context, path: []const u8, layer: bool, replace: bool, codec: ?Extension, cancelled: ?*const std.atomic.Value(bool)) !void {
        const suffix = if (codec != null) "png" else std.fs.path.extension(path)[1..];
        const encode_fn = if (layer) &api.pz_encode_layer else &api.pz_encode;
        if (encode_fn(context, suffix.ptr, suffix.len) == 0) return error.EncodeFailed;
        if (cancelled) |flag| if (flag.load(.acquire)) return error.Cancelled;
        try io.checkCancel();
        var length: usize = 0;
        const data = api.pz_result(context, &length) orelse return error.EncodeFailed;
        const converted = if (codec) |plugin| try plugin.convertImage(allocator, true, data[0..length]) else null;
        defer if (converted) |bytes| allocator.free(bytes);
        if (cancelled) |flag| if (flag.load(.acquire)) return error.Cancelled;
        try io.checkCancel();
        try preferences.writeAtomic(io, path, converted orelse data[0..length], replace);
    }

    pub fn cancel(self: *Job, io: std.Io) void {
        self.cancellation.cancel(io);
    }

    pub fn deinit(self: *Job, io: std.Io) void {
        if (!self.done.load(.acquire)) self.cancel(io);
        if (self.future) |*future| _ = future.cancel(io);
        if (self.encoder) |*plugin| plugin.deinit();
        api.pz_destroy(self.context);
        allocator.free(self.path);
        allocator.free(self.delays);
        allocator.destroy(self);
    }
};

test "cancelled export never replaces an existing destination" {
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(std.testing.io, &buffer);
    const path = try std.fs.path.join(allocator, &.{ buffer[0..length], "painting.png" });
    defer allocator.free(path);
    try preferences.write(std.testing.io, path, "original");
    const context = api.pz_create(32, 32) orelse return error.CreateFailed;
    defer api.pz_destroy(context);
    var job: Job = .{ .context = context, .path = @constCast(path), .delays = &.{}, .layer = false, .replace = true };
    job.cancel(std.testing.io);
    try std.testing.expectError(error.Cancelled, job.encode(std.testing.io));
    const saved = try preferences.read(std.testing.io, path);
    defer allocator.free(saved);
    try std.testing.expectEqualStrings("original", saved);
}
