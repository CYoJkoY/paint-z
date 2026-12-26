const std = @import("std");
const allocator = std.heap.page_allocator;
const cipher = std.crypto.aead.chacha_poly.XChaCha20Poly1305;
const argon = std.crypto.pwhash.argon2;
const magic = "PZSET001";
const header_size = magic.len + 16 + cipher.nonce_length;
const prefix = header_size + cipher.tag_length;

fn derive(io: std.Io, password: []const u8, salt: []const u8, key: *[cipher.key_length]u8) !void {
    if (password.len < 8) return error.ShortPassword;
    try argon.kdf(allocator, key, password, salt, .{ .t = 2, .m = 19456, .p = 1 }, .argon2id, io);
}

pub fn seal(io: std.Io, password: []const u8, data: []const u8) ![]u8 {
    const bytes = try allocator.alloc(u8, prefix + data.len);
    errdefer allocator.free(bytes);
    @memcpy(bytes[0..magic.len], magic);
    try io.randomSecure(bytes[magic.len..header_size]);
    var key: [cipher.key_length]u8 = undefined;
    defer std.crypto.secureZero(u8, &key);
    try derive(io, password, bytes[magic.len..][0..16], &key);
    cipher.encrypt(bytes[prefix..], bytes[header_size..prefix], data, bytes[0..header_size], bytes[magic.len + 16 .. header_size].*, key);
    return bytes;
}

pub fn unseal(io: std.Io, password: []const u8, bytes: []const u8) ![]u8 {
    if (bytes.len <= prefix or !std.mem.startsWith(u8, bytes, magic)) return error.InvalidBackup;
    var key: [cipher.key_length]u8 = undefined;
    defer std.crypto.secureZero(u8, &key);
    try derive(io, password, bytes[magic.len..][0..16], &key);
    const data = try allocator.alloc(u8, bytes.len - prefix);
    errdefer allocator.free(data);
    try cipher.decrypt(data, bytes[prefix..], bytes[header_size..prefix].*, bytes[0..header_size], bytes[magic.len + 16 .. header_size].*, key);
    return data;
}

pub fn write(io: std.Io, path: []const u8, data: []const u8) !void {
    return writeAtomic(io, path, data, true);
}

pub fn writeAtomic(io: std.Io, path: []const u8, data: []const u8, replace: bool) !void {
    var file = try std.Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = replace });
    defer file.deinit(io);
    try file.file.writeStreamingAll(io, data);
    try file.file.sync(io);
    if (replace) try file.replace(io) else try file.link(io);
}

pub fn read(io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(64 * 1024));
}

test "atomic writes keep an existing file intact without replacement permission" {
    const io = std.testing.io;
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var absolute: [std.fs.max_path_bytes]u8 = undefined;
    const length = try directory.dir.realPath(io, &absolute);
    const path = try std.fs.path.join(std.testing.allocator, &.{ absolute[0..length], "project.pzdoc" });
    defer std.testing.allocator.free(path);
    try writeAtomic(io, path, "original", false);
    try std.testing.expectError(error.PathAlreadyExists, writeAtomic(io, path, "new", false));
    const original = try read(io, path);
    defer allocator.free(original);
    try std.testing.expectEqualStrings("original", original);
    try writeAtomic(io, path, "new", true);
    const updated = try read(io, path);
    defer allocator.free(updated);
    try std.testing.expectEqualStrings("new", updated);
}

pub const Swatches = struct {
    colors: [200]u32 = @splat(0),
    len: usize = 0,

    pub fn add(self: *Swatches, color: u32) !usize {
        if (std.mem.findScalar(u32, self.colors[0..self.len], color)) |index| return index;
        if (self.len == self.colors.len) return error.FullPalette;
        self.colors[self.len] = color;
        self.len += 1;
        return self.len - 1;
    }

    pub fn remove(self: *Swatches, color: u32) void {
        const index = std.mem.findScalar(u32, self.colors[0..self.len], color) orelse return;
        std.mem.copyForwards(u32, self.colors[index..], self.colors[index + 1 .. self.len]);
        self.len -= 1;
        self.colors[self.len] = 0;
    }

    pub fn encode(self: Swatches) ![]u8 {
        var output: std.Io.Writer.Allocating = .init(allocator);
        defer output.deinit();
        for (self.colors[0..self.len]) |color| try output.writer.print("#{X:0>8}\n", .{color});
        return output.toOwnedSlice();
    }

    pub fn parse(data: []const u8) !Swatches {
        var result: Swatches = .{};
        var lines = std.mem.tokenizeAny(u8, data, "\r\n");
        while (lines.next()) |line| {
            if ((line.len != 7 and line.len != 9) or line[0] != '#') return error.InvalidPalette;
            for (line[1..]) |digit| if (!std.ascii.isHex(digit)) return error.InvalidPalette;
            const value = try std.fmt.parseInt(u32, line[1..], 16);
            _ = try result.add(if (line.len == 7) value << 8 | 255 else value);
        }
        if (result.len == 0) return error.InvalidPalette;
        return result;
    }
};

test "portable backup authenticates both password and payload" {
    const bytes = try seal(std.testing.io, "test-password", "paint-z");
    defer allocator.free(bytes);
    const clear = try unseal(std.testing.io, "test-password", bytes);
    defer allocator.free(clear);
    try std.testing.expectEqualStrings("paint-z", clear);
    try std.testing.expectError(error.AuthenticationFailed, unseal(std.testing.io, "wrong-password", bytes));
    bytes[bytes.len - 1] ^= 1;
    try std.testing.expectError(error.AuthenticationFailed, unseal(std.testing.io, "test-password", bytes));
}
