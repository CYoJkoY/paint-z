const std = @import("std");
const store = @import("market_store.zig");
const abi = @import("plugin_abi");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Env = std.process.Environ.Map;

pub const Repository = struct { full_name: []const u8, description: ?[]const u8 = null };
pub const Quota = struct { remaining: u32, limit: u32 };
pub const Package = struct { entry: store.Record, asset_id: u64, size: usize };
pub const Request = union(enum) { discover, quota, release: []const u8, download: Package };
pub const Result = union(enum) { discover: []const Repository, quota: Quota, release: Package, download: []const u8 };

pub const Token = struct {
    bytes: [256]u8 = @splat(0),
    len: usize = 0,

    pub fn clear(self: *Token) void {
        std.crypto.secureZero(u8, &self.bytes);
        self.len = 0;
    }

    pub fn append(self: *Token, value: []const u8) bool {
        if (value.len == 0 or self.len + value.len > self.bytes.len) return false;
        for (value) |byte| if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
        @memcpy(self.bytes[self.len..][0..value.len], value);
        self.len += value.len;
        return true;
    }
};

fn parse(comptime Type: type, arena: Allocator, bytes: []const u8) !Type {
    return std.json.parseFromSliceLeaky(Type, arena, bytes, .{ .ignore_unknown_fields = true }) catch return error.InvalidResponse;
}

fn repositories(arena: Allocator, bytes: []const u8) ![]const Repository {
    const result = try parse(struct { items: []const Repository }, arena, bytes);
    if (result.items.len > 100) return error.InvalidResponse;
    for (result.items) |repo| {
        if (!store.validRepo(repo.full_name)) return error.InvalidResponse;
        if (repo.description) |text| if (text.len > 4096) return error.InvalidResponse;
    }
    return result.items;
}

fn package(arena: Allocator, repo: []const u8, bytes: []const u8) !Package {
    const Asset = struct { id: u64, name: []const u8, size: usize, digest: ?[]const u8 = null };
    const latest = try parse(struct { tag_name: []const u8, assets: []const Asset }, arena, bytes);
    var selected: ?Package = null;
    for (latest.assets) |asset| {
        if (!std.mem.startsWith(u8, asset.name, store.prefix) or !std.mem.endsWith(u8, asset.name, store.suffix)) continue;
        const kind = std.meta.stringToEnum(abi.ExtensionKind, asset.name[store.prefix.len .. asset.name.len - store.suffix.len]) orelse continue;
        if (selected != null) return error.AmbiguousPackage;
        const hash = asset.digest orelse return error.InvalidPackage;
        if (!std.mem.startsWith(u8, hash, "sha256:") or asset.size < 64 or asset.size > store.max_bytes or asset.id == 0) return error.InvalidPackage;
        const entry: store.Record = .{ .repo = try arena.dupe(u8, repo), .kind = kind, .tag = latest.tag_name, .sha = hash[7..] };
        try entry.validate();
        selected = .{ .entry = entry, .asset_id = asset.id, .size = asset.size };
    }
    return selected orelse error.NoPackage;
}

fn fetch(io: Io, arena: Allocator, env: *const Env, token: *const Token, request: Request) !Result {
    const endpoint = switch (request) {
        .discover => "search/repositories?q=topic%3Apaint-z-plugin&per_page=100",
        .quota => "rate_limit",
        .release => |repo| if (store.validRepo(repo)) try std.fmt.allocPrint(arena, "repos/{s}/releases/latest", .{repo}) else return error.InvalidRecord,
        .download => |asset| blk: {
            try asset.entry.validate();
            break :blk try std.fmt.allocPrint(arena, "repos/{s}/releases/assets/{d}", .{ asset.entry.repo, asset.asset_id });
        },
    };
    var child = try env.clone(std.heap.page_allocator);
    defer child.deinit();
    try child.put("GH_PROMPT_DISABLED", "1");
    _ = child.swapRemove("GH_DEBUG");
    if (token.len != 0) try child.put("GH_TOKEN", token.bytes[0..token.len]);
    defer if (child.get("GH_TOKEN")) |secret| std.crypto.secureZero(u8, @constCast(secret));
    const binary = request == .download;
    const accept = if (binary) "Accept: application/octet-stream" else "Accept: application/vnd.github+json";
    const timeout: Io.Timeout = .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(if (binary) 90 else 25) } };
    const output = std.process.run(arena, io, .{
        .argv = &.{ "gh", "api", "--hostname", "github.com", "-H", accept, endpoint },
        .environ_map = &child,
        .create_no_window = true,
        .stdout_limit = .limited(if (binary) store.max_bytes else 5 * 1024 * 1024),
        .stderr_limit = .limited(64 * 1024),
        .timeout = timeout.toDeadline(io),
    }) catch |err| switch (err) {
        error.FileNotFound => return error.MissingGh,
        else => return error.RequestFailed,
    };
    if (!output.term.success()) {
        if (std.mem.find(u8, output.stderr, "HTTP 404") != null) return error.NoPackage;
        if (std.mem.find(u8, output.stderr, "rate limit") != null or std.mem.find(u8, output.stderr, "HTTP 429") != null) return error.RateLimited;
        if (std.mem.find(u8, output.stderr, "HTTP 401") != null or std.mem.find(u8, output.stderr, "gh auth login") != null) return error.LoginRequired;
        return error.RequestFailed;
    }
    return switch (request) {
        .discover => .{ .discover = try repositories(arena, output.stdout) },
        .quota => .{ .quota = (try parse(struct { resources: struct { search: Quota } }, arena, output.stdout)).resources.search },
        .release => |repo| .{ .release = try package(arena, repo, output.stdout) },
        .download => |asset| if (output.stdout.len == asset.size) .{ .download = output.stdout } else error.InvalidPackage,
    };
}

pub const Job = struct {
    arena: std.heap.ArenaAllocator,
    ready: std.atomic.Value(bool) = .init(false),
    future: ?Io.Future(void) = null,
    result: anyerror!Result = undefined,

    pub fn start(io: Io, env: *const Env, token: *const Token, request: Request) !*Job {
        const self = try std.heap.page_allocator.create(Job);
        errdefer std.heap.page_allocator.destroy(self);
        self.* = .{ .arena = .init(std.heap.page_allocator) };
        self.future = try io.concurrent(run, .{ self, io, env, token, request });
        return self;
    }

    fn run(self: *Job, io: Io, env: *const Env, token: *const Token, request: Request) void {
        self.result = fetch(io, self.arena.allocator(), env, token, request);
        self.ready.store(true, .release);
    }

    pub fn deinit(self: *Job, io: Io) void {
        if (self.future) |*future| future.cancel(io);
        self.arena.deinit();
        std.heap.page_allocator.destroy(self);
    }
};

test "topic results and release metadata are bounded and platform specific" {
    var memory = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer memory.deinit();
    const arena = memory.allocator();
    const found = try repositories(arena, "{\"items\":[{\"full_name\":\"artist/ink\",\"description\":null}]}");
    try std.testing.expectEqualStrings("artist/ink", found[0].full_name);
    try std.testing.expectError(error.InvalidResponse, repositories(arena, "{\"items\":[{\"full_name\":\"../ink\"}]}"));
    const asset = "{\"id\":1,\"size\":1024,\"name\":\"" ++ store.prefix ++ "brush" ++ store.suffix ++ "\",\"digest\":\"sha256:" ++ @as([64]u8, @splat('a')) ++ "\"}";
    const header = "{\"tag_name\":\"v1\",\"assets\":[";
    const selected = try package(arena, "artist/ink", header ++ asset ++ "]}");
    try std.testing.expectEqual(abi.ExtensionKind.brush, selected.entry.kind);
    try std.testing.expectError(error.AmbiguousPackage, package(arena, "artist/ink", header ++ asset ++ "," ++ asset ++ "]}"));
    try std.testing.expectError(error.NoPackage, package(arena, "artist/ink", header ++ "]}"));
}

test "session token rejects partial pastes and clears the entire buffer" {
    var token: Token = .{};
    try std.testing.expect(token.append("example_123"));
    try std.testing.expect(!token.append("text\n"));
    try std.testing.expect(!token.append(&@as([256]u8, @splat('x'))));
    try std.testing.expectEqualStrings("example_123", token.bytes[0..token.len]);
    token.clear();
    try std.testing.expect(token.len == 0 and std.mem.allEqual(u8, &token.bytes, 0));
}

test "opt-in live GitHub search and quota through the background worker" {
    const allocator = std.testing.allocator;
    if (!try std.testing.environ.containsUnempty(allocator, "PAINTZ_TEST_GITHUB")) return error.SkipZigTest;
    var env = try std.testing.environ.createMap(allocator);
    defer env.deinit();
    const io = std.testing.io;
    const token: Token = .{};
    for ([_]Request{ .quota, .discover }) |request| {
        const job = try Job.start(io, &env, &token, request);
        defer job.deinit(io);
        while (!job.ready.load(.acquire)) try io.sleep(.fromMilliseconds(30), .awake);
        switch (try job.result) {
            .quota => |quota| try std.testing.expect(quota.remaining <= quota.limit),
            .discover => |items| try std.testing.expect(items.len <= 100),
            else => return error.InvalidResponse,
        }
    }
}
