const std = @import("std");

/// Slice-by-8 CRC-32 (ISO-HDLC, the same polynomial and bit order as
/// `std.hash.Crc32`). The standard implementation folds one byte per step, so
/// project save/load and archive checks spend most of their time on the
/// checksum of multi-megabyte buffers.
const tables: [8][256]u32 = build: {
    @setEvalBranchQuota(10000);
    var result: [8][256]u32 = undefined;
    for (0..256) |index| {
        var value: u32 = index;
        for (0..8) |_| value = if (value & 1 != 0) (value >> 1) ^ 0xedb88320 else value >> 1;
        result[0][index] = value;
    }
    for (1..8) |slice| for (0..256) |index| {
        const previous = result[slice - 1][index];
        result[slice][index] = (previous >> 8) ^ result[0][previous & 0xff];
    };
    break :build result;
};

pub fn hash(bytes: []const u8) u32 {
    var crc: u32 = 0xffffffff;
    var index: usize = 0;
    while (index + 8 <= bytes.len) : (index += 8) {
        const first = std.mem.readInt(u32, bytes[index..][0..4], .little) ^ crc;
        const second = std.mem.readInt(u32, bytes[index + 4 ..][0..4], .little);
        crc = tables[7][first & 0xff] ^
            tables[6][(first >> 8) & 0xff] ^
            tables[5][(first >> 16) & 0xff] ^
            tables[4][first >> 24] ^
            tables[3][second & 0xff] ^
            tables[2][(second >> 8) & 0xff] ^
            tables[1][(second >> 16) & 0xff] ^
            tables[0][second >> 24];
    }
    while (index < bytes.len) : (index += 1) crc = tables[0][(crc ^ bytes[index]) & 0xff] ^ (crc >> 8);
    return ~crc;
}

test "slice-by-8 checksum matches the standard CRC-32" {
    try std.testing.expectEqual(@as(u32, 0), hash(""));
    try std.testing.expectEqual(std.hash.Crc32.hash("123456789"), hash("123456789"));
    try std.testing.expectEqual(std.hash.Crc32.hash("The quick brown fox jumps over the lazy dog"), hash("The quick brown fox jumps over the lazy dog"));
    var buffer: [4096]u8 = undefined;
    for (&buffer, 0..) |*byte, index| byte.* = @truncate(index * 37);
    try std.testing.expectEqual(std.hash.Crc32.hash(&buffer), hash(&buffer));
    for (0..40) |length| try std.testing.expectEqual(std.hash.Crc32.hash(buffer[0..length]), hash(buffer[0..length]));
}
