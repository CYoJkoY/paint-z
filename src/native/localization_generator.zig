const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;

const Row = struct {
    bytes: std.ArrayList(u8) = .empty,
    ends: std.ArrayList(usize) = .empty,

    fn deinit(self: *Row, allocator: Allocator) void {
        self.bytes.deinit(allocator);
        self.ends.deinit(allocator);
    }

    fn cell(self: Row, index: usize) []const u8 {
        const start = if (index == 0) 0 else self.ends.items[index - 1];
        return self.bytes.items[start..self.ends.items[index]];
    }

    fn next(self: *Row, allocator: Allocator, reader: *Io.Reader) !bool {
        self.bytes.clearRetainingCapacity();
        self.ends.clearRetainingCapacity();
        var current = reader.takeByte() catch |err| switch (err) {
            error.EndOfStream => return false,
            else => return err,
        };
        while (true) {
            var byte: ?u8 = current;
            if (current == '"') {
                while (true) {
                    const quoted = reader.takeByte() catch |err| switch (err) {
                        error.EndOfStream => return error.UnclosedQuote,
                        else => return err,
                    };
                    if (quoted == '"') {
                        byte = try takeOptional(reader);
                        if (byte != '"') break;
                    }
                    try self.bytes.append(allocator, quoted);
                }
            } else {
                while (byte) |unquoted| {
                    if (unquoted == ',' or unquoted == '\n' or unquoted == '\r') break;
                    if (unquoted == '"') return error.UnexpectedQuote;
                    try self.bytes.append(allocator, unquoted);
                    byte = try takeOptional(reader);
                }
            }
            try self.ends.append(allocator, self.bytes.items.len);
            switch (byte orelse return true) {
                '\n' => return true,
                '\r' => {
                    if (try takeOptional(reader) != '\n') return error.ExpectedLineFeed;
                    return true;
                },
                ',' => current = (try takeOptional(reader)) orelse {
                    try self.ends.append(allocator, self.bytes.items.len);
                    return true;
                },
                else => return error.UnexpectedAfterQuote,
            }
        }
    }
};

fn takeOptional(reader: *Io.Reader) !?u8 {
    return reader.takeByte() catch |err| switch (err) {
        error.EndOfStream => null,
        else => err,
    };
}

fn validKey(key: []const u8) bool {
    if (key.len == 0 or key[0] < 'a' or key[0] > 'z') return false;
    for (key) |byte| {
        if ((byte < 'a' or byte > 'z') and !std.ascii.isDigit(byte) and byte != '_') return false;
    }
    return true;
}

fn validLocale(locale: []const u8) bool {
    var parts = std.mem.splitScalar(u8, locale, '-');
    const language = parts.first();
    if (language.len < 2 or language.len > 3) return false;
    for (language) |byte| if (!std.ascii.isLower(byte)) return false;
    while (parts.next()) |part| {
        if (part.len < 2 or part.len > 8) return false;
        for (part) |byte| if (!std.ascii.isAlphanumeric(byte)) return false;
    }
    return true;
}

fn validateHeader(row: Row) !void {
    if (row.ends.items.len < 14) return error.ExpectedAtLeast13Locales;
    if (!std.mem.eql(u8, row.cell(0), "key") or !std.mem.eql(u8, row.cell(1), "en")) return error.ExpectedKeyAndEnglish;
    for (1..row.ends.items.len) |index| {
        const locale = row.cell(index);
        if (!validLocale(locale)) return error.InvalidLocale;
        for (1..index) |previous| {
            if (std.ascii.eqlIgnoreCase(locale, row.cell(previous))) return error.DuplicateLocale;
        }
    }
}

fn validateRow(row: Row, columns: usize, keys: *std.StringHashMap(void), allocator: Allocator) !void {
    if (row.ends.items.len != columns) return error.WrongColumnCount;
    const key = row.cell(0);
    if (!validKey(key)) return error.InvalidKey;
    if (keys.contains(key)) return error.DuplicateKey;
    if (row.cell(1).len == 0) return error.MissingEnglish;
    for (1..columns) |index| {
        const text = row.cell(index);
        if (!std.unicode.utf8ValidateSlice(text) or std.mem.indexOfScalar(u8, text, 0) != null) return error.InvalidText;
    }
    const owned = try allocator.dupe(u8, key);
    errdefer allocator.free(owned);
    try keys.put(owned, {});
}

const Pack = struct {
    buffer: [4096]u8 = undefined,
    writer: Io.File.Writer,
    first: bool = true,
};

fn generate(reader: *Io.Reader, english: *Io.Writer, directory: Io.Dir, io: Io, allocator: Allocator, record: *usize) !void {
    if (reader.peek(3)) |prefix| {
        if (std.mem.eql(u8, prefix, "\xef\xbb\xbf")) reader.toss(3);
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => return err,
    }

    var row: Row = .{};
    defer row.deinit(allocator);
    if (!try row.next(allocator, reader)) return error.MissingHeader;
    try validateHeader(row);
    const columns = row.ends.items.len;
    const packs = try allocator.alloc(Pack, columns - 1);
    defer allocator.free(packs);
    var opened: usize = 0;
    defer for (packs[0..opened]) |*pack| pack.writer.file.close(io);

    try english.writeAll("pub const locales = [_][]const u8{\n");
    for (packs, 1..) |*pack, index| {
        const locale = row.cell(index);
        const name = try std.fmt.allocPrint(allocator, "{s}.translation", .{locale});
        defer allocator.free(name);
        const file = try directory.createFile(io, name, .{});
        pack.writer = .init(file, io, &pack.buffer);
        pack.first = true;
        opened += 1;
        try pack.writer.interface.print("{{\"locale\":\"{s}\",\"messages\":{{", .{locale});
        try english.print("    \"{s}\",\n", .{locale});
    }
    try english.writeAll("};\npub const english = .{\n");

    var keys = std.StringHashMap(void).init(allocator);
    defer {
        var iterator = keys.keyIterator();
        while (iterator.next()) |key| allocator.free(key.*);
        keys.deinit();
    }
    record.* += 1;
    while (try row.next(allocator, reader)) : (record.* += 1) {
        try validateRow(row, columns, &keys, allocator);
        const key = row.cell(0);
        try english.print("    .@\"{s}\" = \"{f}\",\n", .{ key, std.zig.fmtString(row.cell(1)) });
        for (packs, 1..) |*pack, index| {
            const text = row.cell(index);
            if (text.len == 0) continue;
            const writer = &pack.writer.interface;
            if (!pack.first) try writer.writeByte(',');
            pack.first = false;
            try writer.print("\n  \"{s}\":", .{key});
            try std.json.Stringify.value(text, .{}, writer);
        }
    }
    if (keys.count() == 0) return error.MissingMessages;
    try english.writeAll("};\n");
    try english.flush();
    for (packs) |*pack| {
        try pack.writer.interface.writeAll("\n}}\n");
        try pack.writer.interface.flush();
    }
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 4) return error.ExpectedCsvAndOutputPaths;
    const cwd = Io.Dir.cwd();
    const input = try cwd.openFile(init.io, args[1], .{});
    defer input.close(init.io);
    const english = try cwd.createFile(init.io, args[2], .{});
    defer english.close(init.io);
    const directory = try cwd.createDirPathOpen(init.io, args[3], .{});
    defer directory.close(init.io);

    var input_buffer: [8192]u8 = undefined;
    var english_buffer: [4096]u8 = undefined;
    var reader = input.reader(init.io, &input_buffer);
    var writer = english.writer(init.io, &english_buffer);
    var record: usize = 1;
    generate(&reader.interface, &writer.interface, directory, init.io, init.gpa, &record) catch |err| {
        std.log.err("{s}: CSV record {d}: {s}", .{ args[1], record, @errorName(err) });
        std.process.exit(1);
    };
}

test "CSV preserves multiline text, commas, doubled quotes and empty cells" {
    const allocator = std.testing.allocator;
    var reader: Io.Reader = .fixed("key,en,fr\r\nnotice,\"First, \"\"quoted\"\"\r\nSecond\nThird\",\r\nname,Name,");
    var row: Row = .{};
    defer row.deinit(allocator);
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectEqualStrings("First, \"quoted\"\r\nSecond\nThird", row.cell(1));
    try std.testing.expectEqualStrings("", row.cell(2));
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectEqualStrings("", row.cell(2));
    try std.testing.expect(!try row.next(allocator, &reader));
}

test "CSV rejects malformed records, locale columns and message keys" {
    const allocator = std.testing.allocator;
    var row: Row = .{};
    defer row.deinit(allocator);
    var reader: Io.Reader = .fixed("\"unclosed");
    try std.testing.expectError(error.UnclosedQuote, row.next(allocator, &reader));
    reader = .fixed("\"closed\"extra");
    try std.testing.expectError(error.UnexpectedAfterQuote, row.next(allocator, &reader));
    reader = .fixed("key,en,fr");
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectError(error.ExpectedAtLeast13Locales, validateHeader(row));
    reader = .fixed("key,en,fr,de,ru,ja,ko,es,it,pl,nl,zh-CN,zh-TW,zh-cn");
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectError(error.DuplicateLocale, validateHeader(row));

    var keys = std.StringHashMap(void).init(allocator);
    defer {
        var iterator = keys.keyIterator();
        while (iterator.next()) |key| allocator.free(key.*);
        keys.deinit();
    }
    reader = .fixed("name,Name,Nom\nname,Other,Autre\nmissing,,Nom\ninvalid,\xff,Nom\nshort,Short\nBad key,Name,Nom");
    try std.testing.expect(try row.next(allocator, &reader));
    try validateRow(row, 3, &keys, allocator);
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectError(error.DuplicateKey, validateRow(row, 3, &keys, allocator));
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectError(error.MissingEnglish, validateRow(row, 3, &keys, allocator));
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectError(error.InvalidText, validateRow(row, 3, &keys, allocator));
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectError(error.WrongColumnCount, validateRow(row, 3, &keys, allocator));
    try std.testing.expect(try row.next(allocator, &reader));
    try std.testing.expectError(error.InvalidKey, validateRow(row, 3, &keys, allocator));
}

test "generator writes only the selected column to each pack and keeps UTF-8 verbatim" {
    const io = std.testing.io;
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    var reader: Io.Reader = .fixed("\xef\xbb\xbfkey,en,zh-CN,zh-TW,ja,ko,fr,de,es,it,pt-BR,ru,pl,nl\r\n" ++
        "notice,English,\"第一行,\"\"引号\"\"\n第二行\",繁體,日本語,한국어,,Deutsch,Español,Italiano,Português,Русский,Polski,Nederlands\r\n");
    var buffer: [4096]u8 = undefined;
    var english: Io.Writer = .fixed(&buffer);
    var record: usize = 1;
    try generate(&reader, &english, directory.dir, io, std.testing.allocator, &record);
    const chinese = try directory.dir.readFileAlloc(io, "zh-CN.translation", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(chinese);
    try std.testing.expectEqualStrings("{\"locale\":\"zh-CN\",\"messages\":{\n  \"notice\":\"第一行,\\\"引号\\\"\\n第二行\"\n}}\n", chinese);
    const french = try directory.dir.readFileAlloc(io, "fr.translation", std.testing.allocator, .limited(4096));
    defer std.testing.allocator.free(french);
    try std.testing.expectEqualStrings("{\"locale\":\"fr\",\"messages\":{\n}}\n", french);
    try std.testing.expect(std.mem.indexOf(u8, english.buffered(), ".@\"notice\" = \"English\"") != null);
}
