const std = @import("std");

pub fn search(io: std.Io, allocator: std.mem.Allocator, writer: *std.Io.Writer) !void {
    const result = try std.process.run(allocator, io, .{
        .argv = &.{ "gh", "api", "search/repositories?q=topic%3Apaint-z-plugin&per_page=100" },
        .stdout_limit = .limited(5 * 1024 * 1024),
        .stderr_limit = .limited(64 * 1024),
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    if (!result.term.success()) {
        try writer.writeAll("GitHub topic search failed; check gh installation and authentication.\n");
        if (result.stderr.len != 0) try writer.writeAll(result.stderr);
        return error.GitHubSearchFailed;
    }
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, result.stdout, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidGitHubResponse;
    const items_value = parsed.value.object.get("items") orelse return error.InvalidGitHubResponse;
    if (items_value != .array) return error.InvalidGitHubResponse;
    const items = items_value.array;
    if (items.items.len == 0) {
        try writer.writeAll("No repositories found for topic paint-z-plugin.\n");
        return;
    }
    for (items.items) |item| {
        if (item != .object) return error.InvalidGitHubResponse;
        const name = item.object.get("full_name") orelse return error.InvalidGitHubResponse;
        const url = item.object.get("html_url") orelse return error.InvalidGitHubResponse;
        if (name != .string or url != .string) return error.InvalidGitHubResponse;
        try writeField(writer, name);
        try writer.writeByte('\t');
        try writeField(writer, url);
        try writer.writeByte('\t');
        try writeField(writer, item.object.get("description") orelse .null);
        try writer.writeByte('\n');
    }
}

fn writeField(writer: *std.Io.Writer, value: std.json.Value) !void {
    if (value == .string) {
        for (value.string) |byte| try writer.writeByte(if (byte == '\t' or byte == '\r' or byte == '\n') ' ' else byte);
    }
}

test "GitHub market fields cannot inject extra TSV rows" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try writeField(&output.writer, .{ .string = "user/repo\nother" });
    try std.testing.expectEqualStrings("user/repo other", output.written());
}
