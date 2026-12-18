const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
pub const limit = 256 * 1024 * 1024;

fn integer(comptime Integer: type, bytes: []const u8, offset: usize) !Integer {
    if (offset > bytes.len or @sizeOf(Integer) > bytes.len - offset) return error.InvalidOraZip;
    return std.mem.readInt(Integer, bytes[offset..][0..@sizeOf(Integer)], .little);
}

pub fn validPath(name: []const u8) bool {
    if (name.len == 0 or name.len > 4096 or !std.unicode.utf8ValidateSlice(name)) return false;
    if (std.mem.indexOfAny(u8, name, "\\:\x00") != null) return false;
    var parts = std.mem.splitScalar(u8, name, '/');
    while (parts.next()) |part| {
        if (part.len == 0) return parts.index == null and name.len > 1 and name[name.len - 2] != '/';
        if (std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

pub const Entry = struct {
    name: []const u8,
    method: u16,
    checksum: u32,
    size: u32,
    compressed: []const u8,
    offset: usize,
    end: usize,
    extra_length: u16,

    pub fn extract(self: Entry, allocator: Allocator) ![]u8 {
        const output = try allocator.alloc(u8, self.size);
        errdefer allocator.free(output);
        if (self.method == 0) {
            if (output.len != self.compressed.len) return error.InvalidOraZip;
            @memcpy(output, self.compressed);
        } else {
            var reader: std.Io.Reader = .fixed(self.compressed);
            var window: [std.compress.flate.max_window_len]u8 = undefined;
            var decompress: std.compress.flate.Decompress = .init(&reader, .raw, &window);
            decompress.reader.readSliceAll(output) catch return error.InvalidOraZip;
            var extra: [1]u8 = undefined;
            const count = decompress.reader.readSliceShort(&extra) catch return error.InvalidOraZip;
            if (count != 0 or decompress.err != null or reader.seek != self.compressed.len) return error.InvalidOraZip;
        }
        if (@import("checksum.zig").hash(output) != self.checksum) return error.OraChecksumMismatch;
        return output;
    }
};

pub const Archive = struct {
    allocator: Allocator,
    entries: std.ArrayList(Entry) = .empty,

    pub fn deinit(self: *Archive) void {
        self.entries.deinit(self.allocator);
    }

    pub fn find(self: Archive, name: []const u8) ?Entry {
        for (self.entries.items) |entry| if (std.mem.eql(u8, entry.name, name)) return entry;
        return null;
    }

    pub fn init(allocator: Allocator, bytes: []const u8) !Archive {
        if (bytes.len > limit) return error.OraTooLarge;
        if (bytes.len < 22) return error.InvalidOraZip;
        var end_offset = bytes.len - 22;
        while (true) : (end_offset -= 1) {
            if (try integer(u32, bytes, end_offset) == 0x06054b50 and
                @as(usize, try integer(u16, bytes, end_offset + 20)) == bytes.len - end_offset - 22) break;
            if (end_offset == 0 or bytes.len - end_offset > 65557) return error.InvalidOraZip;
        }
        const end = bytes[end_offset..];
        const count = try integer(u16, end, 10);
        if (try integer(u16, end, 4) != 0 or try integer(u16, end, 6) != 0 or
            try integer(u16, end, 8) != count) return error.UnsupportedOraZip;
        if (count == 0 or count > 1024) return error.OraTooLarge;
        const directory_offset: usize = try integer(u32, end, 16);
        const directory_size: usize = try integer(u32, end, 12);
        if (directory_offset > end_offset or directory_size != end_offset - directory_offset) return error.InvalidOraZip;
        var archive: Archive = .{ .allocator = allocator };
        errdefer archive.deinit();
        var cursor = directory_offset;
        var total: u64 = 0;
        for (0..count) |_| {
            if (cursor > end_offset or end_offset - cursor < 46) return error.InvalidOraZip;
            const header = bytes[cursor..end_offset];
            if (try integer(u32, header, 0) != 0x02014b50) return error.InvalidOraZip;
            const flags = try integer(u16, header, 8);
            const method = try integer(u16, header, 10);
            if (flags & ~@as(u16, 0x080e) != 0 or (method != 0 and method != 8) or
                try integer(u16, header, 34) != 0) return error.UnsupportedOraZip;
            const name_length: usize = try integer(u16, header, 28);
            const record_length = 46 + name_length + @as(usize, try integer(u16, header, 30)) + try integer(u16, header, 32);
            if (record_length > header.len) return error.InvalidOraZip;
            const name = header[46..][0..name_length];
            if (!validPath(name)) return error.InvalidOraPath;
            const compressed_size: usize = try integer(u32, header, 20);
            const size = try integer(u32, header, 24);
            total += size;
            if (total > limit) return error.OraTooLarge;
            const local_offset: usize = try integer(u32, header, 42);
            if (local_offset > directory_offset or directory_offset - local_offset < 30) return error.InvalidOraZip;
            const local = bytes[local_offset..directory_offset];
            const extra_length = try integer(u16, local, 28);
            const data_offset = 30 + name_length + @as(usize, extra_length);
            if (try integer(u32, local, 0) != 0x04034b50 or
                try integer(u16, local, 6) != flags or try integer(u16, local, 8) != method or
                try integer(u16, local, 26) != name_length or data_offset > local.len or
                !std.mem.eql(u8, local[30..][0..name_length], name) or compressed_size > local.len - data_offset) return error.InvalidOraZip;
            const checksum = try integer(u32, header, 16);
            if (flags & 8 == 0 and (try integer(u32, local, 14) != checksum or
                try integer(u32, local, 18) != compressed_size or try integer(u32, local, 22) != size)) return error.InvalidOraZip;
            var extent = data_offset + compressed_size;
            if (flags & 8 != 0) {
                if (try integer(u32, local, extent) == 0x08074b50) extent += 4;
                if (try integer(u32, local, extent) != checksum or try integer(u32, local, extent + 4) != compressed_size or
                    try integer(u32, local, extent + 8) != size) return error.InvalidOraZip;
                extent += 12;
            }
            const entry: Entry = .{ .name = name, .method = method, .checksum = checksum, .size = size, .compressed = local[data_offset..][0..compressed_size], .offset = local_offset, .end = local_offset + extent, .extra_length = extra_length };
            for (archive.entries.items) |previous| {
                if (std.mem.eql(u8, previous.name, name) or (entry.offset < previous.end and previous.offset < entry.end)) return error.InvalidOraZip;
            }
            try archive.entries.append(allocator, entry);
            cursor += record_length;
        }
        if (cursor != end_offset) return error.InvalidOraZip;
        return archive;
    }
};

fn writeInteger(writer: *Writer, comptime Integer: type, value: Integer) !void {
    var buffer: [@sizeOf(Integer)]u8 = undefined;
    std.mem.writeInt(Integer, &buffer, value, .little);
    try writer.writeAll(&buffer);
}

pub const Encoder = struct {
    output: Writer.Allocating,
    directory: Writer.Allocating,
    count: u16 = 0,

    pub fn init(allocator: Allocator) Encoder {
        return .{ .output = .init(allocator), .directory = .init(allocator) };
    }

    pub fn deinit(self: *Encoder) void {
        self.output.deinit();
        self.directory.deinit();
    }

    pub fn add(self: *Encoder, name: []const u8, bytes: []const u8) !void {
        if (name.len > 4096 or self.count >= 1024 or bytes.len > limit or
            self.output.written().len + self.directory.written().len + bytes.len + 76 + 2 * name.len + 22 > limit) return error.OraTooLarge;
        const offset: u32 = @intCast(self.output.written().len);
        const size: u32 = @intCast(bytes.len);
        const checksum = @import("checksum.zig").hash(bytes);
        const name_length: u16 = @intCast(name.len);
        const output = &self.output.writer;
        try writeInteger(output, u32, 0x04034b50);
        for ([_]u16{ 20, 0x800, 0, 0, 0x21 }) |value| try writeInteger(output, u16, value);
        for ([_]u32{ checksum, size, size }) |value| try writeInteger(output, u32, value);
        try writeInteger(output, u16, name_length);
        try writeInteger(output, u16, 0);
        try output.writeAll(name);
        try output.writeAll(bytes);
        const directory = &self.directory.writer;
        try writeInteger(directory, u32, 0x02014b50);
        for ([_]u16{ 20, 20, 0x800, 0, 0, 0x21 }) |value| try writeInteger(directory, u16, value);
        for ([_]u32{ checksum, size, size }) |value| try writeInteger(directory, u32, value);
        for ([_]u16{ name_length, 0, 0, 0, 0 }) |value| try writeInteger(directory, u16, value);
        try writeInteger(directory, u32, 0);
        try writeInteger(directory, u32, offset);
        try directory.writeAll(name);
        self.count += 1;
    }

    pub fn finish(self: *Encoder) ![]u8 {
        const offset: u32 = @intCast(self.output.written().len);
        const size: u32 = @intCast(self.directory.written().len);
        const output = &self.output.writer;
        try output.writeAll(self.directory.written());
        try writeInteger(output, u32, 0x06054b50);
        for ([_]u16{ 0, 0, self.count, self.count }) |value| try writeInteger(output, u16, value);
        try writeInteger(output, u32, size);
        try writeInteger(output, u32, offset);
        try writeInteger(output, u16, 0);
        return self.output.toOwnedSlice();
    }
};
