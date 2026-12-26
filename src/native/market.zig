const std = @import("std");
const github = @import("market_github.zig");
const credentials = @import("credentials.zig");
const storage = @import("market_store.zig");
const ui = @import("ui.zig");
const icons = @import("icons.zig");
const Catalog = @import("localization.zig");
const Key = Catalog.Key;
const Rect = ui.Rect;
const Market = @This();
const Tab = enum { discover, installed, token };
const Action = enum { close, discover, installed, token, refresh, quota, clear, save, previous, next, select, check, enable, disable, remove, rollback, download, cancel, confirm };
const Button = struct { bounds: Rect, action: Action, label: ?Key = null, icon: ?icons.Icon = null, primary: bool = false, index: usize = 0 };
const Layout = struct {
    bounds: Rect,
    body: Rect,
    buttons: [16]Button = undefined,
    count: usize = 0,

    fn add(self: *Layout, button: Button) void {
        self.buttons[self.count] = button;
        self.count += 1;
    }

    fn row(self: *Layout, top: i32, actions: []const Action, labels: []const Key, primary: ?Action) void {
        const width = @divTrunc(self.body.width + 4, @as(i32, @intCast(actions.len)));
        for (actions, labels, 0..) |action, key, index| {
            const bounds: Rect = .{ .left = self.body.left + @as(i32, @intCast(index)) * width, .top = top, .width = width - 4, .height = 28 };
            self.add(.{ .bounds = bounds, .action = action, .label = key, .primary = action == primary });
        }
    }
};

env: ?*const std.process.Environ.Map = null,
store: ?storage.Store = null,
tab: Tab = .discover,
selected: usize = 0,
status: ?Key = null,
confirmation: ?Action = null,
token: github.Token = .{},
caret: usize = 0,
select_all: bool = false,
credential_io: ?std.Io = null,
vault_error: bool = false,
quota: ?github.Quota = null,
job: ?*github.Job = null,
search: ?*github.Job = null,
release: ?*github.Job = null,
results: []const github.Repository = &.{},
package: ?github.Package = null,

pub fn deinit(self: *Market, io: std.Io) void {
    if (self.job) |job| job.deinit(io);
    if (self.release) |job| job.deinit(io);
    if (self.search) |job| job.deinit(io);
    if (self.store) |*store| store.deinit();
    self.token.clear();
}

pub fn open(self: *Market, io: std.Io, env: *const std.process.Environ.Map) void {
    self.env = env;
    self.credential_io = io;
    credentials.restore(io, &self.token) catch {
        self.vault_error = true;
    };
    self.caret = self.token.len;
    const allocator = std.heap.page_allocator;
    const path = storage.dataPath(allocator, env) catch return self.fail(error.Storage);
    defer allocator.free(path);
    self.store = storage.Store.open(io, allocator, path) catch return self.fail(error.Storage);
}

pub fn load(self: *Market, runtime: anytype, kind: @import("plugin_abi").ExtensionKind) void {
    const store = if (self.store) |*value| value else return;
    for (store.index.value) |entry| {
        if (entry.kind != kind) continue;
        if (!entry.enabled) {
            if (entry.backup()) |prior| if (prior.enabled) {
                loadOne(store, runtime, prior) catch {
                    self.status = .market_load_failed;
                };
                return;
            };
            continue;
        }
        loadOne(store, runtime, entry) catch {
            self.status = .market_load_failed;
            if (entry.previous != null) {
                const name = entry.repo;
                var repo_buffer: [140]u8 = undefined;
                @memcpy(repo_buffer[0..name.len], name);
                store.change(entry, .rollback) catch return;
                const prior = store.find(repo_buffer[0..name.len]).?;
                if (prior.enabled) loadOne(store, runtime, prior) catch return;
                self.status = .market_restored;
            } else store.change(entry, .disable) catch return;
            return;
        };
        if (entry.previous != null) store.change(entry, .accept) catch self.fail(error.Storage);
        return;
    }
}

pub fn smoke(self: *Market, io: std.Io, path: []const u8, output: []const u8) !void {
    const allocator = std.heap.page_allocator;
    self.store = try storage.Store.open(io, allocator, output);
    if (self.store.?.index.value.len != 0) return error.MarketSmokeRequiresEmptyStore;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(storage.max_bytes));
    defer allocator.free(bytes);
    const rosters = [_]github.Repository{ .{ .full_name = "artist/reference" }, .{ .full_name = "artist/pen" }, .{ .full_name = "artist/menu" } };
    try self.smokeResult(io, .{ .discover = &rosters });
    try self.smokeClick(.next);
    if (self.selected != 2) return error.MarketPagingFailed;
    try self.smokeClick(.previous);
    try self.smokeClick(.token);
    self.input("test_token");
    if (self.token.len != 10) return error.MarketTokenFailed;
    try self.smokeClick(.clear);
    if (self.token.len != 0) return error.MarketTokenFailed;
    try self.smokeResult(io, .{ .quota = .{ .remaining = 29, .limit = 30 } });
    if (self.quota.?.remaining != 29) return error.MarketQuotaFailed;
    try self.smokeClick(.discover);
    try self.smokeClick(.check);
    const first = storage.digest(bytes);
    const repo_name = rosters[0].full_name;
    var entry: storage.Record = .{ .repo = repo_name, .tag = "v1", .kind = .theme, .sha = &first };
    try self.smokeResult(io, .{ .release = .{ .entry = entry, .asset_id = 1, .size = bytes.len } });
    if (self.confirmation != .download) return error.MarketConfirmationMissing;
    try self.smokeClick(.cancel);
    if (self.confirmation != null or self.store.?.find(repo_name) != null) return error.MarketCancelFailed;
    try self.smokeClick(.check);
    try self.smokeResult(io, .{ .release = .{ .entry = entry, .asset_id = 1, .size = bytes.len } });
    try self.smokeClick(.confirm);
    try self.smokeResult(io, .{ .download = bytes });
    var runtime: @import("extensions.zig").Runtime = .{};
    defer runtime.deinit();
    self.load(&runtime, .theme);
    if (runtime.theme.accent == 0x8bd3c7) return error.MarketLoadedWithoutConsent;
    try self.smokeClick(.enable);
    try self.smokeClick(.confirm);
    self.store.?.deinit();
    self.store = null;
    self.store = try storage.Store.open(io, allocator, output);
    self.load(&runtime, .theme);
    if (runtime.theme.accent != 0x8bd3c7) return error.MarketLoadFailed;

    const update = try std.mem.concat(allocator, u8, &.{ bytes, "v2" });
    defer allocator.free(update);
    const second = storage.digest(update);
    entry.tag = "v2";
    entry.sha = &second;
    try self.smokeClick(.check);
    try self.smokeResult(io, .{ .release = .{ .entry = entry, .asset_id = 2, .size = update.len } });
    try self.smokeClick(.confirm);
    try self.smokeResult(io, .{ .download = update });
    runtime.theme = @import("extensions.zig").default_theme;
    self.load(&runtime, .theme);
    if (runtime.theme.accent != 0x8bd3c7) return error.MarketStagingLostPrior;
    try self.smokeClick(.enable);
    try self.smokeClick(.confirm);
    try self.store.?.dir.writeFile(io, .{ .sub_path = &(second ++ storage.suffix.*), .data = "damaged after install" });
    runtime.theme = @import("extensions.zig").default_theme;
    self.load(&runtime, .theme);
    if (self.status != .market_restored or runtime.theme.accent != 0x8bd3c7) return error.MarketRollbackFailed;
    try self.smokeClick(.remove);
    try self.smokeClick(.confirm);
    if (self.store.?.find(repo_name) != null) return error.MarketRemoveFailed;
}

fn smokeResult(self: *Market, io: std.Io, result: github.Result) !void {
    const allocator = std.heap.page_allocator;
    const job = try allocator.create(github.Job);
    job.* = .{ .arena = .init(allocator), .ready = .init(true), .result = result };
    self.job = job;
    if (!self.poll(io) or (self.status != null and self.status != .market_downloaded)) return error.MarketResultFailed;
}

fn smokeClick(self: *Market, action: Action) !void {
    const width = ui.min_window_width;
    const height = ui.min_window_height;
    const plan = self.layout(width, height);
    var matched = false;
    for (plan.buttons[0..plan.count], 0..) |button, index| {
        if (!plan.bounds.contains(button.bounds.left, button.bounds.top) or
            !plan.bounds.contains(button.bounds.right() - 1, button.bounds.bottom() - 1)) return error.MarketOverflow;
        for (plan.buttons[index + 1 .. plan.count]) |other| if (button.bounds.overlaps(other.bounds)) return error.MarketOverlap;
        if (button.action == action) {
            const download = self.confirmation == .download and action == .confirm;
            const request = try self.activate(button);
            if (download) {
                if (request == null or request.? != .download or request.?.download.asset_id != self.package.?.asset_id) return error.MarketDownloadFailed;
            } else if (action == .check) {
                if (request == null or request.? != .release or !std.mem.eql(u8, request.?.release, "artist/reference")) return error.MarketCheckFailed;
            } else if (request != null) return error.MarketUnexpectedRequest;
            matched = true;
        }
    }
    if (!matched) return error.MarketControlMissing;
}

fn loadOne(store: *storage.Store, runtime: anytype, entry: storage.Record) !void {
    const path = try store.verifiedPath(entry);
    defer store.allocator.free(path);
    try runtime.load(store.io, store.allocator, path, entry.kind);
}

fn fail(self: *Market, err: anyerror) void {
    self.status = switch (err) {
        error.MissingGh => .market_no_gh,
        error.LoginRequired => .market_login,
        error.RateLimited => .market_limit,
        error.NoPackage => .market_no_package,
        error.AmbiguousPackage, error.InvalidPackage, error.InvalidRecord => .market_invalid,
        error.RequestFailed, error.InvalidResponse, error.ConcurrencyUnavailable => .market_network,
        error.StaleRegistry, error.WouldBlock => .market_stale,
        error.SlotBusy => .market_busy_slot,
        error.UpToDate => .market_latest,
        error.InstallLimit => .market_full,
        else => .market_storage,
    };
}

fn startJob(self: *Market, io: std.Io, request: github.Request) !void {
    self.job = try github.Job.start(io, self.env orelse return error.Storage, &self.token, request);
    self.status = .market_wait;
}

pub fn poll(self: *Market, io: std.Io) bool {
    const job = self.job orelse return false;
    if (!job.ready.load(.acquire)) return false;
    self.job = null;
    defer if (job != self.search and job != self.release) job.deinit(io);
    self.finish(io, job) catch |err| self.fail(err);
    return true;
}

fn finish(self: *Market, io: std.Io, job: *github.Job) !void {
    self.status = null;
    switch (try job.result) {
        .discover => |repos| {
            if (self.search) |old| old.deinit(io);
            self.search = job;
            self.results = repos;
            self.selected = 0;
            self.quota = null;
        },
        .quota => |quota| self.quota = quota,
        .release => |pkg| {
            const store = self.store orelse return error.Storage;
            if (store.find(pkg.entry.repo)) |existing| {
                if (existing.kind != pkg.entry.kind) return error.InvalidPackage;
                if (std.mem.eql(u8, existing.sha, pkg.entry.sha)) return error.UpToDate;
            }
            if (self.release) |old| old.deinit(io);
            self.release = job;
            self.package = pkg;
            self.confirmation = .download;
        },
        .download => |bytes| {
            try self.store.?.change(self.package.?.entry, .{ .install = bytes });
            self.tab = .installed;
            self.selected = self.count() - 1;
            self.status = .market_downloaded;
        },
    }
}

fn count(self: *const Market) usize {
    return switch (self.tab) {
        .discover => self.results.len,
        .installed => if (self.store) |store| store.index.value.len else 0,
        .token => 0,
    };
}

fn repo(self: *const Market, index: usize) []const u8 {
    return if (self.tab == .discover) self.results[index].full_name else self.store.?.index.value[index].repo;
}

fn current(self: *const Market) ?storage.Record {
    if (self.selected >= self.count()) return null;
    return (self.store orelse return null).find(self.repo(self.selected));
}

pub fn editing(self: *const Market) bool {
    return self.tab == .token and self.job == null;
}

pub fn tokenBounds(self: *const Market, width: i32, height: i32) ?Rect {
    if (!self.editing() or self.confirmation != null) return null;
    return band(self.layout(width, height).body, 118, 36);
}

pub fn input(self: *Market, bytes: []const u8) void {
    if (!self.editing()) return;
    var replacement: github.Token = .{};
    defer replacement.clear();
    const start = if (self.select_all) 0 else self.caret;
    if ((start > 0 and !replacement.append(self.token.bytes[0..start])) or !replacement.append(bytes) or
        (!self.select_all and self.caret < self.token.len and !replacement.append(self.token.bytes[self.caret..self.token.len])))
    {
        self.status = .market_bad_token;
        return;
    }
    self.token = replacement;
    self.caret = start + bytes.len;
    self.select_all = false;
    self.quota = null;
    self.status = null;
}

fn persist(self: *Market) void {
    const io = self.credential_io orelse return;
    credentials.store(io, &self.token) catch {
        self.vault_error = true;
        self.status = .market_vault_error;
        return;
    };
    self.vault_error = false;
    self.status = .status_saved;
}

pub fn editKey(self: *Market, code: u32, control: bool) void {
    if (!self.editing()) return;
    switch (code) {
        'A' => {
            if (control) self.select_all = true;
            return;
        },
        13 => {
            self.persist();
            self.select_all = self.token.len > 0;
            return;
        },
        36 => self.caret = 0,
        35 => self.caret = self.token.len,
        0x100 => self.caret -|= 1,
        0x101 => self.caret = @min(self.caret + 1, self.token.len),
        8, 46 => {
            if (self.select_all) {
                self.token.clear();
                self.caret = 0;
            } else {
                if ((code == 8 and self.caret == 0) or (code == 46 and self.caret == self.token.len)) return;
                if (code == 8) self.caret -= 1;
                std.mem.copyForwards(u8, self.token.bytes[self.caret..], self.token.bytes[self.caret + 1 .. self.token.len]);
                self.token.len -= 1;
                self.token.bytes[self.token.len] = 0;
            }
            self.status = null;
            self.quota = null;
        },
        else => return,
    }
    self.select_all = false;
}

fn masked(self: *const Market, buffer: *[256]u8) []const u8 {
    const text = buffer[0..self.token.len];
    @memset(text, '*');
    if (text.len >= 16) {
        @memcpy(text[0..4], self.token.bytes[0..4]);
        @memcpy(text[text.len - 4 ..], self.token.bytes[text.len - 4 ..][0..4]);
    }
    return text;
}

fn activate(self: *Market, button: Button) !?github.Request {
    if (self.job != null) return null;
    self.status = null;
    switch (button.action) {
        .close, .cancel => self.confirmation = null,
        .discover, .installed, .token => {
            self.tab = switch (button.action) {
                .discover => .discover,
                .installed => .installed,
                else => .token,
            };
            self.selected = 0;
            if (self.tab == .token) {
                self.select_all = self.token.len > 0;
                if (self.vault_error) self.status = .market_vault_error;
            }
        },
        .select, .previous, .next => self.selected = button.index,
        .refresh => return .discover,
        .quota => return .quota,
        .save => {
            self.persist();
            self.select_all = self.token.len > 0;
        },
        .clear => {
            self.token.clear();
            self.caret = 0;
            self.select_all = false;
            self.persist();
            self.quota = null;
        },
        .check => return .{ .release = self.repo(self.selected) },
        .remove, .enable, .rollback => self.confirmation = button.action,
        .disable, .confirm => {
            const action = self.confirmation orelse button.action;
            self.confirmation = null;
            if (action == .download) return .{ .download = self.package.? };
            try self.store.?.change(self.current().?, switch (action) {
                .enable => .enable,
                .disable => .disable,
                .remove => .remove,
                .rollback => .rollback,
                else => unreachable,
            });
            self.selected = if (action == .remove) 0 else self.count() - 1;
            self.status = .market_restart;
        },
        .download => unreachable,
    }
    return null;
}

fn confirmationLabel(action: Action) Key {
    return switch (action) {
        .enable => .market_trust,
        .remove => .market_remove,
        .rollback => .market_rollback,
        .download => .market_download,
        else => unreachable,
    };
}

fn layout(self: *const Market, width: i32, height: i32) Layout {
    const wide = @min(578, width - 12);
    const high = @min(552, height - 12);
    const bounds: Rect = .{ .left = @divTrunc(width - wide, 2), .top = @divTrunc(height - high, 2), .width = wide, .height = high };
    const body = bounds.inset(12);
    var result: Layout = .{ .bounds = bounds, .body = body };
    result.add(.{ .bounds = .{ .left = body.right() - 30, .top = body.top, .width = 30, .height = 30 }, .action = .close, .icon = .close });
    const footer = body.bottom() - 34;
    if (self.confirmation) |action| {
        result.row(footer, &.{ .cancel, .confirm }, &.{ .dialog_cancel, confirmationLabel(action) }, .confirm);
        return result;
    }
    result.row(body.top + 38, &.{ .discover, .installed, .token }, &.{ .market_discover, .market_installed, .market_token }, switch (self.tab) {
        .discover => .discover,
        .installed => .installed,
        .token => .token,
    });
    if (self.tab == .token) {
        result.row(footer, &.{ .clear, .quota, .save }, &.{ .market_clear, .market_quota, .action_save }, .save);
        return result;
    }
    const rows: usize = @intCast(@max(1, @divTrunc(body.height - 234, 60)));
    const first = self.selected / rows * rows;
    const end = @min(first + rows, self.count());
    const nav_top = body.top + 80;
    if (first != 0) result.add(.{ .bounds = .{ .left = body.left, .top = nav_top, .width = 34, .height = 32 }, .action = .previous, .icon = .previous, .index = first - 1 });
    if (end < self.count()) result.add(.{ .bounds = .{ .left = body.right() - 34, .top = nav_top, .width = 34, .height = 32 }, .action = .next, .icon = .next, .index = end });
    for (first..end) |index| {
        const top = nav_top + 40 + @as(i32, @intCast(index - first)) * 60;
        result.add(.{ .bounds = .{ .left = body.left, .top = top, .width = body.width, .height = 54 }, .action = .select, .index = index, .primary = index == self.selected });
    }
    if (self.tab == .discover) {
        if (self.count() == 0 or self.store == null) {
            result.row(footer, &.{.refresh}, &.{.market_search}, .refresh);
        } else result.row(footer, &.{ .refresh, .check }, &.{ .market_search, if (self.current() == null) .market_install else .market_update }, .check);
    } else if (self.current()) |entry| {
        const staged = entry.previous != null;
        result.row(footer, &.{ if (entry.enabled) .disable else .enable, if (staged) .rollback else .check, .remove }, &.{ if (entry.enabled) .market_disable else .market_enable, if (staged) .market_rollback else .market_update, .market_remove }, if (entry.enabled) null else .enable);
    }
    return result;
}

pub fn click(self: *Market, app: anytype, canvas: anytype, horizontal: i32, vertical: i32) bool {
    if (canvas.width < ui.min_window_width or canvas.height < ui.min_window_height) return false;
    const plan = self.layout(canvas.width, canvas.height);
    const field = band(plan.body, 118, 36);
    if (self.editing() and field.contains(horizontal, vertical)) {
        var mask: [256]u8 = undefined;
        const text = self.masked(&mask);
        if (self.select_all and self.compactMask(canvas, field, text) != null) {
            self.select_all = false;
            self.caret = self.token.len;
            return false;
        }
        const visible = self.visibleText(canvas, field, text);
        const start = @intFromPtr(visible.ptr) - @intFromPtr(text.ptr);
        self.select_all = false;
        self.caret = start;
        while (self.caret < start + visible.len and canvas.textWidth(text[start .. self.caret + 1]) <= horizontal - field.left - 8) self.caret += 1;
        return false;
    }
    for (plan.buttons[0..plan.count]) |button| {
        if (!button.bounds.contains(horizontal, vertical)) continue;
        if (button.action == .close) {
            self.confirmation = null;
            return true;
        }
        if (button.action == .confirm) {
            var buffer: [128]u8 = undefined;
            if (self.details(app, canvas, plan.body, &buffer) == null) return false;
        }
        if (self.job == null) app.pressed_control = button.bounds;
        const request = self.activate(button) catch |err| {
            self.fail(err);
            return false;
        };
        if (request) |work| self.startJob(app.io, work) catch |err| self.fail(err);
        break;
    }
    return false;
}

fn visibleText(self: *const Market, canvas: anytype, field: Rect, text: []const u8) []const u8 {
    var start: usize = 0;
    while (start < self.caret and canvas.textWidth(text[start..self.caret]) > field.width - 18) start += 1;
    var end = self.caret;
    while (end < text.len and canvas.textWidth(text[start .. end + 1]) <= field.width - 18) end += 1;
    return text[start..end];
}

fn compactMask(self: *const Market, canvas: anytype, field: Rect, text: []const u8) ?[16]u8 {
    if (!self.select_all or text.len <= 16 or canvas.textWidth(text) <= field.width - 18) return null;
    var compact: [16]u8 = @splat('*');
    @memcpy(compact[0..4], text[0..4]);
    @memcpy(compact[12..16], text[text.len - 4 ..]);
    return compact;
}

test "token editor supports keyboard edits and masks secret bytes" {
    var market: Market = .{ .tab = .token };
    defer market.token.clear();
    var buffer: [256]u8 = undefined;
    market.input("abcd12345678wxyz");
    try std.testing.expectEqualStrings("abcd********wxyz", market.masked(&buffer));
    market.editKey(0x100, false);
    market.editKey(46, false);
    market.input("Z");
    try std.testing.expectEqualStrings("abcd********wxyZ", market.masked(&buffer));
    market.editKey('A', true);
    market.editKey('A', false);
    market.input("short");
    market.editKey(8, false);
    try std.testing.expectEqualStrings("****", market.masked(&buffer));
}

fn label(app: anytype, canvas: anytype, key: Key) []const u8 {
    return canvas.labelText(app.text(key), Catalog.english(key));
}

fn band(body: Rect, offset: i32, height: i32) Rect {
    return .{ .left = body.left, .top = body.top + offset, .width = body.width, .height = height };
}

const Detail = struct { text: []const u8, bounds: Rect = undefined };

fn details(self: *const Market, app: anytype, canvas: anytype, body: Rect, buffer: []u8) ?[4]Detail {
    const action = self.confirmation.?;
    const entry = switch (action) {
        .download => self.package.?.entry,
        .rollback => self.current().?.backup().?,
        else => self.current().?,
    };
    const prompt: Key = switch (action) {
        .download => .market_download_hint,
        .remove => .market_remove_hint,
        else => .market_warning,
    };
    var rows = [_]Detail{
        .{ .text = entry.repo },
        .{ .text = std.fmt.bufPrint(buffer, "{t}  /  {s}", .{ entry.kind, entry.tag }) catch unreachable },
        .{ .text = entry.sha },
        .{ .text = label(app, canvas, prompt) },
    };
    var offset: i32 = 36;
    for (&rows) |*row| {
        var remaining = row.text;
        const top = offset;
        while (remaining.len != 0) {
            const line = ui.wrapLine(canvas, body.width, &remaining);
            offset += 19;
            if (offset > body.height - 40 or canvas.textWidth(line) > body.width) return null;
        }
        row.bounds = band(body, top, offset - top);
        offset += 8;
    }
    const gap = @divTrunc(body.height - 32 - offset, 5);
    for (&rows, 1..) |*row, index| row.bounds.top += gap * @as(i32, @intCast(index));
    return rows;
}

test "market cannot confirm a release when identity or warnings are clipped" {
    const Host = struct {
        io: std.Io = std.testing.io,
        pressed_control: ?Rect = null,
        pub fn text(_: @This(), key: Key) []const u8 {
            return Catalog.english(key);
        }
    };
    const Canvas = struct {
        width: i32,
        height: i32,
        pub fn textWidth(_: @This(), value: []const u8) i32 {
            return @intCast(value.len * 9);
        }
        pub fn labelText(_: @This(), value: []const u8, _: []const u8) []const u8 {
            return value;
        }
    };
    var app = Host{};
    var market: Market = .{ .confirmation = .download, .package = .{
        .entry = .{
            .repo = @as([39]u8, @splat('a')) ++ "/" ++ @as([100]u8, @splat('b')),
            .tag = &@as([64]u8, @splat('v')),
            .sha = &@as([64]u8, @splat('f')),
            .kind = .video_encoder,
        },
        .asset_id = 1,
        .size = 256,
    } };
    defer market.deinit(app.io);
    for ([_]Canvas{ .{ .width = 240, .height = 400 }, .{ .width = 1100, .height = 820 } }) |canvas| {
        const plan = market.layout(canvas.width, canvas.height);
        var buffer: [128]u8 = undefined;
        const rows = market.details(app, canvas, plan.body, &buffer);
        const fits = canvas.width > 240;
        try std.testing.expectEqual(fits, rows != null);
        for (plan.buttons[0..plan.count]) |button| {
            if (rows) |lines| for (lines) |line| try std.testing.expect(!line.bounds.overlaps(button.bounds));
            if (button.action == .confirm) {
                try std.testing.expect(!market.click(&app, canvas, button.bounds.left + 2, button.bounds.top + 2));
                try std.testing.expectEqual(fits, app.pressed_control != null);
                try std.testing.expectEqual(fits, market.confirmation == null);
            }
        }
    }
}

pub fn draw(self: *const Market, app: anytype, canvas: anytype) void {
    if (canvas.width < ui.min_window_width or canvas.height < ui.min_window_height) return;
    const plan = self.layout(canvas.width, canvas.height);
    const body = plan.body;
    const theme = app.extensions.theme;
    ui.rounded(canvas, plan.bounds.shift(0, 4), 16, ui.color.shadow);
    ui.card(canvas, plan.bounds, 16, theme.surface, theme.outline);
    icons.draw(canvas, .market, body.left + 4, body.top + 4, 22, theme.accent);
    ui.centerText(canvas, .{ .left = body.left + 32, .top = body.top, .width = body.width - 64, .height = 30 }, label(app, canvas, .market_title), theme.text);
    var buffer: [256]u8 = undefined;
    var can_confirm = true;
    if (self.confirmation != null) {
        if (self.details(app, canvas, body, &buffer)) |rows| {
            for (rows, [_]u32{ theme.text, theme.accent, theme.muted, theme.warning }) |row, color| {
                ui.centerWrapped(canvas, row.bounds, 19, row.text, color);
            }
        } else {
            can_confirm = false;
            ui.centerWrapped(canvas, band(body, 36, body.height - 76), 19, label(app, canvas, .market_resize), theme.warning);
        }
    } else {
        if (self.tab == .token) {
            ui.centerText(canvas, band(body, 88, 24), "GitHub Token", theme.text);
            const field = band(body, 118, 36);
            ui.card(canvas, field, 8, if (self.select_all) theme.active else theme.backdrop, theme.active_outline);
            var mask: [256]u8 = undefined;
            const text = self.masked(&mask);
            const visible = self.visibleText(canvas, field, text);
            const compact = self.compactMask(canvas, field, text);
            const start = @intFromPtr(visible.ptr) - @intFromPtr(text.ptr);
            canvas.text(field.left + 8, ui.textBaseline(canvas, field), if (text.len == 0) "gh / GH_TOKEN" else if (compact) |*value| value else visible, if (text.len == 0) theme.muted else theme.text);
            if (self.editing() and !self.select_all) canvas.fill(field.left + 8 + canvas.textWidth(text[start..self.caret]), field.top + 9, 1, 18, theme.accent);
            ui.centerWrapped(canvas, band(body, 160, 74), 18, label(app, canvas, .market_token_hint), theme.muted);
            if (self.quota) |quota| {
                const value = std.fmt.bufPrint(&buffer, "{s}  {d} / {d}", .{ label(app, canvas, .market_remaining), quota.remaining, quota.limit }) catch "";
                ui.centerText(canvas, band(body, 238, 26), value, theme.accent);
            }
        } else {
            const value = std.fmt.bufPrint(&buffer, "{d} / {d}", .{ if (self.count() == 0) 0 else self.selected + 1, self.count() }) catch unreachable;
            ui.centerText(canvas, band(body, 80, 32), if (self.count() == 0) "paint-z-plugin" else value, theme.muted);
            if (self.count() == 0) {
                const empty: Key = if (self.tab == .installed) .market_empty else if (self.search == null) .market_hint else .market_no_results;
                ui.centerWrapped(canvas, band(body, 122, body.height - 232), 18, label(app, canvas, empty), theme.muted);
            }
        }
        const status = if (self.store == null and self.status == null) Key.market_storage else self.status;
        if (status) |message| ui.centerWrapped(canvas, band(body, body.height - 98, 54), 18, label(app, canvas, message), if (message == .status_saved) theme.accent else theme.warning);
    }
    for (plan.buttons[0..plan.count]) |button| {
        const bounds = button.bounds;
        const disabled = (self.job != null and button.action != .close) or (!can_confirm and button.action == .confirm);
        const hovered = !disabled and bounds.contains(app.pointer_x, app.pointer_y);
        const style = app.buttonStyle(bounds, .button, !disabled, button.primary, hovered, if (hovered) theme.hover else if (button.primary) theme.active else theme.rail, if (button.primary) theme.active_outline else theme.outline, if (disabled) theme.muted else if (button.action == .remove) theme.warning else if (button.primary) theme.accent else theme.text);
        const rgb = style.foreground;
        ui.card(canvas, bounds, style.radius, style.surface, style.outline);
        if (button.icon) |icon| {
            icons.draw(canvas, icon, bounds.left + @divTrunc(bounds.width - 16, 2), bounds.top + @divTrunc(bounds.height - 16, 2), 16, rgb);
        } else if (button.label) |key| {
            ui.centerText(canvas, bounds.inset(3), label(app, canvas, key), rgb);
        } else {
            const index = button.index;
            const name = self.repo(index);
            const card = bounds.inset(6);
            ui.centerText(canvas, band(card, 0, 20), name, rgb);
            const installed = if (self.store) |store| store.find(name) else null;
            const detail = if (installed) |entry| std.fmt.bufPrint(&buffer, "{s}  /  {t}  /  {s}", .{ entry.tag, entry.kind, label(app, canvas, if (!entry.enabled and entry.previous != null) .market_staged else if (entry.enabled) .market_enabled else .market_disabled) }) catch "" else self.results[index].description orelse "GitHub";
            ui.centerText(canvas, band(card, 22, 20), detail, theme.muted);
        }
    }
}
