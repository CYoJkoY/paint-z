const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn validCharacter(value: u21) bool {
    return value == 9 or value == 10 or value == 13 or
        (value >= 0x20 and value <= 0xd7ff) or (value >= 0xe000 and value <= 0xfffd) or value >= 0x10000;
}

pub fn validate(bytes: []const u8) !void {
    const view = std.unicode.Utf8View.init(bytes) catch return error.InvalidOraXml;
    var iterator = view.iterator();
    while (iterator.nextCodepoint()) |value| if (!validCharacter(value)) return error.InvalidOraXml;
}

pub fn escape(writer: *std.Io.Writer, bytes: []const u8) !void {
    try validate(bytes);
    for (bytes) |byte| switch (byte) {
        '&' => try writer.writeAll("&amp;"),
        '<' => try writer.writeAll("&lt;"),
        '>' => try writer.writeAll("&gt;"),
        '"' => try writer.writeAll("&quot;"),
        '\t' => try writer.writeAll("&#9;"),
        '\n' => try writer.writeAll("&#10;"),
        '\r' => try writer.writeAll("&#13;"),
        else => try writer.writeByte(byte),
    };
}

const Attribute = struct { name: []const u8, value: []const u8 };
pub const Tag = struct {
    name: []const u8,
    closing: bool,
    empty: bool,
    attributes: [32]Attribute = undefined,
    count: usize = 0,

    pub fn get(self: Tag, name: []const u8) ?[]const u8 {
        for (self.attributes[0..self.count]) |attribute| if (std.mem.eql(u8, name, attribute.name)) return attribute.value;
        return null;
    }

    pub fn is(self: Tag, name: []const u8, closing: bool) bool {
        return self.closing == closing and std.mem.eql(u8, name, self.name);
    }
};

pub const Parser = struct {
    allocator: Allocator,
    bytes: []const u8,
    offset: usize = 0,

    fn whitespace(self: *Parser) bool {
        const start = self.offset;
        while (self.offset < self.bytes.len and std.mem.indexOfScalar(u8, " \t\r\n", self.bytes[self.offset]) != null) self.offset += 1;
        return self.offset != start;
    }

    fn name(self: *Parser) ![]const u8 {
        const start = self.offset;
        while (self.offset < self.bytes.len) : (self.offset += 1) {
            const byte = self.bytes[self.offset];
            if (!(std.ascii.isAlphanumeric(byte) or byte == ':' or byte == '_' or byte == '-' or byte == '.')) break;
        }
        if (start == self.offset or std.ascii.isDigit(self.bytes[start]) or self.bytes[start] == '-' or self.bytes[start] == '.') return error.InvalidOraXml;
        return self.bytes[start..self.offset];
    }

    fn value(self: *Parser) ![]const u8 {
        if (self.offset >= self.bytes.len) return error.InvalidOraXml;
        const quote = self.bytes[self.offset];
        if (quote != '\'' and quote != '"') return error.InvalidOraXml;
        self.offset += 1;
        var output: std.Io.Writer.Allocating = .init(self.allocator);
        defer output.deinit();
        while (self.offset < self.bytes.len and self.bytes[self.offset] != quote) {
            const byte = self.bytes[self.offset];
            self.offset += 1;
            if (byte == '<') return error.InvalidOraXml;
            if (byte == '&') {
                const remaining = self.bytes[self.offset..];
                const end = std.mem.indexOfScalar(u8, remaining, ';') orelse return error.InvalidOraXml;
                const entity = remaining[0..end];
                self.offset += end + 1;
                const codepoint: u21 = if (std.mem.eql(u8, entity, "amp")) '&' else if (std.mem.eql(u8, entity, "lt")) '<' else if (std.mem.eql(u8, entity, "gt")) '>' else if (std.mem.eql(u8, entity, "quot")) '"' else if (std.mem.eql(u8, entity, "apos")) '\'' else numeric: {
                    if (entity.len < 2 or entity[0] != '#') return error.InvalidOraXml;
                    const hexadecimal = entity[1] == 'x';
                    const digits = entity[if (hexadecimal) @as(usize, 2) else 1..];
                    if (digits.len == 0) return error.InvalidOraXml;
                    for (digits) |digit| if (!(std.ascii.isDigit(digit) or (hexadecimal and std.ascii.isHex(digit)))) return error.InvalidOraXml;
                    break :numeric std.fmt.parseInt(u21, digits, if (hexadecimal) 16 else 10) catch return error.InvalidOraXml;
                };
                if (!validCharacter(codepoint)) return error.InvalidOraXml;
                var encoded: [4]u8 = undefined;
                const length = std.unicode.utf8Encode(codepoint, &encoded) catch return error.InvalidOraXml;
                try output.writer.writeAll(encoded[0..length]);
            } else if (byte == '\r' or byte == '\n' or byte == '\t') {
                if (byte == '\r' and self.offset < self.bytes.len and self.bytes[self.offset] == '\n') self.offset += 1;
                try output.writer.writeByte(' ');
            } else try output.writer.writeByte(byte);
        }
        if (self.offset == self.bytes.len) return error.InvalidOraXml;
        self.offset += 1;
        return output.toOwnedSlice();
    }

    pub fn next(self: *Parser) !?Tag {
        if (self.offset == 0) {
            if (std.mem.startsWith(u8, self.bytes, "\xef\xbb\xbf")) self.offset = 3;
            if (std.mem.startsWith(u8, self.bytes[self.offset..], "<?xml")) {
                self.offset += 5;
                var attributes: usize = 0;
                var encoding_seen = false;
                var standalone_seen = false;
                while (true) {
                    const separated = self.whitespace();
                    if (std.mem.startsWith(u8, self.bytes[self.offset..], "?>")) {
                        if (attributes == 0) return error.InvalidOraXml;
                        self.offset += 2;
                        break;
                    }
                    if (!separated) return error.InvalidOraXml;
                    const attribute = try self.name();
                    _ = self.whitespace();
                    if (self.offset == self.bytes.len or self.bytes[self.offset] != '=') return error.InvalidOraXml;
                    self.offset += 1;
                    _ = self.whitespace();
                    const attribute_value = try self.value();
                    if (attributes == 0) {
                        if (!std.mem.eql(u8, attribute, "version") or !std.mem.eql(u8, attribute_value, "1.0")) return error.InvalidOraXml;
                    } else if (std.mem.eql(u8, attribute, "encoding") and !encoding_seen and !standalone_seen) {
                        if (!std.ascii.eqlIgnoreCase(attribute_value, "UTF-8")) return error.InvalidOraXml;
                        encoding_seen = true;
                    } else if (std.mem.eql(u8, attribute, "standalone") and !standalone_seen) {
                        if (!std.mem.eql(u8, attribute_value, "yes") and !std.mem.eql(u8, attribute_value, "no")) return error.InvalidOraXml;
                        standalone_seen = true;
                    } else return error.InvalidOraXml;
                    attributes += 1;
                }
            }
        }
        while (true) {
            _ = self.whitespace();
            if (self.offset == self.bytes.len) return null;
            const remaining = self.bytes[self.offset..];
            if (std.mem.startsWith(u8, remaining, "<!--")) {
                const end = std.mem.indexOf(u8, remaining[4..], "--") orelse return error.InvalidOraXml;
                if (!std.mem.startsWith(u8, remaining[4 + end ..], "-->")) return error.InvalidOraXml;
                self.offset += 4 + end + 3;
            } else break;
        }
        if (self.bytes[self.offset] != '<') return error.InvalidOraXml;
        self.offset += 1;
        if (self.offset == self.bytes.len) return error.InvalidOraXml;
        const closing = self.bytes[self.offset] == '/';
        if (closing) self.offset += 1;
        var tag: Tag = .{ .name = try self.name(), .closing = closing, .empty = false };
        while (true) {
            const separated = self.whitespace();
            if (self.offset >= self.bytes.len) return error.InvalidOraXml;
            if (self.bytes[self.offset] == '/' and !closing) {
                tag.empty = true;
                self.offset += 1;
            }
            if (self.offset < self.bytes.len and self.bytes[self.offset] == '>') {
                self.offset += 1;
                return tag;
            }
            if (tag.empty or closing or !separated or tag.count == tag.attributes.len) return error.InvalidOraXml;
            const attribute = try self.name();
            if (tag.get(attribute) != null) return error.InvalidOraXml;
            _ = self.whitespace();
            if (self.offset >= self.bytes.len or self.bytes[self.offset] != '=') return error.InvalidOraXml;
            self.offset += 1;
            _ = self.whitespace();
            tag.attributes[tag.count] = .{ .name = attribute, .value = try self.value() };
            tag.count += 1;
        }
    }
};
