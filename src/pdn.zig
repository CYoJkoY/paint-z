const std = @import("std");
const Surface = @import("surface.zig").Surface;
const Document = @import("document.zig").Document;
const Mode = @import("blend.zig").Mode;
const Selection = @import("selection.zig").Selection;
const effects = @import("effects.zig");
const Allocator = std.mem.Allocator;
const Io = std.Io;

/// Largest image the host protocol accepts, matching the .NET host's limit.
pub const maximum_dimension: u32 = 32768;
/// Longest accepted effect type name, matching the .NET host's limit.
pub const maximum_type_name: usize = 256;
/// Upper bound for the host's JSON response, twice the largest raw surface.
pub const maximum_response_bytes: usize = 2 * 512 * 1024 * 1024;

pub const default_timeout: Io.Timeout = .{ .duration = .{ .raw = .{ .nanoseconds = 120 * std.time.ns_per_s }, .clock = .awake } };

pub const Options = struct {
    /// Executable that runs the host assembly, normally `dotnet`.
    dotnet: []const u8,
    /// Path to `PaintZ.RealPdnHost.dll`.
    host: []const u8,
    /// Path to the Paint.NET effect assembly.
    plugin: []const u8,
    /// Paint.NET installation directory with `PaintDotNet.*.dll`.
    paint_net_directory: []const u8,
    /// Assembly-qualified effect type, for example `Flip.FlipHEffect`.
    type_name: []const u8,
    /// Deadline for the whole host call; the child is killed when it passes.
    timeout: Io.Timeout = default_timeout,
    /// Replaces the child environment when provided.
    environment: ?*const std.process.Environ.Map = null,
    /// Applies the full-surface result through the active, possibly feathered selection.
    selection: ?*const Selection = null,
    /// Effect property values by Paint.NET property name, passed to the host.
    properties: []const PropertyValue = &.{},
    filetype_save_preset: ?[]const u8 = null,
};

/// A classic effect property value. Paint.NET properties are typed, so a
/// number, a quoted member name or a boolean is forwarded without guessing.
pub const PropertyValue = struct {
    name: []const u8,
    value: std.json.Value,
};

fn validate(options: Options, surface: Surface) !void {
    if (surface.width == 0 or surface.height == 0 or surface.width > maximum_dimension or surface.height > maximum_dimension) return error.InvalidDimensions;
    if (options.selection) |selection| {
        if (selection.mask.width != surface.width or selection.mask.height != surface.height) return error.SelectionSizeMismatch;
    }
    if (options.type_name.len == 0 or options.type_name.len > maximum_type_name) return error.InvalidTypeName;
    if (options.dotnet.len == 0 or options.host.len == 0 or options.plugin.len == 0 or options.paint_net_directory.len == 0) return error.InvalidHostPath;
    if (options.properties.len > 128) return error.InvalidProperties;
    for (options.properties, 0..) |property, index| {
        if (property.name.len == 0 or property.name.len > 128 or !validPropertyValue(property.value)) return error.InvalidProperties;
        for (options.properties[0..index]) |previous| if (std.mem.eql(u8, property.name, previous.name)) return error.InvalidProperties;
    }
}

fn validPropertyNumber(value: std.json.Value) bool {
    return switch (value) {
        .float => |number| std.math.isFinite(number),
        .integer => true,
        else => false,
    };
}

fn validPropertyValue(value: std.json.Value) bool {
    return switch (value) {
        .string, .bool => true,
        .array => |pair| pair.items.len == 2 and validPropertyNumber(pair.items[0]) and validPropertyNumber(pair.items[1]),
        else => validPropertyNumber(value),
    };
}

const Roi = struct { x: u32, y: u32, width: u32, height: u32 };
const JsonResponse = struct { protocolVersion: u32, width: u32, height: u32, pixels: []const u8 };
const JsonDescription = struct { protocolVersion: u32, typeName: []const u8, properties: []const JsonProperty };
const JsonCatalog = struct { protocolVersion: u32, effects: []const []const u8 };
const JsonProperty = struct {
    name: []const u8,
    kind: []const u8,
    defaultValue: []const u8,
    choices: []const []const u8,
    minimumValue: ?f64 = null,
    maximumValue: ?f64 = null,
    vectorDefault: ?[2]f64 = null,
    vectorMinimum: ?[2]f64 = null,
    vectorMaximum: ?[2]f64 = null,
};

pub fn encodeRequest(allocator: Allocator, type_name: []const u8, surface: Surface, rgba: []const u8, roi: Roi, properties: []const PropertyValue) ![]u8 {
    var output: std.Io.Writer.Allocating = .init(allocator);
    errdefer output.deinit();
    try output.writer.print("{{\"protocolVersion\":3,\"typeName\":{f},\"width\":{d},\"height\":{d},\"roi\":{{\"x\":{d},\"y\":{d},\"width\":{d},\"height\":{d}}},\"properties\":{{", .{
        std.json.fmt(type_name, .{}),
        surface.width,
        surface.height,
        roi.x,
        roi.y,
        roi.width,
        roi.height,
    });
    for (properties, 0..) |property, index| {
        if (index != 0) try output.writer.writeAll(",");
        try output.writer.print("{f}:{f}", .{ std.json.fmt(property.name, .{}), std.json.fmt(property.value, .{}) });
    }
    try output.writer.writeAll("},\"pixels\":\"");
    try std.base64.standard.Encoder.encodeWriter(&output.writer, rgba);
    try output.writer.writeAll("\"}");
    return output.toOwnedSlice();
}

/// Parses and fully validates a host response before any pixel is returned.
pub fn decodeResponse(allocator: Allocator, width: u32, height: u32, json: []const u8) !Surface {
    var parsed = std.json.parseFromSlice(JsonResponse, allocator, json, .{ .ignore_unknown_fields = true }) catch return error.InvalidHostResponse;
    defer parsed.deinit();
    const response = parsed.value;
    if (response.protocolVersion != 1 or response.width != width or response.height != height) return error.InvalidHostResponse;
    var surface = try Surface.init(allocator, width, height);
    errdefer surface.deinit();
    try decodePixels(allocator, &surface, response.pixels);
    return surface;
}

fn decodePixels(allocator: Allocator, surface: *Surface, pixels: []const u8) !void {
    const width = surface.width;
    const height = surface.height;
    const expected_bytes = @as(usize, width) * height * 4;
    const decoded_length = std.base64.standard.Decoder.calcSizeForSlice(pixels) catch return error.InvalidHostResponse;
    if (decoded_length != expected_bytes) return error.InvalidHostResponse;
    const rgba = try allocator.alloc(u8, expected_bytes);
    defer allocator.free(rgba);
    std.base64.standard.Decoder.decode(rgba, pixels) catch return error.InvalidHostResponse;
    for (0..height) |row| for (0..width) |column| {
        const offset = (row * width + column) * 4;
        try surface.set(@intCast(column), @intCast(row), .{ .red = rgba[offset], .green = rgba[offset + 1], .blue = rgba[offset + 2], .alpha = rgba[offset + 3] });
    };
}

/// Renders `source` through a classic Paint.NET effect in a separate process.
///
/// On a non-zero exit, a timeout (the child is killed), a protocol mismatch or
/// a malformed surface this returns an error and never a partial surface. The
/// caller owns the returned surface. The process boundary is a lifecycle
/// boundary, not a security sandbox.
fn roiFor(selection: ?*const Selection, surface: Surface) Roi {
    const chosen = selection orelse return .{ .x = 0, .y = 0, .width = surface.width, .height = surface.height };
    const bounds = chosen.bounds() orelse return .{ .x = 0, .y = 0, .width = 0, .height = 0 };
    return .{
        .x = @intCast(bounds.left),
        .y = @intCast(bounds.top),
        .width = @intCast(bounds.right - bounds.left),
        .height = @intCast(bounds.bottom - bounds.top),
    };
}

/// Returns a validated description of a real Paint.NET effect. The caller owns
/// the returned JSON bytes and may parse them after this function returns.
pub fn describe(allocator: Allocator, io: Io, options: Options) ![]u8 {
    if (options.type_name.len == 0 or options.type_name.len > maximum_type_name) return error.InvalidTypeName;
    if (options.dotnet.len == 0 or options.host.len == 0 or options.plugin.len == 0 or options.paint_net_directory.len == 0) return error.InvalidHostPath;
    const request = try std.fmt.allocPrint(allocator, "{{\"protocolVersion\":3,\"typeName\":{f},\"action\":\"describe\"}}", .{std.json.fmt(options.type_name, .{})});
    defer allocator.free(request);
    const response = try runHost(allocator, io, options, request, 1024 * 1024);
    errdefer allocator.free(response);
    var parsed = std.json.parseFromSlice(JsonDescription, allocator, response, .{ .ignore_unknown_fields = true }) catch return error.InvalidHostResponse;
    defer parsed.deinit();
    if (parsed.value.protocolVersion != 1 or !std.mem.eql(u8, parsed.value.typeName, options.type_name)) return error.InvalidHostResponse;
    for (parsed.value.properties) |property| {
        if (property.name.len == 0 or !validPropertyKind(property.kind)) return error.InvalidHostResponse;
        if (!std.mem.eql(u8, property.kind, "enum") and property.choices.len != 0) return error.InvalidHostResponse;
        if (!validPropertyBounds(property)) return error.InvalidHostResponse;
    }
    return response;
}

fn validPropertyBounds(property: JsonProperty) bool {
    if (std.mem.eql(u8, property.kind, "vector2")) {
        if (property.minimumValue != null or property.maximumValue != null) return false;
        const defaults = property.vectorDefault orelse return false;
        const minima = property.vectorMinimum orelse return false;
        const maxima = property.vectorMaximum orelse return false;
        for (defaults, minima, maxima) |value, minimum, maximum| {
            if (!std.math.isFinite(value) or !std.math.isFinite(minimum) or !std.math.isFinite(maximum) or value < minimum or value > maximum) return false;
        }
        return true;
    }
    if (property.vectorDefault != null or property.vectorMinimum != null or property.vectorMaximum != null) return false;
    if (property.minimumValue == null and property.maximumValue == null) return true;
    if (!std.mem.eql(u8, property.kind, "number")) return false;
    if (property.minimumValue) |minimum| if (!std.math.isFinite(minimum)) return false;
    if (property.maximumValue) |maximum| if (!std.math.isFinite(maximum)) return false;
    if (property.minimumValue) |minimum| {
        if (property.maximumValue) |maximum| if (minimum > maximum) return false;
    }
    return true;
}

test "vector properties require two numeric axes with independent bounds" {
    var vector = JsonProperty{ .name = "Offset", .kind = "vector2", .defaultValue = "[0,0]", .choices = &.{}, .vectorDefault = .{ 0, 0 }, .vectorMinimum = .{ -1, -2 }, .vectorMaximum = .{ 1, 2 } };
    try std.testing.expect(validPropertyBounds(vector));
    vector.vectorDefault = .{ 0, 3 };
    try std.testing.expect(!validPropertyBounds(vector));
    vector.vectorMaximum = null;
    try std.testing.expect(!validPropertyBounds(vector));
    for ([_][]const u8{ "[0.5,-2]", "[1]", "[1,true]", "[0,1,2]" }, 0..) |text, index| {
        const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, text, .{});
        defer parsed.deinit();
        try std.testing.expectEqual(index == 0, validPropertyValue(parsed.value));
    }
}

test "classic effect property bounds must be finite ordered number metadata" {
    const number = JsonProperty{ .name = "Steps", .kind = "number", .defaultValue = "2", .choices = &.{}, .minimumValue = 0, .maximumValue = 10 };
    try std.testing.expect(validPropertyBounds(number));
    try std.testing.expect(validPropertyBounds(.{ .name = "Other", .kind = "number", .defaultValue = "0", .choices = &.{} }));
    try std.testing.expect(!validPropertyBounds(.{ .name = "Steps", .kind = "number", .defaultValue = "2", .choices = &.{}, .minimumValue = 11, .maximumValue = 10 }));
    try std.testing.expect(!validPropertyBounds(.{ .name = "Steps", .kind = "enum", .defaultValue = "0", .choices = &.{}, .minimumValue = 0 }));
    try std.testing.expect(!validPropertyBounds(.{ .name = "Steps", .kind = "number", .defaultValue = "0", .choices = &.{}, .minimumValue = std.math.nan(f64) }));
}

pub fn listEffects(allocator: Allocator, io: Io, options: Options) ![]u8 {
    if (options.dotnet.len == 0 or options.host.len == 0 or options.plugin.len == 0 or options.paint_net_directory.len == 0) return error.InvalidHostPath;
    const request = "{\"protocolVersion\":3,\"action\":\"list\"}";
    const response = try runHost(allocator, io, options, request, 1024 * 1024);
    errdefer allocator.free(response);
    try validateCatalog(allocator, response);
    return response;
}

fn validateCatalog(allocator: Allocator, response: []const u8) !void {
    var parsed = std.json.parseFromSlice(JsonCatalog, allocator, response, .{}) catch return error.InvalidHostResponse;
    defer parsed.deinit();
    if (parsed.value.protocolVersion != 1) return error.InvalidHostResponse;
    var names: std.StringHashMapUnmanaged(void) = .empty;
    defer names.deinit(allocator);
    for (parsed.value.effects) |name| {
        if (name.len == 0 or name.len > maximum_type_name or std.mem.indexOfScalar(u8, name, 0) != null) return error.InvalidHostResponse;
        if ((try names.getOrPut(allocator, name)).found_existing) return error.InvalidHostResponse;
    }
}

test "classic effect catalog requires unique CLI-compatible names and a known protocol" {
    try validateCatalog(std.testing.allocator, "{\"protocolVersion\":1,\"effects\":[]}");
    for ([_][]const u8{
        "{\"protocolVersion\":3,\"effects\":[]}",
        "{\"protocolVersion\":1,\"effects\":[\"\"]}",
        "{\"protocolVersion\":1,\"effects\":[\"Sample\",\"Sample\"]}",
        "{\"protocolVersion\":1,\"effects\":[\"Bad\\u0000Name\"]}",
    }) |response| try std.testing.expectError(error.InvalidHostResponse, validateCatalog(std.testing.allocator, response));
}

fn validPropertyKind(kind: []const u8) bool {
    inline for (.{ "number", "boolean", "enum", "string", "vector2", "unsupported" }) |candidate| {
        if (std.mem.eql(u8, kind, candidate)) return true;
    }
    return false;
}

pub fn render(allocator: Allocator, io: Io, options: Options, source: Surface) !Surface {
    try validate(options, source);
    if (options.selection) |selection| {
        if (selection.bounds() == null) return source.clone();
    }
    const pixel_count = std.math.mul(usize, @as(usize, source.width), source.height) catch return error.InvalidDimensions;
    const byte_count = std.math.mul(usize, pixel_count, 4) catch return error.InvalidDimensions;
    const rgba = try allocator.alloc(u8, byte_count);
    defer allocator.free(rgba);
    copyPixels(source, rgba);
    const roi = roiFor(options.selection, source);
    const request_json = try encodeRequest(allocator, options.type_name, source, rgba, roi, options.properties);
    defer allocator.free(request_json);

    const response_limit = @min(maximum_response_bytes, std.base64.standard.Encoder.calcSize(byte_count) + 4096);
    const stdout = try runHost(allocator, io, options, request_json, response_limit);
    defer allocator.free(stdout);
    var rendered = try decodeResponse(allocator, source.width, source.height, stdout);
    errdefer rendered.deinit();
    if (options.selection) |selection| {
        for (0..source.height) |row| for (0..source.width) |column| {
            const x: i32 = @intCast(column);
            const y: i32 = @intCast(row);
            const coverage = selection.coverage(x, y);
            if (coverage == 255) continue;
            try rendered.set(x, y, effects.mix(source.get(x, y), rendered.get(x, y), coverage));
        };
    }
    return rendered;
}

fn copyPixels(source: Surface, rgba: []u8) void {
    for (0..source.height) |row| for (0..source.width) |column| {
        const color = source.get(@intCast(column), @intCast(row));
        const offset = (row * source.width + column) * 4;
        rgba[offset..][0..4].* = .{ color.red, color.green, color.blue, color.alpha };
    };
}

pub const max_filetype_bytes = 512 * 1024 * 1024;
pub const maximum_save_preset_bytes = 1024 * 1024;
const FileTypeSavePreset = struct {
    protocolVersion: u32,
    typeName: []const u8,
    fileTypeName: []const u8,
    pluginSha256: []const u8,
    options: std.json.ArrayHashMap([]const u8),
};
const FileTypeLayer = struct { name: []const u8, visible: bool, opacity: f64, blendMode: []const u8, pixels: []const u8 };
const FileTypeDocument = struct { protocolVersion: u32, width: u32, height: u32, layers: []const FileTypeLayer };
const FileTypeInfo = struct { factoryTypeName: []const u8, name: []const u8, loadExtensions: []const []const u8, saveExtensions: []const []const u8 };
const filetype_modes = [_]struct { Mode, []const u8 }{
    .{ .normal, "Normal" },        .{ .multiply, "Multiply" },      .{ .additive, "Additive" },
    .{ .color_burn, "ColorBurn" }, .{ .color_dodge, "ColorDodge" }, .{ .reflect, "Reflect" },
    .{ .glow, "Glow" },            .{ .overlay, "Overlay" },        .{ .difference, "Difference" },
    .{ .negation, "Negation" },    .{ .lighten, "Lighten" },        .{ .darken, "Darken" },
    .{ .screen, "Screen" },        .{ .xor, "Xor" },
};

fn fileTypeMode(name: []const u8) !Mode {
    for (filetype_modes) |pair| if (std.mem.eql(u8, pair[1], name)) return pair[0];
    return error.UnsupportedPdnBlendMode;
}

fn fileTypeName(mode: Mode) ![]const u8 {
    for (filetype_modes) |pair| if (pair[0] == mode) return pair[1];
    return error.UnsupportedPdnBlendMode;
}

fn fileTypeLayerSize(width: u32, height: u32, count: usize) !usize {
    try @import("surface.zig").validateDimensions(width, height);
    const size = @as(usize, width) * height * 4;
    if (count == 0 or count > 128 or count > max_filetype_bytes / size) return error.InvalidFileTypeLayers;
    return size;
}

fn validFileTypeId(name: []const u8) bool {
    return name.len > 0 and name.len <= 1024 and std.mem.indexOfScalar(u8, name, 0) == null and std.unicode.utf8ValidateSlice(name);
}

fn parseFileTypePreset(allocator: Allocator, json: []const u8, factory: []const u8, name: []const u8) !std.json.Parsed(FileTypeSavePreset) {
    if (json.len > maximum_save_preset_bytes) return error.InvalidSavePreset;
    const parsed = std.json.parseFromSlice(FileTypeSavePreset, allocator, json, .{}) catch return error.InvalidSavePreset;
    errdefer parsed.deinit();
    const preset = parsed.value;
    if (preset.protocolVersion != 1 or !std.mem.eql(u8, preset.typeName, factory) or !std.mem.eql(u8, preset.fileTypeName, name)) return error.InvalidSavePreset;
    if (preset.pluginSha256.len != 64 or preset.options.map.count() > 128) return error.InvalidSavePreset;
    for (preset.pluginSha256) |character| if (!std.ascii.isHex(character)) return error.InvalidSavePreset;
    var total: usize = 0;
    var entries = preset.options.map.iterator();
    while (entries.next()) |entry| {
        const key = entry.key_ptr.*;
        const value = entry.value_ptr.*;
        if (!validFileTypeId(key) or key.len > 256 or value.len > 65536 or std.mem.indexOfScalar(u8, value, 0) != null) return error.InvalidSavePreset;
        total += key.len + value.len;
        if (total > maximum_save_preset_bytes / 2) return error.InvalidSavePreset;
    }
    return parsed;
}

pub fn fileTypeSaveOptions(allocator: Allocator, io: Io, options: Options, name: []const u8) ![]u8 {
    if (!validFileTypeId(options.type_name) or !validFileTypeId(name)) return error.InvalidTypeName;
    const preset = if (options.filetype_save_preset) |json| try parseFileTypePreset(allocator, json, options.type_name, name) else null;
    defer if (preset) |parsed| parsed.deinit();
    var buffer: Io.Writer.Allocating = .init(allocator);
    defer buffer.deinit();
    try buffer.writer.print("{{\"protocolVersion\":3,\"action\":\"filetype-options\",\"typeName\":{f},\"fileTypeName\":{f}", .{ std.json.fmt(options.type_name, .{}), std.json.fmt(name, .{}) });
    if (preset) |parsed| try buffer.writer.print(",\"saveOptions\":{f}", .{std.json.fmt(parsed.value, .{})});
    try buffer.writer.writeAll("}");
    const request = buffer.written();
    const response = try runHost(allocator, io, options, request, maximum_save_preset_bytes);
    errdefer allocator.free(response);
    const parsed = try parseFileTypePreset(allocator, response, options.type_name, name);
    parsed.deinit();
    return response;
}

pub fn listFileTypes(allocator: Allocator, io: Io, options: Options) ![]u8 {
    const response = try runHost(allocator, io, options, "{\"protocolVersion\":3,\"action\":\"filetype-list\"}", 1024 * 1024);
    errdefer allocator.free(response);
    const Catalog = struct { protocolVersion: u32, fileTypes: []const FileTypeInfo };
    const parsed = std.json.parseFromSlice(Catalog, allocator, response, .{}) catch return error.InvalidHostResponse;
    defer parsed.deinit();
    if (parsed.value.protocolVersion != 1) return error.InvalidHostResponse;
    for (parsed.value.fileTypes) |info| {
        if (!validFileTypeId(info.factoryTypeName) or !validFileTypeId(info.name)) return error.InvalidHostResponse;
    }
    return response;
}

fn decodeFileTypeDocument(allocator: Allocator, response: []const u8) !Document {
    const parsed = std.json.parseFromSlice(FileTypeDocument, allocator, response, .{}) catch return error.InvalidHostResponse;
    defer parsed.deinit();
    const source = parsed.value;
    if (source.protocolVersion != 1) return error.InvalidHostResponse;
    _ = try fileTypeLayerSize(source.width, source.height, source.layers.len);
    var document: Document = .{ .allocator = allocator, .width = source.width, .height = source.height };
    errdefer document.deinit();
    for (source.layers) |data| {
        if (!std.math.isFinite(data.opacity) or data.opacity < 0 or data.opacity > 1) return error.InvalidHostResponse;
        try document.addLayer(if (data.name.len == 0) "Layer" else data.name);
        const layer = &document.layers.items[document.active];
        layer.mode = try fileTypeMode(data.blendMode);
        layer.visible = data.visible;
        layer.opacity = @intFromFloat(@round(data.opacity * 255));
        try decodePixels(allocator, &layer.pixels, data.pixels);
    }
    return document;
}

pub fn loadFileType(allocator: Allocator, io: Io, options: Options, name: []const u8, bytes: []const u8) !Document {
    if (!validFileTypeId(options.type_name) or !validFileTypeId(name)) return error.InvalidTypeName;
    if (bytes.len == 0 or bytes.len > max_filetype_bytes) return error.InvalidFileTypeSize;
    var request: Io.Writer.Allocating = .init(allocator);
    defer request.deinit();
    try request.writer.print("{{\"protocolVersion\":3,\"action\":\"filetype-load\",\"typeName\":{f},\"fileTypeName\":{f},\"data\":\"", .{ std.json.fmt(options.type_name, .{}), std.json.fmt(name, .{}) });
    try std.base64.standard.Encoder.encodeWriter(&request.writer, bytes);
    try request.writer.writeAll("\"}");
    const response = try runHost(allocator, io, options, request.written(), maximum_response_bytes);
    defer allocator.free(response);
    return decodeFileTypeDocument(allocator, response);
}

fn writeFileTypeDocument(allocator: Allocator, writer: *Io.Writer, document: Document, factory: []const u8, name: []const u8, preset: ?FileTypeSavePreset) !void {
    if (!validFileTypeId(factory) or !validFileTypeId(name)) return error.InvalidTypeName;
    if (document.icc != null or document.profile != .srgb) return error.UnsupportedFileTypeProfile;
    const size = try fileTypeLayerSize(document.width, document.height, document.layers.items.len);
    const rgba = try allocator.alloc(u8, size);
    defer allocator.free(rgba);
    try writer.print("{{\"protocolVersion\":3,\"action\":\"filetype-save\",\"typeName\":{f},\"fileTypeName\":{f},\"width\":{d},\"height\":{d},\"layers\":[", .{ std.json.fmt(factory, .{}), std.json.fmt(name, .{}), document.width, document.height });
    for (document.layers.items, 0..) |layer, index| {
        if (layer.group or layer.parent != null or layer.clipping or layer.text != null or layer.offset_x != 0 or layer.offset_y != 0) return error.UnsupportedFileTypeLayer;
        if (layer.pixels.width != document.width or layer.pixels.height != document.height) return error.InvalidDimensions;
        if (index != 0) try writer.writeAll(",");
        const opacity = @as(f64, @floatFromInt(layer.opacity)) / 255;
        try writer.print("{{\"name\":{f},\"visible\":{},\"opacity\":{d},\"blendMode\":{f},\"pixels\":\"", .{ std.json.fmt(layer.name, .{}), layer.visible, opacity, std.json.fmt(try fileTypeName(layer.mode), .{}) });
        copyPixels(layer.pixels, rgba);
        try std.base64.standard.Encoder.encodeWriter(writer, rgba);
        try writer.writeAll("\"}");
    }
    try writer.writeAll("]");
    if (preset) |value| try writer.print(",\"saveOptions\":{f}", .{std.json.fmt(value, .{})});
    try writer.writeAll("}");
}

pub fn saveFileType(allocator: Allocator, io: Io, options: Options, name: []const u8, document: Document) ![]u8 {
    const preset = if (options.filetype_save_preset) |json| try parseFileTypePreset(allocator, json, options.type_name, name) else null;
    defer if (preset) |parsed| parsed.deinit();
    var request: Io.Writer.Allocating = .init(allocator);
    defer request.deinit();
    try writeFileTypeDocument(allocator, &request.writer, document, options.type_name, name, if (preset) |parsed| parsed.value else null);
    const response = try runHost(allocator, io, options, request.written(), maximum_response_bytes);
    defer allocator.free(response);
    const File = struct { protocolVersion: u32, data: []const u8 };
    const parsed = std.json.parseFromSlice(File, allocator, response, .{}) catch return error.InvalidHostResponse;
    defer parsed.deinit();
    if (parsed.value.protocolVersion != 1) return error.InvalidHostResponse;
    const data = parsed.value.data;
    const size = std.base64.standard.Decoder.calcSizeForSlice(data) catch return error.InvalidHostResponse;
    if (size == 0 or size > max_filetype_bytes) return error.InvalidHostResponse;
    const bytes = try allocator.alloc(u8, size);
    errdefer allocator.free(bytes);
    std.base64.standard.Decoder.decode(bytes, data) catch return error.InvalidHostResponse;
    return bytes;
}

fn runHost(allocator: Allocator, io: Io, options: Options, request: []const u8, response_limit: usize) ![]u8 {
    if (options.dotnet.len == 0 or options.host.len == 0 or options.plugin.len == 0 or options.paint_net_directory.len == 0) return error.InvalidHostPath;
    const argv = [_][]const u8{ options.dotnet, options.host, options.paint_net_directory, options.plugin };
    var child = try std.process.spawn(io, .{
        .argv = &argv,
        .environ_map = options.environment,
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
        .create_no_window = true,
    });
    defer child.kill(io);
    const Completion = union(enum) { response: anyerror![]u8, timeout: Io.Cancelable!void };
    var completions_buffer: [2]Completion = undefined;
    var completions: Io.Select(Completion) = .init(io, &completions_buffer);
    defer while (completions.cancel()) |completion| {
        switch (completion) {
            .response => |response| if (response) |bytes| {
                allocator.free(bytes);
            } else |_| {},
            .timeout => {},
        }
    };
    const deadline = options.timeout.toDeadline(io);
    try completions.concurrent(.response, exchange, .{ allocator, io, &child, request, response_limit, deadline });
    if (options.timeout != .none) try completions.concurrent(.timeout, Io.Timeout.sleep, .{ deadline, io });
    switch (try completions.await()) {
        .timeout => |result| {
            try result;
            return error.HostTimedOut;
        },
        .response => |result| {
            return result;
        },
    }
}

fn writeRequest(io: Io, file: Io.File, request: []const u8) !void {
    defer file.close(io);
    try file.writeStreamingAll(io, request);
}

fn exchange(allocator: Allocator, io: Io, child: *std.process.Child, request: []const u8, response_limit: usize, deadline: Io.Timeout) ![]u8 {
    // Write the request from a separate task: a host that never reads its input
    // must not block the caller, and the write fails cleanly once the child is
    // killed on timeout.
    var writing = try io.concurrent(writeRequest, .{ io, child.stdin.?, request });
    child.stdin = null;

    var streams_buffer: Io.File.MultiReader.Buffer(2) = undefined;
    var streams: Io.File.MultiReader = undefined;
    streams.init(allocator, io, streams_buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer streams.deinit();
    errdefer _ = writing.cancel(io) catch {};
    errdefer child.kill(io);
    const stdout_reader = streams.reader(0);
    while (true) {
        streams.fill(1, deadline) catch |err| switch (err) {
            error.Timeout => return error.HostTimedOut,
            error.EndOfStream => break,
            else => return err,
        };
        if (stdout_reader.buffered().len > response_limit or streams.reader(1).buffered().len > 64 * 1024) return error.ResponseTooLarge;
    }
    try streams.checkAnyError();
    const stdout = try streams.toOwnedSlice(0);
    errdefer allocator.free(stdout);
    // Both pipes reached EOF, so the request write can only fail with a broken
    // pipe (the host exited early), which is already reported by the exit code.
    writing.await(io) catch {};
    const term = try child.wait(io);
    if (!term.success()) return error.HostFailed;
    if (stdout.len == 0) return error.InvalidHostResponse;
    return stdout;
}

test "request encoding quotes type names and round-trips pixels" {
    var surface = try Surface.init(std.testing.allocator, 2, 1);
    defer surface.deinit();
    try surface.set(0, 0, .{ .red = 1, .green = 2, .blue = 3, .alpha = 4 });
    try surface.set(1, 0, .{ .red = 5, .green = 6, .blue = 7, .alpha = 8 });
    const rgba = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
    const json = try encodeRequest(std.testing.allocator, "Sample.Effect\"x", surface, &rgba, .{ .x = 0, .y = 0, .width = 2, .height = 1 }, &.{.{ .name = "Amount", .value = .{ .float = 0.25 } }});
    defer std.testing.allocator.free(json);
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, json, .{});
    defer parsed.deinit();
    const request = parsed.value.object;
    try std.testing.expectEqualStrings("Sample.Effect\"x", request.get("typeName").?.string);
    try std.testing.expectEqual(@as(i64, 2), request.get("width").?.integer);
    try std.testing.expectEqual(@as(i64, 0), request.get("roi").?.object.get("x").?.integer);
    try std.testing.expectEqual(@as(f64, 0.25), request.get("properties").?.object.get("Amount").?.float);
    const flipped = [_]u8{ 5, 6, 7, 8, 1, 2, 3, 4 };
    var response_buffer: [64]u8 = undefined;
    const encoded = std.base64.standard.Encoder.encode(&response_buffer, &flipped);
    const response = try std.fmt.allocPrint(std.testing.allocator, "{{\"protocolVersion\":1,\"width\":2,\"height\":1,\"pixels\":\"{s}\"}}", .{encoded});
    defer std.testing.allocator.free(response);
    var decoded = try decodeResponse(std.testing.allocator, 2, 1, response);
    defer decoded.deinit();
    try std.testing.expect(decoded.get(0, 0).eql(.{ .red = 5, .green = 6, .blue = 7, .alpha = 8 }));
    try std.testing.expect(decoded.get(1, 0).eql(.{ .red = 1, .green = 2, .blue = 3, .alpha = 4 }));
}

test "typed properties forward booleans, enum member names and integers" {
    var surface = try Surface.init(std.testing.allocator, 1, 1);
    defer surface.deinit();
    const rgba = [_]u8{ 1, 2, 3, 4 };
    const properties = [_]PropertyValue{
        .{ .name = "Enabled", .value = .{ .bool = true } },
        .{ .name = "Mode", .value = .{ .string = "Screen" } },
        .{ .name = "Steps", .value = .{ .integer = 3 } },
        .{ .name = "Label", .value = .{ .string = "" } },
    };
    const json = try encodeRequest(std.testing.allocator, "Sample.Effect", surface, &rgba, .{ .x = 0, .y = 0, .width = 1, .height = 1 }, &properties);
    defer std.testing.allocator.free(json);
    var parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, json, .{});
    defer parsed.deinit();
    const encoded = parsed.value.object.get("properties").?.object;
    try std.testing.expectEqual(true, encoded.get("Enabled").?.bool);
    try std.testing.expectEqualStrings("Screen", encoded.get("Mode").?.string);
    try std.testing.expectEqualStrings("", encoded.get("Label").?.string);
    try std.testing.expectEqual(@as(i64, 3), encoded.get("Steps").?.integer);
}

test "invalid property values are rejected before a host starts" {
    var surface = try Surface.init(std.testing.allocator, 1, 1);
    defer surface.deinit();
    const options: Options = .{ .dotnet = "missing-dotnet", .host = "missing-host", .paint_net_directory = "unused", .plugin = "unused", .type_name = "Fixture" };
    const invalid_values = [_]std.json.Value{
        .null,
        .{ .float = std.math.nan(f64) },
        .{ .array = .init(std.testing.allocator) },
        .{ .number_string = "0x10" },
    };
    for (invalid_values) |value| {
        var invalid = options;
        invalid.properties = &.{.{ .name = "Amount", .value = value }};
        try std.testing.expectError(error.InvalidProperties, render(std.testing.allocator, std.testing.io, invalid, surface));
    }
}

test "host responses with wrong version, size or pixel length are rejected" {
    var pixels_buffer: [8]u8 = undefined;
    const pixels = std.base64.standard.Encoder.encode(&pixels_buffer, &[_]u8{ 1, 2, 3, 4 });
    const cases = [_]struct { json: []const u8, width: u32 }{
        .{ .json = "{\"protocolVersion\":2,\"width\":1,\"height\":1,\"pixels\":\"" ++ "AQIDBA==" ++ "\"}", .width = 1 },
        .{ .json = "{\"protocolVersion\":1,\"width\":2,\"height\":1,\"pixels\":\"" ++ "AQIDBA==" ++ "\"}", .width = 1 },
        .{ .json = "{\"protocolVersion\":1,\"width\":1,\"height\":1,\"pixels\":\"AAAA\"}", .width = 1 },
        .{ .json = "not json", .width = 1 },
    };
    try std.testing.expectEqualStrings("AQIDBA==", pixels);
    for (cases) |case| try std.testing.expectError(error.InvalidHostResponse, decodeResponse(std.testing.allocator, case.width, 1, case.json));
}

test "process client validates success and rejects failed or malformed hosts" {
    var source = try Surface.init(std.testing.allocator, 2, 1);
    defer source.deinit();
    try source.set(0, 0, .{ .red = 12, .green = 34, .blue = 56, .alpha = 128 });
    const options: Options = .{ .dotnet = "node", .host = "tests/pdn-fixture.mjs", .paint_net_directory = "unused", .plugin = "echo", .type_name = "Fixture" };
    var result = render(std.testing.allocator, std.testing.io, options, source) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer result.deinit();
    try std.testing.expect(source.get(0, 0).eql(result.get(0, 0)));
    try std.testing.expect(source.get(1, 0).eql(result.get(1, 0)));
    for ([_][]const u8{ "failure", "malformed", "oversized" }, [_]anyerror{ error.HostFailed, error.InvalidHostResponse, error.ResponseTooLarge }) |mode, expected| {
        var failure_options = options;
        failure_options.plugin = mode;
        try std.testing.expectError(expected, render(std.testing.allocator, std.testing.io, failure_options, source));
    }
}

test "process client sends selection ROI and clips output through feathered selection" {
    var source = try Surface.init(std.testing.allocator, 5, 1);
    defer source.deinit();
    try source.set(0, 0, .{ .red = 20, .green = 40, .blue = 60, .alpha = 255 });
    try source.set(1, 0, .{ .red = 80, .green = 100, .blue = 120, .alpha = 255 });
    try source.set(2, 0, .{ .red = 40, .alpha = 170 });
    try source.set(3, 0, .{ .green = 100, .alpha = 64 });
    try source.set(4, 0, .{ .blue = 150, .alpha = 255 });
    var selection = try Selection.init(std.testing.allocator, 5, 1);
    defer selection.deinit();
    try selection.mask.set(0, 0, .{ .alpha = 255 });
    try selection.mask.set(1, 0, .{ .alpha = 128 });
    try selection.mask.set(3, 0, .{ .alpha = 255 });
    const options: Options = .{
        .dotnet = "node",
        .host = "tests/pdn-fixture.mjs",
        .paint_net_directory = "unused",
        .plugin = "invert-selection",
        .type_name = "Fixture",
        .selection = &selection,
    };
    var result = try render(std.testing.allocator, std.testing.io, options, source);
    defer result.deinit();
    try std.testing.expect(result.get(0, 0).eql(.{ .red = 235, .green = 215, .blue = 195, .alpha = 255 }));
    try std.testing.expect(result.get(1, 0).eql(.{ .red = 128, .green = 128, .blue = 128, .alpha = 255 }));
    try std.testing.expect(result.get(2, 0).eql(source.get(2, 0)));
    try std.testing.expect(result.get(3, 0).eql(.{ .red = 255, .green = 155, .blue = 255, .alpha = 64 }));
    try std.testing.expect(result.get(4, 0).eql(source.get(4, 0)));
}

test "selection ROI is the selection bounds and an empty selection skips the host" {
    var source = try Surface.init(std.testing.allocator, 4, 3);
    defer source.deinit();
    var selection = try Selection.init(std.testing.allocator, 4, 3);
    defer selection.deinit();
    try selection.mask.set(1, 1, .{ .alpha = 200 });
    try selection.mask.set(2, 2, .{ .alpha = 90 });
    try std.testing.expectEqual(Roi{ .x = 1, .y = 1, .width = 2, .height = 2 }, roiFor(&selection, source));
    try std.testing.expectEqual(Roi{ .x = 0, .y = 0, .width = 4, .height = 3 }, roiFor(null, source));
    // An empty selection returns the source unchanged without spawning the host:
    // the host path here does not exist, so a spawn attempt would fail.
    var empty = try Selection.init(std.testing.allocator, 4, 3);
    defer empty.deinit();
    const options: Options = .{ .dotnet = "missing-dotnet", .host = "missing-host", .paint_net_directory = "unused", .plugin = "unused", .type_name = "Fixture", .selection = &empty };
    var result = try render(std.testing.allocator, std.testing.io, options, source);
    defer result.deinit();
    try std.testing.expect(result.get(1, 1).eql(source.get(1, 1)));
}

test "describe returns validated property metadata and rejects mismatched responses" {
    const options: Options = .{ .dotnet = "node", .host = "tests/pdn-fixture.mjs", .paint_net_directory = "unused", .plugin = "describe", .type_name = "Fixture" };
    const response = describe(std.testing.allocator, std.testing.io, options) catch |err| switch (err) {
        error.FileNotFound => return error.SkipZigTest,
        else => return err,
    };
    defer std.testing.allocator.free(response);
    var parsed = try std.json.parseFromSlice(JsonDescription, std.testing.allocator, response, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings("Fixture", parsed.value.typeName);
    try std.testing.expectEqual(@as(usize, 1), parsed.value.properties.len);
    try std.testing.expectEqualStrings("Amount1", parsed.value.properties[0].name);
    try std.testing.expectEqualStrings("number", parsed.value.properties[0].kind);
    try std.testing.expectEqualStrings("2", parsed.value.properties[0].defaultValue);
    for ([_][:0]const u8{ "describe-bad-type", "describe-bad-kind" }) |mode| {
        var invalid = options;
        invalid.plugin = mode;
        try std.testing.expectError(error.InvalidHostResponse, describe(std.testing.allocator, std.testing.io, invalid));
    }
}

test "process deadline covers blocked input and closed output before exit" {
    var source = try Surface.init(std.testing.allocator, 256, 256);
    defer source.deinit();
    for ([_][]const u8{ "no-input", "closed-output" }) |mode| {
        const options: Options = .{
            .dotnet = "node",
            .host = "tests/pdn-fixture.mjs",
            .paint_net_directory = "unused",
            .plugin = mode,
            .type_name = "Fixture",
            .timeout = .{ .duration = .{ .clock = .awake, .raw = .{ .nanoseconds = 500 * std.time.ns_per_ms } } },
        };
        const started = Io.Clock.awake.now(std.testing.io);
        const result = render(std.testing.allocator, std.testing.io, options, source);
        if (result) |surface| {
            var unexpected = surface;
            unexpected.deinit();
            return error.ExpectedTimeout;
        } else |err| {
            if (err == error.FileNotFound) return error.SkipZigTest;
            try std.testing.expectEqual(error.HostTimedOut, err);
        }
        try std.testing.expect(started.untilNow(std.testing.io, .awake).nanoseconds < 5 * std.time.ns_per_s);
    }
}
