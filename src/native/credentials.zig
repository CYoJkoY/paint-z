const std = @import("std");
const windows = @import("builtin").os.tag == .windows;
const win = if (windows) @import("win32") else struct {};
const Token = @import("market_github.zig").Token;
const target = std.unicode.utf8ToUtf16LeStringLiteral("paint-z:github.com");

pub fn restore(io: std.Io, token: *Token) !void {
    return restoreNamed(io, token, target);
}

fn restoreNamed(io: std.Io, token: *Token, name: [*:0]const u16) !void {
    if (windows) {
        var credential: [*c]win.CREDENTIALW = null;
        if (win.CredReadW(name, win.CRED_TYPE_GENERIC, 0, &credential) == 0) {
            if (win.GetLastError() == win.ERROR_NOT_FOUND) return;
            return error.CredentialStore;
        }
        defer win.CredFree(credential);
        const bytes = credential.*.CredentialBlob[0..credential.*.CredentialBlobSize];
        defer std.crypto.secureZero(u8, bytes);
        if (!token.append(bytes)) return error.CredentialStore;
    } else {
        const allocator = std.heap.page_allocator;
        const result = try std.process.run(allocator, io, .{ .argv = &.{ "secret-tool", "lookup", "application", "paint-z", "service", "github.com" }, .stdout_limit = .limited(258) });
        defer allocator.free(result.stderr);
        defer allocator.free(result.stdout);
        defer std.crypto.secureZero(u8, result.stdout);
        if (!result.term.success() and result.stderr.len == 0) return;
        if (!result.term.success() or !token.append(std.mem.trimEnd(u8, result.stdout, "\r\n"))) return error.CredentialStore;
    }
}

pub fn store(io: std.Io, token: *Token) !void {
    return storeNamed(io, token, target);
}

fn storeNamed(io: std.Io, token: *Token, name: [*:0]const u16) !void {
    if (windows) {
        if (token.len == 0) {
            if (win.CredDeleteW(name, win.CRED_TYPE_GENERIC, 0) == 0 and win.GetLastError() != win.ERROR_NOT_FOUND) return error.CredentialStore;
            return;
        }
        var credential = std.mem.zeroes(win.CREDENTIALW);
        credential.Type = win.CRED_TYPE_GENERIC;
        credential.TargetName = @constCast(name);
        credential.UserName = @constCast(std.unicode.utf8ToUtf16LeStringLiteral("GitHub"));
        credential.Persist = win.CRED_PERSIST_LOCAL_MACHINE;
        credential.CredentialBlobSize = @intCast(token.len);
        credential.CredentialBlob = &token.bytes;
        if (win.CredWriteW(&credential, 0) == 0) return error.CredentialStore;
    } else {
        var process = try std.process.spawn(io, .{
            .argv = if (token.len == 0) &.{ "secret-tool", "clear", "application", "paint-z", "service", "github.com" } else &.{ "secret-tool", "store", "--label=paint-z GitHub", "application", "paint-z", "service", "github.com" },
            .stdin = .pipe,
            .stdout = .ignore,
            .stderr = .ignore,
        });
        defer process.kill(io);
        try process.stdin.?.writeStreamingAll(io, token.bytes[0..token.len]);
        process.stdin.?.close(io);
        process.stdin = null;
        if (!(try process.wait(io)).success()) return error.CredentialStore;
    }
}

test "opt-in Windows credential round trip uses an isolated target" {
    if (!windows) return;
    const allocator = std.testing.allocator;
    if (!try std.testing.environ.containsUnempty(allocator, "PAINTZ_TEST_VAULT")) return error.SkipZigTest;
    const io = std.testing.io;
    var nonce: [16]u8 = undefined;
    try io.randomSecure(&nonce);
    var buffer: [64]u8 = undefined;
    const unique = try std.fmt.bufPrint(&buffer, "paint-z:test:{s}", .{std.fmt.bytesToHex(nonce, .lower)});
    const name = try std.unicode.utf8ToUtf16LeAllocZ(allocator, unique);
    defer allocator.free(name);
    var initial: Token = .{};
    try std.testing.expect(initial.append("test_only_placeholder"));
    try storeNamed(io, &initial, name);
    initial.clear();
    errdefer storeNamed(io, &initial, name) catch {};
    var restored: Token = .{};
    try restoreNamed(io, &restored, name);
    try std.testing.expectEqualStrings("test_only_placeholder", restored.bytes[0..restored.len]);
    restored.clear();
    try storeNamed(io, &restored, name);
    try restoreNamed(io, &restored, name);
    try std.testing.expectEqual(0, restored.len);
}
