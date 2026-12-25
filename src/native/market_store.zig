const std = @import("std");
const builtin = @import("builtin");
const abi = @import("plugin_abi");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const windows = builtin.os.tag == .windows;
pub const suffix = if (windows) ".dll" else ".so";
pub const prefix = "paintz-v1-" ++ @tagName(builtin.os.tag) ++ "-" ++ @tagName(builtin.cpu.arch) ++ "-";
pub const max_bytes = 32 * 1024 * 1024;
const index_name = "installed-v1.json";
const limit = 100;

pub fn validRepo(name: []const u8) bool {
    const slash = std.mem.findScalar(u8, name, '/') orelse return false;
    if (slash > 39 or name.len - slash > 101) return false;
    for ([_][]const u8{ name[0..slash], name[slash + 1 ..] }) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
        for (part) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '.' and byte != '-' and byte != '_') return false;
    }
    return true;
}

pub fn digest(bytes: []const u8) [64]u8 {
    var hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &hash, .{});
    return std.fmt.bytesToHex(hash, .lower);
}

pub const Record = struct {
    const Backup = struct { tag: []const u8, sha: []const u8, enabled: bool };
    repo: []const u8,
    tag: []const u8,
    kind: abi.ExtensionKind,
    sha: []const u8,
    enabled: bool = false,
    previous: ?Backup = null,

    pub fn backup(self: Record) ?Record {
        const prior = self.previous orelse return null;
        return .{ .repo = self.repo, .kind = self.kind, .tag = prior.tag, .sha = prior.sha, .enabled = prior.enabled };
    }

    fn occupiesSlot(self: Record) bool {
        return self.enabled or if (self.previous) |prior| prior.enabled else false;
    }

    pub fn validate(self: Record) !void {
        if (!validRepo(self.repo) or self.tag.len == 0 or self.tag.len > 64 or self.sha.len != 64) return error.InvalidRecord;
        for (self.tag) |byte| if (!std.ascii.isPrint(byte) or byte == ' ') return error.InvalidRecord;
        for (self.sha) |byte| if (!std.ascii.isHex(byte) or std.ascii.isUpper(byte)) return error.InvalidRecord;
        if (self.backup()) |prior| try prior.validate();
    }

    fn filename(self: Record) [64 + suffix.len]u8 {
        return self.sha[0..64].* ++ suffix.*;
    }

    pub fn verify(self: Record, bytes: []const u8) !void {
        try self.validate();
        if (bytes.len < 64 or bytes.len > max_bytes or !std.mem.eql(u8, &digest(bytes), self.sha)) return error.InvalidPackage;
        if (std.mem.find(u8, bytes, abi.extension_query_symbol ++ "\x00") == null) return error.InvalidPackage;
        const arm = builtin.cpu.arch == .aarch64;
        if (windows) {
            const offset: usize = std.mem.readInt(u32, bytes[60..64], .little);
            if (!std.mem.startsWith(u8, bytes, "MZ") or offset > bytes.len - 24 or
                !std.mem.startsWith(u8, bytes[offset..], "PE\x00\x00") or
                std.mem.readInt(u16, bytes[offset + 4 ..][0..2], .little) != @as(u16, if (arm) 0xaa64 else 0x8664) or
                bytes[offset + 23] & 0x20 == 0) return error.InvalidPackage;
        } else if (!std.mem.startsWith(u8, bytes, "\x7fELF\x02\x01") or std.mem.readInt(u16, bytes[16..18], .little) != 3 or
            std.mem.readInt(u16, bytes[18..20], .little) != @as(u16, if (arm) 183 else 62)) return error.InvalidPackage;
    }
};

pub fn dataPath(allocator: Allocator, env: *const std.process.Environ.Map) ![]u8 {
    const base = if (windows) env.get("LOCALAPPDATA") else env.get("XDG_DATA_HOME") orelse env.get("HOME");
    const root = base orelse return error.NoDataDirectory;
    if (!std.fs.path.isAbsolute(root)) return error.NoDataDirectory;
    const sub = if (!windows and env.get("XDG_DATA_HOME") == null) ".local/share" else "";
    return std.fs.path.join(allocator, &.{ root, sub, "paint-z", "plugins" });
}

fn readIndex(dir: Io.Dir, io: Io, allocator: Allocator) ![]u8 {
    return dir.readFileAlloc(io, index_name, allocator, .limited(128 * 1024)) catch |err| switch (err) {
        error.FileNotFound => allocator.dupe(u8, "[]"),
        else => err,
    };
}

fn writeAtomic(dir: Io.Dir, io: Io, name: []const u8, bytes: []const u8) !void {
    var file = try dir.createFileAtomic(io, name, .{ .replace = true });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, bytes);
    try file.replace(io);
}

const Index = std.json.Parsed([]Record);
fn parseIndex(allocator: Allocator, bytes: []const u8) !Index {
    const parsed = try std.json.parseFromSlice([]Record, allocator, bytes, .{ .allocate = .alloc_always });
    errdefer parsed.deinit();
    if (parsed.value.len > limit) return error.InstallLimit;
    for (parsed.value, 0..) |entry, index| {
        try entry.validate();
        for (parsed.value[0..index]) |other| {
            if (std.ascii.eqlIgnoreCase(entry.repo, other.repo) or (entry.occupiesSlot() and other.occupiesSlot() and entry.kind == other.kind)) return error.InvalidRecord;
        }
    }
    return parsed;
}

pub const Store = struct {
    io: Io,
    allocator: Allocator,
    dir: Io.Dir,
    index: Index,
    revision: [64]u8,
    retired: std.ArrayList([64]u8) = .empty,

    pub fn open(io: Io, allocator: Allocator, path: []const u8) !Store {
        const dir = try Io.Dir.cwd().createDirPathOpen(io, path, .{});
        errdefer dir.close(io);
        const bytes = try readIndex(dir, io, allocator);
        defer allocator.free(bytes);
        return .{ .io = io, .allocator = allocator, .dir = dir, .index = try parseIndex(allocator, bytes), .revision = digest(bytes) };
    }

    pub fn deinit(self: *Store) void {
        defer self.dir.close(self.io);
        defer self.index.deinit();
        defer self.retired.deinit(self.allocator);
        if (self.retired.items.len == 0) return;
        const lock = self.lockIndex() catch return;
        defer lock.close(self.io);
        for (self.retired.items) |sha| self.removeUnused(&sha) catch {};
    }

    fn lockIndex(self: *Store) !Io.File {
        const lock = try self.dir.createFile(self.io, "registry.lock", .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true });
        errdefer lock.close(self.io);
        const current = try readIndex(self.dir, self.io, self.allocator);
        defer self.allocator.free(current);
        if (!std.mem.eql(u8, &digest(current), &self.revision)) return error.StaleRegistry;
        return lock;
    }

    pub fn find(self: Store, repo: []const u8) ?Record {
        for (self.index.value) |entry| if (std.ascii.eqlIgnoreCase(repo, entry.repo)) return entry;
        return null;
    }

    pub fn verifiedPath(self: Store, entry: Record) ![:0]u8 {
        try entry.validate();
        const name = entry.filename();
        const bytes = try self.dir.readFileAlloc(self.io, &name, self.allocator, .limited(max_bytes));
        defer self.allocator.free(bytes);
        try entry.verify(bytes);
        return self.dir.realPathFileAlloc(self.io, &name, self.allocator);
    }

    fn removeUnused(self: Store, sha: *const [64]u8) !void {
        for (self.index.value) |entry| {
            if (std.mem.eql(u8, entry.sha, sha)) return;
            if (entry.previous) |prior| if (std.mem.eql(u8, prior.sha, sha)) return;
        }
        self.dir.deleteFile(self.io, &(sha.* ++ suffix.*)) catch |err| if (err != error.FileNotFound) return err;
    }

    pub const Change = union(enum) { install: []const u8, remove, enable, disable, rollback, accept };

    pub fn change(self: *Store, entry: Record, action: Change) !void {
        try entry.validate();
        const lock = try self.lockIndex();
        defer lock.close(self.io);
        var next: [limit + 1]Record = undefined;
        var count: usize = 0;
        const old = self.find(entry.repo);
        var replacement = old orelse entry;
        switch (action) {
            .install => {
                replacement = entry;
                replacement.enabled = false;
                replacement.previous = null;
                if (old) |current| {
                    if (current.kind != entry.kind) return error.InvalidPackage;
                    if (std.mem.eql(u8, current.sha, entry.sha)) return error.UpToDate;
                    replacement.previous = current.previous orelse .{ .tag = current.tag, .sha = current.sha, .enabled = current.enabled };
                }
            },
            .rollback => replacement = replacement.backup() orelse return error.InvalidRecord,
            .accept => replacement.previous = null,
            .enable, .disable => {
                replacement.enabled = action == .enable;
                if (action == .disable) if (replacement.previous) |*prior| {
                    prior.enabled = false;
                };
            },
            .remove => {},
        }
        if (old == null and action != .install) return error.StaleRegistry;
        var obsolete: [2][64]u8 = undefined;
        var obsolete_len: usize = 0;
        for (self.index.value) |other| {
            if (std.ascii.eqlIgnoreCase(entry.repo, other.repo)) {
                obsolete[0] = other.sha[0..64].*;
                obsolete_len = 1;
                if (other.previous) |prior| {
                    obsolete[1] = prior.sha[0..64].*;
                    obsolete_len = 2;
                }
                if (action != .install and !std.mem.eql(u8, entry.sha, other.sha)) return error.StaleRegistry;
                continue;
            }
            if (action != .remove and replacement.occupiesSlot() and other.occupiesSlot() and other.kind == replacement.kind) return error.SlotBusy;
            next[count] = other;
            count += 1;
        }
        if (action != .remove) {
            next[count] = replacement;
            count += 1;
        }
        const bytes = try std.json.Stringify.valueAlloc(self.allocator, next[0..count], .{});
        defer self.allocator.free(bytes);
        const parsed = try parseIndex(self.allocator, bytes);
        errdefer parsed.deinit();
        try self.retired.ensureUnusedCapacity(self.allocator, 2);
        if (action == .enable or action == .rollback) self.allocator.free(try self.verifiedPath(replacement));
        if (action == .install) {
            try entry.verify(action.install);
            const exists = self.verifiedPath(entry) catch null;
            if (exists) |path| self.allocator.free(path) else try writeAtomic(self.dir, self.io, &entry.filename(), action.install);
        }
        errdefer if (action == .install) self.removeUnused(entry.sha[0..64]) catch {};
        try writeAtomic(self.dir, self.io, index_name, bytes);
        self.index.deinit();
        self.index = parsed;
        self.revision = digest(bytes);
        for (obsolete[0..obsolete_len]) |sha| self.removeUnused(&sha) catch self.retired.appendAssumeCapacity(sha);
    }
};

test "bad updates and stale writers preserve the last approved version" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    const path = try tmp.dir.realPathFileAlloc(io, ".", allocator);
    defer allocator.free(path);
    var registry = try Store.open(io, allocator, path);
    defer registry.deinit();
    var stale = try Store.open(io, allocator, path);
    defer stale.deinit();
    var bytes: [256]u8 = @splat(0);
    if (windows) {
        @memcpy(bytes[0..2], "MZ");
        bytes[60] = 64;
        @memcpy(bytes[64..66], "PE");
        std.mem.writeInt(u16, bytes[68..70], if (builtin.cpu.arch == .aarch64) 0xaa64 else 0x8664, .little);
        bytes[87] = 0x20;
    } else {
        @memcpy(bytes[0..6], "\x7fELF\x02\x01");
        bytes[16] = 3;
        std.mem.writeInt(u16, bytes[18..20], if (builtin.cpu.arch == .aarch64) 183 else 62, .little);
    }
    @memcpy(bytes[128..][0..abi.extension_query_symbol.len], abi.extension_query_symbol);
    const first = digest(&bytes);
    var entry: Record = .{ .repo = "artist/ink", .tag = "v1", .kind = .brush, .sha = &first };
    try registry.change(entry, .{ .install = &bytes });
    try std.testing.expectError(error.StaleRegistry, stale.change(entry, .{ .install = &bytes }));
    try registry.change(entry, .enable);
    try std.testing.expectError(error.UpToDate, registry.change(entry, .{ .install = &bytes }));
    bytes[255] = 1;
    const second = digest(&bytes);
    entry.tag = "v2";
    entry.sha = &second;
    try std.testing.expectError(error.InvalidPackage, registry.change(entry, .{ .install = bytes[0..255] }));
    try std.testing.expect(registry.find(entry.repo).?.enabled);
    try registry.change(entry, .{ .install = &bytes });
    try std.testing.expect(!registry.find(entry.repo).?.enabled);
    try registry.change(entry, .rollback);
    try std.testing.expectEqualStrings(&first, registry.find(entry.repo).?.sha);
    try std.testing.expect(registry.find(entry.repo).?.enabled);
    try registry.change(registry.find(entry.repo).?, .remove);
    try std.testing.expect(registry.find(entry.repo) == null);
}
