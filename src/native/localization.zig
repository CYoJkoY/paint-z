const std = @import("std");
const data = @import("messages");

pub const Key = std.meta.FieldEnum(@TypeOf(data.english));

const Pack = struct {
    locale: []const u8,
    messages: std.json.ArrayHashMap([]const u8),
};

pack: ?std.json.Parsed(Pack) = null,

const Catalog = @This();

pub fn english(key: Key) []const u8 {
    return switch (key) {
        inline else => |tag| @field(data.english, @tagName(tag)),
    };
}

fn matchLocale(requested: []const u8) ?[]const u8 {
    for (data.locales) |locale| {
        if (locale.len != requested.len) continue;
        for (locale, requested) |expected, actual| {
            if (std.ascii.toLower(expected) != std.ascii.toLower(if (actual == '_') '-' else actual)) break;
        } else return locale;
    }
    return null;
}

fn localeFor(request: []const u8) []const u8 {
    var tag = request[0 .. std.mem.indexOfAny(u8, request, ".@") orelse request.len];
    while (true) {
        if (matchLocale(tag)) |locale| return locale;
        const separator = std.mem.lastIndexOfAny(u8, tag, "-_") orelse break;
        if (std.ascii.eqlIgnoreCase(tag[0..separator], "zh")) {
            const variant = tag[separator + 1 ..];
            if (std.ascii.eqlIgnoreCase(variant, "Hant") or std.ascii.eqlIgnoreCase(variant, "HK") or
                std.ascii.eqlIgnoreCase(variant, "MO")) return matchLocale("zh-TW") orelse "en";
        }
        tag = tag[0..separator];
    }
    if (std.ascii.eqlIgnoreCase(tag, "zh")) return matchLocale("zh-CN") orelse "en";
    if (std.ascii.eqlIgnoreCase(tag, "pt")) return matchLocale("pt-BR") orelse "en";
    return "en";
}

pub fn load(io: std.Io, allocator: std.mem.Allocator, request: []const u8) Catalog {
    const locale = localeFor(request);
    if (std.mem.eql(u8, locale, "en")) return .{};
    const exe_directory = std.process.executableDirPathAlloc(io, allocator) catch return .{};
    defer allocator.free(exe_directory);
    const path = std.fs.path.join(allocator, &.{ exe_directory, "translations" }) catch return .{};
    defer allocator.free(path);
    const directory = std.Io.Dir.openDirAbsolute(io, path, .{}) catch return .{};
    defer directory.close(io);
    return loadPack(io, allocator, directory, locale) catch .{};
}

fn loadPack(io: std.Io, allocator: std.mem.Allocator, directory: std.Io.Dir, locale: []const u8) !Catalog {
    const filename = try std.fmt.allocPrint(allocator, "{s}.translation", .{locale});
    defer allocator.free(filename);
    const file = try directory.openFile(io, filename, .{});
    defer file.close(io);
    if ((try file.length(io)) > 16 * 1024 * 1024) return error.TranslationTooLarge;
    var buffer: [4096]u8 = undefined;
    var reader = file.reader(io, &buffer);
    var json_reader: std.json.Reader = .init(allocator, &reader.interface);
    defer json_reader.deinit();
    const pack = try std.json.parseFromTokenSource(Pack, allocator, &json_reader, .{});
    errdefer pack.deinit();
    if (!std.mem.eql(u8, pack.value.locale, locale)) return error.LocaleMismatch;
    return .{ .pack = pack };
}

pub fn deinit(self: Catalog) void {
    if (self.pack) |pack| pack.deinit();
}

pub fn text(self: Catalog, key: Key) []const u8 {
    if (self.pack) |pack| {
        if (pack.value.messages.map.get(@tagName(key))) |value| {
            if (value.len != 0) return value;
        }
    }
    return english(key);
}

test "locale selection normalizes platform names and falls back to English" {
    try std.testing.expectEqualStrings("zh-CN", localeFor("zh_CN.UTF-8"));
    try std.testing.expectEqualStrings("zh-TW", localeFor("zh-Hant-HK"));
    try std.testing.expectEqualStrings("fr", localeFor("fr_CA.UTF-8@variant"));
    try std.testing.expectEqualStrings("pt-BR", localeFor("pt-PT"));
    try std.testing.expectEqualStrings("en", localeFor("../../fr"));
    try std.testing.expectEqualStrings("en", localeFor("C.UTF-8"));
}

test "only the requested pack is read and unfilled keys use built-in English" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    try directory.dir.writeFile(io, .{ .sub_path = "fr.translation", .data =
        \\{"locale":"fr","messages":{"tool_brush":"Pinceau","tool_eraser":"","action_open":"Ouvrir, \"ici\"\nMaintenant"}}
    });
    try directory.dir.writeFile(io, .{ .sub_path = "de.translation", .data = "not JSON" });
    const catalog = try loadPack(io, allocator, directory.dir, "fr");
    defer catalog.deinit();
    try std.testing.expectEqualStrings("Pinceau", catalog.text(.tool_brush));
    try std.testing.expectEqualStrings("Eraser", catalog.text(.tool_eraser));
    try std.testing.expectEqualStrings("Save", catalog.text(.action_save));
    try std.testing.expectEqualStrings("Ouvrir, \"ici\"\nMaintenant", catalog.text(.action_open));
    try std.testing.expectError(error.FileNotFound, loadPack(io, allocator, directory.dir, "ja"));
    try directory.dir.writeFile(io, .{ .sub_path = "ja.translation", .data =
        \\{"locale":"en","messages":{}}
    });
    try std.testing.expectError(error.LocaleMismatch, loadPack(io, allocator, directory.dir, "ja"));
}
