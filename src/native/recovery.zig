const std = @import("std");
const api = @import("paint_z_api");
const preferences = @import("preferences.zig");
const allocator = std.heap.page_allocator;

pub const Store = struct {
    path: []u8,
    marker: []u8,
    lock: std.Io.File,
    job: ?*Job = null,
    pending: bool = false,
    failed: bool = false,
    previous: bool = false,
    unsafe_plugins: bool = false,

    pub fn init(io: std.Io, directory: []const u8) !Store {
        try std.Io.Dir.cwd().createDirPath(io, directory);
        const path = try std.fs.path.join(allocator, &.{ directory, "recovery.pzdoc" });
        errdefer allocator.free(path);
        const marker = try std.fs.path.join(allocator, &.{ directory, "plugins.running" });
        errdefer allocator.free(marker);
        const lock_path = try std.fs.path.join(allocator, &.{ directory, "recovery.lock" });
        defer allocator.free(lock_path);
        const lock = try std.Io.Dir.cwd().createFile(io, lock_path, .{ .truncate = false });
        errdefer lock.close(io);
        if (!try lock.tryLock(io, .exclusive)) return error.RecoveryInUse;
        var self: Store = .{ .path = path, .marker = marker, .lock = lock };
        self.previous = exists(io, path);
        self.unsafe_plugins = exists(io, marker);
        return self;
    }

    fn exists(io: std.Io, path: []const u8) bool {
        _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
        return true;
    }

    pub fn markPlugins(self: *Store, io: std.Io) !void {
        try preferences.write(io, self.marker, "paint-z native plugins active\n");
    }

    pub fn changed(self: *Store, io: std.Io, context: *api.pz_context) void {
        self.pending = true;
        self.poll(io, context);
    }

    pub fn poll(self: *Store, io: std.Io, context: *api.pz_context) void {
        if (self.job) |job| {
            if (!job.done.load(.acquire)) return;
            self.failed = job.failed;
            job.deinit(io);
            self.job = null;
        }
        if (!self.pending or self.previous) return;
        self.pending = false;
        self.job = Job.start(io, context, self.path) catch {
            self.failed = true;
            return;
        };
    }

    pub fn settle(self: *Store, io: std.Io) void {
        if (self.job) |job| {
            job.future.?.await(io);
            self.failed = job.failed;
            job.deinit(io);
            self.job = null;
        }
    }

    pub fn discard(self: *Store, io: std.Io) !void {
        self.settle(io);
        std.Io.Dir.cwd().deleteFile(io, self.path) catch |err| if (err != error.FileNotFound) return err;
        self.previous = false;
        self.pending = false;
    }

    pub fn cleanExit(self: *Store, io: std.Io) !void {
        try self.discard(io);
        std.Io.Dir.cwd().deleteFile(io, self.marker) catch |err| if (err != error.FileNotFound) return err;
    }

    pub fn deinit(self: *Store, io: std.Io) void {
        self.settle(io);
        self.lock.unlock(io);
        self.lock.close(io);
        allocator.free(self.path);
        allocator.free(self.marker);
    }
};

const Job = struct {
    context: *api.pz_context,
    path: []const u8,
    future: ?std.Io.Future(void) = null,
    done: std.atomic.Value(bool) = .init(false),
    failed: bool = false,

    fn start(io: std.Io, context: *api.pz_context, path: []const u8) !*Job {
        const snapshot = api.pz_snapshot(context) orelse return error.SnapshotFailed;
        errdefer api.pz_destroy(snapshot);
        const job = try allocator.create(Job);
        errdefer allocator.destroy(job);
        job.* = .{ .context = snapshot, .path = path };
        job.future = try io.concurrent(run, .{ job, io });
        return job;
    }

    fn run(self: *Job, io: std.Io) void {
        defer self.done.store(true, .release);
        self.write(io) catch {
            self.failed = true;
        };
    }

    fn write(self: *Job, io: std.Io) !void {
        if (api.pz_encode(self.context, "pzdoc", 5) == 0) return error.EncodeFailed;
        var length: usize = 0;
        const bytes = api.pz_result(self.context, &length) orelse return error.EncodeFailed;
        try preferences.writeAtomic(io, self.path, bytes[0..length], true);
    }

    fn deinit(self: *Job, io: std.Io) void {
        self.future.?.await(io);
        api.pz_destroy(self.context);
        allocator.destroy(self);
    }
};

test "recovery snapshots are independent, atomic and never change a source" {
    const io = std.testing.io;
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(io, &buffer);
    const source = try std.fs.path.join(allocator, &.{ buffer[0..length], "original.pzdoc" });
    defer allocator.free(source);
    try preferences.writeAtomic(io, source, "original source", false);
    var store = try Store.init(io, buffer[0..length]);
    defer store.deinit(io);
    const context = api.pz_create(16, 16) orelse return error.CreateFailed;
    defer api.pz_destroy(context);
    const command = "{\"op\":\"rectangle\",\"right\":16,\"bottom\":16,\"filled\":true,\"color\":\"#FF0000\"}";
    try std.testing.expectEqual(1, api.pz_apply(context, command, command.len, null, 0));
    store.changed(io, context);
    const clear = "{\"op\":\"undo\"}";
    try std.testing.expectEqual(1, api.pz_apply(context, clear, clear.len, null, 0));
    store.settle(io);
    try std.testing.expect(!store.failed);
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, store.path, allocator, .limited(1024 * 1024));
    defer allocator.free(bytes);
    const restored = api.pz_create(1, 1) orelse return error.CreateFailed;
    defer api.pz_destroy(restored);
    try std.testing.expectEqual(1, api.pz_open(restored, bytes.ptr, bytes.len, 0));
    var color: u32 = 0;
    try std.testing.expectEqual(1, api.pz_sample_active_rgba(restored, 2, 3, &color));
    try std.testing.expectEqual(@as(u32, 0xff0000ff), color);
    const original = try preferences.read(io, source);
    defer allocator.free(original);
    try std.testing.expectEqualStrings("original source", original);
    try store.markPlugins(io);
    try std.testing.expect(Store.exists(io, store.marker));
    try store.cleanExit(io);
    try std.testing.expect(!Store.exists(io, store.path));
    try std.testing.expect(!Store.exists(io, store.marker));
}

test "unclean exit retains recovery and activates plugin safety on the next launch" {
    const io = std.testing.io;
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(io, &buffer);
    const context = api.pz_create(8, 8) orelse return error.CreateFailed;
    defer api.pz_destroy(context);
    {
        var store = try Store.init(io, buffer[0..length]);
        defer store.deinit(io);
        try store.markPlugins(io);
        store.changed(io, context);
        store.settle(io);
        try std.testing.expect(!store.failed);
    }
    var reopened = try Store.init(io, buffer[0..length]);
    defer reopened.deinit(io);
    try std.testing.expect(reopened.previous and reopened.unsafe_plugins);
    reopened.changed(io, context);
    try std.testing.expect(reopened.job == null);
    try reopened.cleanExit(io);
    try std.testing.expect(!reopened.previous);
}
