const std = @import("std");
const Catalog = @import("localization.zig");
const ui = @import("ui.zig");
const input = @import("input.zig");
const xinput = @import("xinput.zig");
const Display = opaque {};
const Visual = opaque {};
const Image = opaque {};
const GC = *opaque {};
const FontSet = *opaque {};
const Window = c_ulong;
const Event = extern union {
    kind: c_int,
    cookie: xinput.Cookie,
    request: extern struct { kind: c_int, serial: c_ulong, send: c_int, display: *Display, owner: Window, requestor: Window, selection: c_ulong, target: c_ulong, property: c_ulong, time: c_ulong },
    property: extern struct { kind: c_int, serial: c_ulong, send: c_int, display: *Display, window: Window, atom: c_ulong, time: c_ulong, state: c_int },
    selection: extern struct { kind: c_int, serial: c_ulong, send: c_int, display: *Display, requestor: Window, selection: c_ulong, target: c_ulong, property: c_ulong, time: c_ulong },
    pad: [24]c_long,
    input: extern struct { kind: c_int, serial: c_ulong, send: c_int, display: *Display, window: Window, root: Window, subwindow: Window, time: c_ulong, x: c_int, y: c_int, root_x: c_int, root_y: c_int, state: c_uint, button: c_uint, same_screen: c_int },
    configure: extern struct { kind: c_int, serial: c_ulong, send: c_int, display: *Display, event: Window, window: Window, x: c_int, y: c_int, width: c_int, height: c_int, border: c_int, above: Window, override: c_int },
    client: extern struct { kind: c_int, serial: c_ulong, send: c_int, display: *Display, window: Window, message_type: c_ulong, format: c_int, data: [5]c_long },
};
const Rectangle = extern struct { x: c_short, y: c_short, width: c_ushort, height: c_ushort };
const FontSetExtents = extern struct { ink: Rectangle, logical: Rectangle };
const SizeHints = extern struct {
    flags: c_long,
    x: c_int = 0,
    y: c_int = 0,
    width: c_int = 0,
    height: c_int = 0,
    min_width: c_int,
    min_height: c_int,
    max_width: c_int = 0,
    max_height: c_int = 0,
    width_inc: c_int = 0,
    height_inc: c_int = 0,
    aspects: [4]c_int = @splat(0),
    base_width: c_int = 0,
    base_height: c_int = 0,
    win_gravity: c_int = 0,
};

const X11 = struct {
    library: std.DynLib,
    XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?*Display,
    XCloseDisplay: *const fn (*Display) callconv(.c) c_int,
    XDefaultScreen: *const fn (*Display) callconv(.c) c_int,
    XRootWindow: *const fn (*Display, c_int) callconv(.c) Window,
    XDefaultVisual: *const fn (*Display, c_int) callconv(.c) *Visual,
    XDefaultDepth: *const fn (*Display, c_int) callconv(.c) c_int,
    XCreateSimpleWindow: *const fn (*Display, Window, c_int, c_int, c_uint, c_uint, c_uint, c_ulong, c_ulong) callconv(.c) Window,
    XDestroyWindow: *const fn (*Display, Window) callconv(.c) c_int,
    XStoreName: *const fn (*Display, Window, [*:0]const u8) callconv(.c) c_int,
    XChangeProperty: *const fn (*Display, Window, c_ulong, c_ulong, c_int, c_int, [*]const u8, c_int) callconv(.c) c_int,
    XSelectInput: *const fn (*Display, Window, c_long) callconv(.c) c_int,
    XMapWindow: *const fn (*Display, Window) callconv(.c) c_int,
    XCreateGC: *const fn (*Display, Window, c_ulong, ?*anyopaque) callconv(.c) GC,
    XFreeGC: *const fn (*Display, GC) callconv(.c) c_int,
    XSetForeground: *const fn (*Display, GC, c_ulong) callconv(.c) c_int,
    XSetGraphicsExposures: *const fn (*Display, GC, c_int) callconv(.c) c_int,
    XFillRectangle: *const fn (*Display, Window, GC, c_int, c_int, c_uint, c_uint) callconv(.c) c_int,
    XDrawLine: *const fn (*Display, Window, GC, c_int, c_int, c_int, c_int) callconv(.c) c_int,
    XDrawArc: *const fn (*Display, Window, GC, c_int, c_int, c_uint, c_uint, c_int, c_int) callconv(.c) c_int,
    XDrawString: *const fn (*Display, Window, GC, c_int, c_int, [*]const u8, c_int) callconv(.c) c_int,
    XCreatePixmap: *const fn (*Display, Window, c_uint, c_uint, c_uint) callconv(.c) Window,
    XFreePixmap: *const fn (*Display, Window) callconv(.c) c_int,
    XCopyArea: *const fn (*Display, Window, Window, GC, c_int, c_int, c_uint, c_uint, c_int, c_int) callconv(.c) c_int,
    XCreateFontSet: *const fn (*Display, [*:0]const u8, *?[*][*:0]u8, *c_int, *?[*:0]u8) callconv(.c) ?FontSet,
    XExtentsOfFontSet: *const fn (FontSet) callconv(.c) *const FontSetExtents,
    XFreeStringList: *const fn ([*][*:0]u8) callconv(.c) void,
    XFreeFontSet: *const fn (*Display, FontSet) callconv(.c) void,
    Xutf8DrawString: *const fn (*Display, Window, FontSet, GC, c_int, c_int, [*]const u8, c_int) callconv(.c) void,
    Xutf8TextEscapement: *const fn (FontSet, [*]const u8, c_int) callconv(.c) c_int,
    XSetClipRectangles: *const fn (*Display, GC, c_int, c_int, [*]const Rectangle, c_int, c_int) callconv(.c) c_int,
    XSetClipMask: *const fn (*Display, GC, c_ulong) callconv(.c) c_int,
    XCreateImage: *const fn (*Display, *Visual, c_uint, c_int, c_int, ?[*]u8, c_uint, c_uint, c_int, c_int) callconv(.c) ?*Image,
    XGetImage: *const fn (*Display, Window, c_int, c_int, c_uint, c_uint, c_ulong, c_int) callconv(.c) ?*Image,
    XGetPixel: *const fn (*Image, c_int, c_int) callconv(.c) c_ulong,
    XPutPixel: *const fn (*Image, c_int, c_int, c_ulong) callconv(.c) c_int,
    XPutImage: *const fn (*Display, Window, GC, *Image, c_int, c_int, c_int, c_int, c_uint, c_uint) callconv(.c) c_int,
    XDestroyImage: *const fn (*Image) callconv(.c) c_int,
    XNextEvent: *const fn (*Display, *Event) callconv(.c) c_int,
    XPending: *const fn (*Display) callconv(.c) c_int,
    XConnectionNumber: *const fn (*Display) callconv(.c) c_int,
    XLookupString: *const fn (*anyopaque, [*]u8, c_int, *c_ulong, ?*anyopaque) callconv(.c) c_int,
    XInternAtom: *const fn (*Display, [*:0]const u8, c_int) callconv(.c) c_ulong,
    XConvertSelection: *const fn (*Display, c_ulong, c_ulong, c_ulong, Window, c_ulong) callconv(.c) c_int,
    XSetSelectionOwner: *const fn (*Display, c_ulong, Window, c_ulong) callconv(.c) c_int,
    XGetSelectionOwner: *const fn (*Display, c_ulong) callconv(.c) Window,
    XSendEvent: *const fn (*Display, Window, c_int, c_long, *Event) callconv(.c) c_int,
    XMaxRequestSize: *const fn (*Display) callconv(.c) c_long,
    XGetWindowProperty: *const fn (*Display, Window, c_ulong, c_long, c_long, c_int, c_ulong, *c_ulong, *c_int, *c_ulong, *c_ulong, *?[*]u8) callconv(.c) c_int,
    XDeleteProperty: *const fn (*Display, Window, c_ulong) callconv(.c) c_int,
    XFree: *const fn (*anyopaque) callconv(.c) c_int,
    XSetWMProtocols: *const fn (*Display, Window, [*]c_ulong, c_int) callconv(.c) c_int,
    XSetWMNormalHints: *const fn (*Display, Window, *const SizeHints) callconv(.c) void,
    XSync: *const fn (*Display, c_int) callconv(.c) c_int,

    fn open() !X11 {
        var result: X11 = undefined;
        result.library = try std.DynLib.open("libX11.so.6");
        errdefer result.library.close();
        result.XOpenDisplay = result.library.lookup(@TypeOf(result.XOpenDisplay), "XOpenDisplay\x00") orelse return error.MissingX11Symbol;
        result.XCloseDisplay = result.library.lookup(@TypeOf(result.XCloseDisplay), "XCloseDisplay\x00") orelse return error.MissingX11Symbol;
        result.XDefaultScreen = result.library.lookup(@TypeOf(result.XDefaultScreen), "XDefaultScreen\x00") orelse return error.MissingX11Symbol;
        result.XRootWindow = result.library.lookup(@TypeOf(result.XRootWindow), "XRootWindow\x00") orelse return error.MissingX11Symbol;
        result.XDefaultVisual = result.library.lookup(@TypeOf(result.XDefaultVisual), "XDefaultVisual\x00") orelse return error.MissingX11Symbol;
        result.XDefaultDepth = result.library.lookup(@TypeOf(result.XDefaultDepth), "XDefaultDepth\x00") orelse return error.MissingX11Symbol;
        result.XCreateSimpleWindow = result.library.lookup(@TypeOf(result.XCreateSimpleWindow), "XCreateSimpleWindow\x00") orelse return error.MissingX11Symbol;
        result.XDestroyWindow = result.library.lookup(@TypeOf(result.XDestroyWindow), "XDestroyWindow\x00") orelse return error.MissingX11Symbol;
        result.XStoreName = result.library.lookup(@TypeOf(result.XStoreName), "XStoreName\x00") orelse return error.MissingX11Symbol;
        result.XChangeProperty = result.library.lookup(@TypeOf(result.XChangeProperty), "XChangeProperty\x00") orelse return error.MissingX11Symbol;
        result.XSelectInput = result.library.lookup(@TypeOf(result.XSelectInput), "XSelectInput\x00") orelse return error.MissingX11Symbol;
        result.XMapWindow = result.library.lookup(@TypeOf(result.XMapWindow), "XMapWindow\x00") orelse return error.MissingX11Symbol;
        result.XCreateGC = result.library.lookup(@TypeOf(result.XCreateGC), "XCreateGC\x00") orelse return error.MissingX11Symbol;
        result.XFreeGC = result.library.lookup(@TypeOf(result.XFreeGC), "XFreeGC\x00") orelse return error.MissingX11Symbol;
        result.XSetForeground = result.library.lookup(@TypeOf(result.XSetForeground), "XSetForeground\x00") orelse return error.MissingX11Symbol;
        result.XSetGraphicsExposures = result.library.lookup(@TypeOf(result.XSetGraphicsExposures), "XSetGraphicsExposures\x00") orelse return error.MissingX11Symbol;
        result.XFillRectangle = result.library.lookup(@TypeOf(result.XFillRectangle), "XFillRectangle\x00") orelse return error.MissingX11Symbol;
        result.XDrawLine = result.library.lookup(@TypeOf(result.XDrawLine), "XDrawLine\x00") orelse return error.MissingX11Symbol;
        result.XDrawArc = result.library.lookup(@TypeOf(result.XDrawArc), "XDrawArc\x00") orelse return error.MissingX11Symbol;
        result.XDrawString = result.library.lookup(@TypeOf(result.XDrawString), "XDrawString\x00") orelse return error.MissingX11Symbol;
        result.XCreatePixmap = result.library.lookup(@TypeOf(result.XCreatePixmap), "XCreatePixmap\x00") orelse return error.MissingX11Symbol;
        result.XFreePixmap = result.library.lookup(@TypeOf(result.XFreePixmap), "XFreePixmap\x00") orelse return error.MissingX11Symbol;
        result.XCopyArea = result.library.lookup(@TypeOf(result.XCopyArea), "XCopyArea\x00") orelse return error.MissingX11Symbol;
        result.XCreateFontSet = result.library.lookup(@TypeOf(result.XCreateFontSet), "XCreateFontSet\x00") orelse return error.MissingX11Symbol;
        result.XExtentsOfFontSet = result.library.lookup(@TypeOf(result.XExtentsOfFontSet), "XExtentsOfFontSet\x00") orelse return error.MissingX11Symbol;
        result.XFreeStringList = result.library.lookup(@TypeOf(result.XFreeStringList), "XFreeStringList\x00") orelse return error.MissingX11Symbol;
        result.XFreeFontSet = result.library.lookup(@TypeOf(result.XFreeFontSet), "XFreeFontSet\x00") orelse return error.MissingX11Symbol;
        result.Xutf8DrawString = result.library.lookup(@TypeOf(result.Xutf8DrawString), "Xutf8DrawString\x00") orelse return error.MissingX11Symbol;
        result.Xutf8TextEscapement = result.library.lookup(@TypeOf(result.Xutf8TextEscapement), "Xutf8TextEscapement\x00") orelse return error.MissingX11Symbol;
        result.XSetClipRectangles = result.library.lookup(@TypeOf(result.XSetClipRectangles), "XSetClipRectangles\x00") orelse return error.MissingX11Symbol;
        result.XSetClipMask = result.library.lookup(@TypeOf(result.XSetClipMask), "XSetClipMask\x00") orelse return error.MissingX11Symbol;
        result.XCreateImage = result.library.lookup(@TypeOf(result.XCreateImage), "XCreateImage\x00") orelse return error.MissingX11Symbol;
        result.XGetImage = result.library.lookup(@TypeOf(result.XGetImage), "XGetImage\x00") orelse return error.MissingX11Symbol;
        result.XGetPixel = result.library.lookup(@TypeOf(result.XGetPixel), "XGetPixel\x00") orelse return error.MissingX11Symbol;
        result.XPutPixel = result.library.lookup(@TypeOf(result.XPutPixel), "XPutPixel\x00") orelse return error.MissingX11Symbol;
        result.XPutImage = result.library.lookup(@TypeOf(result.XPutImage), "XPutImage\x00") orelse return error.MissingX11Symbol;
        result.XDestroyImage = result.library.lookup(@TypeOf(result.XDestroyImage), "XDestroyImage\x00") orelse return error.MissingX11Symbol;
        result.XNextEvent = result.library.lookup(@TypeOf(result.XNextEvent), "XNextEvent\x00") orelse return error.MissingX11Symbol;
        result.XPending = result.library.lookup(@TypeOf(result.XPending), "XPending\x00") orelse return error.MissingX11Symbol;
        result.XConnectionNumber = result.library.lookup(@TypeOf(result.XConnectionNumber), "XConnectionNumber\x00") orelse return error.MissingX11Symbol;
        result.XLookupString = result.library.lookup(@TypeOf(result.XLookupString), "XLookupString\x00") orelse return error.MissingX11Symbol;
        result.XInternAtom = result.library.lookup(@TypeOf(result.XInternAtom), "XInternAtom\x00") orelse return error.MissingX11Symbol;
        inline for (.{ "XConvertSelection", "XGetWindowProperty", "XDeleteProperty", "XFree", "XSetSelectionOwner", "XGetSelectionOwner", "XSendEvent", "XMaxRequestSize" }) |name| {
            @field(result, name) = result.library.lookup(@TypeOf(@field(result, name)), name ++ "\x00") orelse return error.MissingX11Symbol;
        }
        result.XSetWMProtocols = result.library.lookup(@TypeOf(result.XSetWMProtocols), "XSetWMProtocols\x00") orelse return error.MissingX11Symbol;
        result.XSetWMNormalHints = result.library.lookup(@TypeOf(result.XSetWMNormalHints), "XSetWMNormalHints\x00") orelse return error.MissingX11Symbol;
        result.XSync = result.library.lookup(@TypeOf(result.XSync), "XSync\x00") orelse return error.MissingX11Symbol;
        return result;
    }
};

const ImageClipboard = struct {
    const allocator = std.heap.page_allocator;
    const limit = 256 * 1024 * 1024;
    const property_change = 1 << 22;
    api: *const X11,
    display: *Display,
    window: Window,
    selection: c_ulong,
    png: c_ulong,
    targets: c_ulong,
    incr: c_ulong,
    property: c_ulong,
    chunk: usize,
    owned: []u8 = &.{},
    outgoing: ?struct { window: Window, property: c_ulong, offset: usize = 0 } = null,
    incoming: std.ArrayList(u8) = .empty,
    pending: ?usize = null,
    incremental: bool = false,

    fn init(api: *const X11, display: *Display, window: Window, selection: c_ulong) ImageClipboard {
        return .{
            .api = api,
            .display = display,
            .window = window,
            .selection = selection,
            .png = api.XInternAtom(display, "image/png", 0),
            .targets = api.XInternAtom(display, "TARGETS", 0),
            .incr = api.XInternAtom(display, "INCR", 0),
            .property = api.XInternAtom(display, "PAINTZ_IMAGE", 0),
            .chunk = @intCast((api.XMaxRequestSize(display) - 32) * 4),
        };
    }

    fn clear(self: *ImageClipboard) void {
        self.outgoing = null;
        allocator.free(self.owned);
        self.owned = &.{};
    }

    fn copy(self: *ImageClipboard, bytes: []const u8, time: c_ulong) bool {
        if (bytes.len > limit) return false;
        const snapshot = allocator.dupe(u8, bytes) catch return false;
        _ = self.api.XSetSelectionOwner(self.display, self.selection, self.window, time);
        if (self.api.XGetSelectionOwner(self.display, self.selection) != self.window) {
            allocator.free(snapshot);
            return false;
        }
        self.clear();
        self.owned = snapshot;
        return true;
    }

    fn respond(self: *ImageClipboard, event: Event) void {
        const request = event.request;
        const target = request.target;
        const recipient = request.requestor;
        const property = if (request.property == 0) target else request.property;
        var reply: Event = .{ .selection = .{ .kind = 31, .serial = 0, .send = 1, .display = self.display, .requestor = recipient, .selection = request.selection, .target = target, .property = 0, .time = request.time } };
        defer _ = self.api.XSendEvent(self.display, recipient, 0, 0, &reply);
        if (request.selection != self.selection or self.owned.len == 0) return;
        if (target == self.targets) {
            const supported = [_]c_ulong{ self.targets, self.png };
            _ = self.api.XChangeProperty(self.display, recipient, property, 4, 32, 0, @ptrCast(&supported), supported.len);
        } else if (target == self.png) {
            if (self.owned.len <= self.chunk) {
                _ = self.api.XChangeProperty(self.display, recipient, property, target, 8, 0, self.owned.ptr, @intCast(self.owned.len));
            } else {
                const size: c_ulong = self.owned.len;
                self.outgoing = .{ .window = recipient, .property = property };
                if (recipient != self.window) _ = self.api.XSelectInput(self.display, recipient, property_change);
                _ = self.api.XChangeProperty(self.display, recipient, property, self.incr, 32, 0, @ptrCast(&size), 1);
            }
        } else return;
        reply.selection.property = property;
    }

    fn sendChunk(self: *ImageClipboard, event: Event) void {
        const transfer = if (self.outgoing) |*value| value else return;
        if (event.property.window != transfer.window or event.property.atom != transfer.property) return;
        const count = @min(self.chunk, self.owned.len - transfer.offset);
        _ = self.api.XChangeProperty(self.display, transfer.window, transfer.property, self.png, 8, 0, self.owned.ptr + transfer.offset, @intCast(count));
        transfer.offset += count;
        if (count == 0) {
            if (transfer.window != self.window) _ = self.api.XSelectInput(self.display, transfer.window, 0);
            self.outgoing = null;
        }
    }

    fn requestPaste(self: *ImageClipboard, generation: usize, time: c_ulong) void {
        self.pending = generation;
        self.incremental = false;
        self.incoming.clearAndFree(allocator);
        _ = self.api.XConvertSelection(self.display, self.selection, self.png, self.property, self.window, time);
    }

    fn receive(self: *ImageClipboard, app: anytype, property: c_ulong) bool {
        const generation = self.pending orelse return false;
        var actual: c_ulong = 0;
        var format: c_int = 0;
        var size: c_ulong = 0;
        var left: c_ulong = 0;
        var data: ?[*]u8 = null;
        var finished = true;
        defer if (finished) {
            self.pending = null;
            self.incremental = false;
            self.incoming.clearAndFree(allocator);
        };
        if (property != self.property or self.api.XGetWindowProperty(self.display, self.window, property, 0, limit / 4, 1, 0, &actual, &format, &size, &left, &data) != 0) return false;
        defer if (data) |ptr| {
            _ = self.api.XFree(ptr);
        };
        if (left != 0 or size > limit - self.incoming.items.len) {
            _ = self.api.XDeleteProperty(self.display, self.window, property);
            return false;
        }
        if (!self.incremental and actual == self.incr and format == 32) {
            self.incremental = true;
            finished = false;
            return true;
        }
        if (actual != self.png or format != 8) return false;
        const bytes = if (data) |ptr| ptr[0..size] else &.{};
        if (self.incremental and size != 0) {
            self.incoming.appendSlice(allocator, bytes) catch return false;
            finished = false;
            return true;
        }
        return generation == app.paste_generation and app.pasteImage(if (self.incremental) self.incoming.items else bytes);
    }
};

fn checkImageClipboard(owner: *ImageClipboard, root: Window) !void {
    const api = owner.api;
    const display = api.XOpenDisplay(null) orelse return error.NoX11Display;
    defer _ = api.XCloseDisplay(display);
    const window = api.XCreateSimpleWindow(display, root, 0, 0, 1, 1, 0, 0, 0);
    if (window == 0) return error.CreateWindowFailed;
    defer _ = api.XDestroyWindow(display, window);
    _ = api.XSelectInput(display, window, ImageClipboard.property_change);
    var receiver = ImageClipboard.init(api, display, window, owner.selection);
    defer receiver.incoming.deinit(ImageClipboard.allocator);

    const core = @import("paintz");
    const allocator = ImageClipboard.allocator;
    var surface = try core.Surface.init(allocator, 4, 3);
    defer surface.deinit();
    try surface.set(2, 1, core.Color.rgba(17, 91, 201, 105));
    const png = try core.codec.encodePng(allocator, surface);
    defer allocator.free(png);
    if (!owner.copy(png, 0)) return error.ClipboardOwnershipFailed;

    const Probe = struct {
        paste_generation: usize = 1,
        expected: []const u8,
        received: bool = false,

        pub fn pasteImage(self: *@This(), bytes: []const u8) bool {
            self.received = std.mem.eql(u8, self.expected, bytes);
            return self.received;
        }
    };

    for ([_]usize{ owner.chunk, 16 }, [_]bool{ false, true }) |chunk, incremental| {
        owner.chunk = chunk;
        var probe: Probe = .{ .expected = png };
        var saw_incremental = false;
        receiver.requestPaste(probe.paste_generation, 0);
        for (0..128) |_| {
            _ = api.XSync(display, 0);
            _ = api.XSync(owner.display, 0);
            while (api.XPending(owner.display) != 0) {
                var event: Event = undefined;
                _ = api.XNextEvent(owner.display, &event);
                if (event.kind == 30) owner.respond(event);
                if (event.kind == 28 and event.property.state == 1) owner.sendChunk(event);
            }
            _ = api.XSync(owner.display, 0);
            while (api.XPending(display) != 0) {
                var event: Event = undefined;
                _ = api.XNextEvent(display, &event);
                if (event.kind == 31) {
                    if (!receiver.receive(&probe, event.selection.property)) return error.ClipboardReceiveFailed;
                    saw_incremental = receiver.incremental;
                } else if (event.kind == 28 and receiver.incremental and event.property.state == 0 and event.property.atom == receiver.property) {
                    if (!receiver.receive(&probe, event.property.atom)) return error.ClipboardReceiveFailed;
                }
            }
            if (probe.received) break;
        }
        if (!probe.received or saw_incremental != incremental or owner.outgoing != null) return error.ClipboardRoundTripFailed;
    }
}

const Scaling = struct {
    const Picture = c_ulong;
    const Format = opaque {};
    const Matrix = [3][3]i32;
    format: *Format,
    create: *const fn (*Display, Window, *Format, c_ulong, ?*anyopaque) callconv(.c) Picture,
    release: *const fn (*Display, Picture) callconv(.c) void,
    transform: *const fn (*Display, Picture, *const Matrix) callconv(.c) void,
    filter: *const fn (*Display, Picture, [*:0]const u8, ?[*]i32, c_int) callconv(.c) void,
    composite: *const fn (*Display, c_int, Picture, Picture, Picture, c_int, c_int, c_int, c_int, c_int, c_int, c_uint, c_uint) callconv(.c) void,

    fn load(library: *std.DynLib, display: *Display, visual: *Visual) ?Scaling {
        const version = library.lookup(*const fn (*Display, *c_int, *c_int) callconv(.c) c_int, "XRenderQueryVersion") orelse return null;
        var major: c_int = 0;
        var minor: c_int = 0;
        if (version(display, &major, &minor) == 0 or (major == 0 and minor < 6)) return null;
        const find = library.lookup(*const fn (*Display, *Visual) callconv(.c) ?*Format, "XRenderFindVisualFormat") orelse return null;
        return .{
            .format = find(display, visual) orelse return null,
            .create = library.lookup(@FieldType(Scaling, "create"), "XRenderCreatePicture") orelse return null,
            .release = library.lookup(@FieldType(Scaling, "release"), "XRenderFreePicture") orelse return null,
            .transform = library.lookup(@FieldType(Scaling, "transform"), "XRenderSetPictureTransform") orelse return null,
            .filter = library.lookup(@FieldType(Scaling, "filter"), "XRenderSetPictureFilter") orelse return null,
            .composite = library.lookup(@FieldType(Scaling, "composite"), "XRenderComposite") orelse return null,
        };
    }

    fn present(self: *const Scaling, canvas: Canvas, window: Window) void {
        const display = canvas.display;
        const source = self.create(display, canvas.window, self.format, 0, null);
        defer self.release(display, source);
        const destination = self.create(display, window, self.format, 0, null);
        defer self.release(display, destination);
        const ratio: i32 = @intCast((96 * 65536 + canvas.dpi / 2) / canvas.dpi);
        self.transform(display, source, &.{ .{ ratio, 0, 0 }, .{ 0, ratio, 0 }, .{ 0, 0, 65536 } });
        self.filter(display, source, "bilinear", null, 0);
        self.composite(display, 1, source, 0, destination, 0, 0, 0, 0, 0, 0, @intCast(input.physical(canvas.width, canvas.dpi)), @intCast(input.physical(canvas.height, canvas.dpi)));
    }
};

const Canvas = struct {
    api: *X11,
    display: *Display,
    window: Window,
    gc: GC,
    label_font: ?FontSet,
    screen: c_int,
    width: i32 = 1100,
    height: i32 = 820,
    dpi: u32 = 96,
    scaling: ?*const Scaling = null,

    pub fn logical(self: Canvas, pixel: i32) i32 {
        return input.logical(pixel, self.dpi);
    }

    const Raster = struct {
        api: *X11,
        pixels: *Image,
        region: ui.Rect,

        pub fn get(self: Raster, horizontal: i32, vertical: i32) u32 {
            return @truncate(self.api.XGetPixel(self.pixels, horizontal - self.region.left, vertical - self.region.top));
        }

        pub fn put(self: Raster, horizontal: i32, vertical: i32, rgb: u32) void {
            _ = self.api.XPutPixel(self.pixels, horizontal - self.region.left, vertical - self.region.top, rgb);
        }
    };

    pub fn raster(self: Canvas, bounds: ui.Rect, painter: anytype) void {
        const region = bounds.intersection(.{ .width = self.width, .height = self.height });
        if (region.width <= 0 or region.height <= 0) return;
        const width: c_uint = @intCast(region.width);
        const height: c_uint = @intCast(region.height);
        const pixels = self.api.XGetImage(self.display, self.window, region.left, region.top, width, height, std.math.maxInt(c_ulong), 2) orelse return;
        defer _ = self.api.XDestroyImage(pixels);
        ui.raster(Raster{ .api = self.api, .pixels = pixels, .region = region }, region, painter);
        _ = self.api.XPutImage(self.display, self.window, self.gc, pixels, 0, 0, region.left, region.top, width, height);
    }

    pub fn fill(self: Canvas, left: i32, top: i32, width: i32, height: i32, color: u32) void {
        if (width <= 0 or height <= 0) return;
        _ = self.api.XSetForeground(self.display, self.gc, color);
        _ = self.api.XFillRectangle(self.display, self.window, self.gc, left, top, @intCast(width), @intCast(height));
    }

    pub fn text(self: Canvas, left: i32, baseline: i32, value: []const u8, color: u32) void {
        _ = self.api.XSetForeground(self.display, self.gc, color);
        if (self.label_font) |font| {
            self.api.Xutf8DrawString(self.display, self.window, font, self.gc, left, baseline, value.ptr, @intCast(value.len));
        } else _ = self.api.XDrawString(self.display, self.window, self.gc, left, baseline, value.ptr, @intCast(value.len));
    }

    pub fn textWidth(self: Canvas, value: []const u8) i32 {
        if (self.label_font) |font| return self.api.Xutf8TextEscapement(font, value.ptr, @intCast(value.len));
        return @intCast(8 * value.len);
    }

    pub fn baselineOffset(self: Canvas) i32 {
        const font = self.label_font orelse return 5;
        const bounds = self.api.XExtentsOfFontSet(font).logical;
        return -@as(i32, bounds.y) - @divTrunc(@as(i32, bounds.height), 2);
    }

    pub fn labelText(self: Canvas, value: []const u8, fallback: []const u8) []const u8 {
        return if (self.label_font == null or value.len == 0) fallback else value;
    }

    pub fn line(self: Canvas, start_x: i32, start_y: i32, end_x: i32, end_y: i32, color: u32) void {
        _ = self.api.XSetForeground(self.display, self.gc, color);
        _ = self.api.XDrawLine(self.display, self.window, self.gc, start_x, start_y, end_x, end_y);
    }

    pub fn ellipse(self: Canvas, left: i32, top: i32, width: i32, height: i32, color: u32) void {
        _ = self.api.XSetForeground(self.display, self.gc, color);
        _ = self.api.XDrawArc(self.display, self.window, self.gc, left, top, @intCast(width), @intCast(height), 0, 360 * 64);
    }

    pub fn beginClip(self: Canvas, left: i32, top: i32, width: i32, height: i32) void {
        const rectangle: Rectangle = .{ .x = @intCast(left), .y = @intCast(top), .width = @intCast(@max(0, width)), .height = @intCast(@max(0, height)) };
        _ = self.api.XSetClipRectangles(self.display, self.gc, 0, 0, &.{rectangle}, 1, 0);
    }

    pub fn endClip(self: Canvas) void {
        _ = self.api.XSetClipMask(self.display, self.gc, 0);
    }

    pub fn image(self: Canvas, left: i32, top: i32, width: u32, height: u32, zoom: f64, pixels: []const u32) void {
        const start_x = @max(0, left);
        const start_y = @max(0, top);
        const end_x = @min(self.width, left + @max(1, @as(i32, @intFromFloat(@as(f64, @floatFromInt(width)) * zoom))));
        const end_y = @min(self.height, top + @max(1, @as(i32, @intFromFloat(@as(f64, @floatFromInt(height)) * zoom))));
        if (end_x <= start_x or end_y <= start_y) return;
        const columns: usize = @intCast(end_x - start_x);
        const rows: usize = @intCast(end_y - start_y);
        const memory = std.c.malloc(columns * rows * 4) orelse return;
        const destination: [*]u32 = @ptrCast(@alignCast(memory));
        for (0..rows) |row| for (0..columns) |column| {
            const source_x: usize = @intFromFloat(@as(f64, @floatFromInt(start_x - left + @as(i32, @intCast(column)))) / zoom);
            const source_y: usize = @intFromFloat(@as(f64, @floatFromInt(start_y - top + @as(i32, @intCast(row)))) / zoom);
            destination[row * columns + column] = pixels[@min(source_y, height - 1) * width + @min(source_x, width - 1)];
        };
        const native = self.api.XCreateImage(self.display, self.api.XDefaultVisual(self.display, self.screen), @intCast(self.api.XDefaultDepth(self.display, self.screen)), 2, 0, @ptrCast(memory), @intCast(columns), @intCast(rows), 32, 0) orelse {
            std.c.free(memory);
            return;
        };
        defer _ = self.api.XDestroyImage(native);
        _ = self.api.XPutImage(self.display, self.window, self.gc, native, 0, 0, start_x, start_y, @intCast(columns), @intCast(rows));
    }

    fn render(self: Canvas, app: anytype, window: Window) void {
        app.draw(self);
        if (self.scaling) |scaling| {
            scaling.present(self, window);
        } else {
            _ = self.api.XCopyArea(self.display, self.window, window, self.gc, 0, 0, @intCast(self.width), @intCast(self.height), 0, 0);
        }
        _ = self.api.XSync(self.display, 0);
    }
};

pub fn preferredLocale(environment: *const std.process.Environ.Map, _: []u8) []const u8 {
    for ([_][]const u8{ "LC_ALL", "LC_MESSAGES", "LANG" }) |key| {
        if (environment.get(key)) |value| if (value.len != 0) return value;
    }
    return "en";
}

fn mouse(app: anytype, canvas: Canvas, kind: c_int, button: c_uint, control: bool, horizontal: i32, vertical: i32) bool {
    switch (kind) {
        4 => switch (button) {
            1 => if (app.dialog == .none) app.pointerDown(control, horizontal, vertical) else app.dialogClick(canvas, horizontal, vertical),
            2 => app.middleDown(control, horizontal, vertical),
            3 => app.rightDown(control, horizontal, vertical),
            4, 5 => app.scrollWithControl(control, if (button == 4) 120 else -120, horizontal, vertical),
            8 => app.radialDown(.back, horizontal, vertical),
            9 => app.radialDown(.forward, horizontal, vertical),
            else => return false,
        },
        5 => switch (button) {
            1 => app.up(horizontal, vertical),
            2 => app.middleUp(control, horizontal, vertical),
            3 => app.buttonUp(true, horizontal, vertical),
            8 => app.radialUp(.back, horizontal, vertical),
            9 => app.radialUp(.forward, horizontal, vertical),
            else => return false,
        },
        6 => app.pointerMotion(control, horizontal, vertical),
        else => return false,
    }
    return true;
}

pub fn run(app: anytype, smoke: bool) !void {
    var api = try X11.open();
    defer api.library.close();
    var tablet = xinput.Input.open(&api.library);
    defer if (tablet) |*device| device.library.close();
    var render_library: ?std.DynLib = null;
    defer if (render_library) |*library| library.close();
    const display = api.XOpenDisplay(null) orelse return error.NoX11Display;
    defer _ = api.XCloseDisplay(display);
    const screen = api.XDefaultScreen(display);
    if (api.XDefaultDepth(display, screen) != 24) return error.UnsupportedDisplayDepth;
    const resources = api.library.lookup(*const fn (*Display) callconv(.c) ?[*:0]const u8, "XResourceManagerString");
    const requested = if (smoke) 144 else if (resources) |get| input.resourceDpi(std.mem.span(get(display) orelse "")) else 96;
    if (requested > 96) render_library = std.DynLib.open("libXrender.so.1") catch null;
    const scaling = if (render_library) |*library| Scaling.load(library, display, api.XDefaultVisual(display, screen)) else null;
    const dpi: u32 = if (scaling != null) requested else 96;
    const window = api.XCreateSimpleWindow(display, api.XRootWindow(display, screen), 0, 0, @intCast(input.physical(1100, dpi)), @intCast(input.physical(820, dpi)), 0, 0, ui.color.backdrop);
    if (window == 0) return error.CreateWindowFailed;
    defer _ = api.XDestroyWindow(display, window);
    const gc = api.XCreateGC(display, window, 0, null);
    defer _ = api.XFreeGC(display, gc);
    _ = api.XSetGraphicsExposures(display, gc, 0);
    var delete_atom = api.XInternAtom(display, "WM_DELETE_WINDOW", 0);
    _ = api.XSetWMProtocols(display, window, @ptrCast(&delete_atom), 1);
    api.XSetWMNormalHints(display, window, &.{ .flags = 1 << 4, .min_width = input.physical(ui.min_window_width, dpi), .min_height = input.physical(ui.min_window_height, dpi) });
    const legacy_title = comptime Catalog.english(.window_title) ++ "";
    _ = api.XStoreName(display, window, legacy_title);
    const title = app.text(.window_title);
    const title_property = api.XInternAtom(display, "_NET_WM_NAME", 0);
    const utf8_string = api.XInternAtom(display, "UTF8_STRING", 0);
    const clipboard = api.XInternAtom(display, "CLIPBOARD", 0);
    var images = ImageClipboard.init(&api, display, window, if (smoke) api.XInternAtom(display, "PAINTZ_TEST_SELECTION", 0) else clipboard);
    defer images.clear();
    defer images.incoming.deinit(ImageClipboard.allocator);
    const paste_property = api.XInternAtom(display, "PAINTZ_PASTE", 0);
    var pending_paste = false;
    _ = api.XChangeProperty(display, window, title_property, utf8_string, 8, 0, title.ptr, @intCast(title.len));
    const extended = if (tablet) |*device| device.select(&api, display, window) else false;
    const core_pointer: c_long = if (extended) 0 else 4 | 8 | 64;
    _ = api.XSelectInput(display, window, 1 | 2 | core_pointer | 32 | 32768 | 131072 | 2097152 | ImageClipboard.property_change);
    _ = api.XMapWindow(display, window);
    var missing: ?[*][*:0]u8 = null;
    var missing_count: c_int = 0;
    var replacement: ?[*:0]u8 = null;
    const selected_font: ?FontSet = font: {
        defer _ = std.c.setlocale(.CTYPE, "");
        if (std.c.setlocale(.CTYPE, "C.UTF-8") == null and std.c.setlocale(.CTYPE, "en_US.UTF-8") == null and std.c.setlocale(.CTYPE, "") == null) break :font null;
        var buffer: [192]u8 = undefined;
        const custom = if (app.extensions.font) |style| std.mem.printSentinel(&buffer, "-*-{s}-{s}-{s}-normal--{d}-*-*-*-*-*-*-*", .{
            style.family[0..style.family_length],
            if (style.weight >= 600) "bold" else "medium",
            if (style.italic != 0) "i" else "r",
            style.pixel_height,
        }, 0) catch null else null;
        for ([_]?[:0]const u8{ custom, "-*-*-medium-r-normal--14-*-*-*-*-*-*-*" }) |candidate| {
            const pattern = candidate orelse continue;
            missing = null;
            missing_count = 0;
            const loaded = api.XCreateFontSet(display, pattern.ptr, &missing, &missing_count, &replacement);
            if (missing) |list| api.XFreeStringList(list);
            if (loaded) |face| {
                if (missing_count == 0) break :font face;
                api.XFreeFontSet(display, face);
            }
        }
        break :font null;
    };
    defer if (selected_font) |loaded| api.XFreeFontSet(display, loaded);
    var canvas: Canvas = .{ .api = &api, .display = display, .window = api.XCreatePixmap(display, window, 1100, 820, 24), .screen = screen, .gc = gc, .label_font = selected_font };
    canvas.dpi = dpi;
    canvas.scaling = if (scaling) |*renderer| renderer else null;
    defer _ = api.XFreePixmap(display, canvas.window);
    const smoke_events = [_][2]c_uint{ .{ 4, 1 }, .{ 5, 1 }, .{ 4, 3 }, .{ 5, 1 }, .{ 5, 3 }, .{ 4, 3 }, .{ 5, 3 } };
    var smoke_step: usize = 0;
    while (!app.quit) {
        if (app.expirePanel()) canvas.render(app, window);
        if (app.panelDelay()) |delay| {
            if (api.XPending(display) == 0) {
                var connection = [_]std.c.pollfd{.{ .fd = api.XConnectionNumber(display), .events = std.c.POLL.IN, .revents = 0 }};
                const available = std.c.poll(&connection, 1, @intCast(delay));
                if (available == 0) continue;
                if (available < 0) {
                    if (std.c.errno(available) == .INTR) continue;
                    return error.X11PollFailed;
                }
            }
        }
        var event: Event = undefined;
        _ = api.XNextEvent(display, &event);
        switch (event.kind) {
            2 => {
                var characters: [64]u8 = undefined;
                var symbol: c_ulong = 0;
                const length = api.XLookupString(&event, &characters, characters.len, &symbol, null);
                const key: u32 = switch (symbol) {
                    0xff08 => 8,
                    0xff0d => 13,
                    0xff1b => 27,
                    0xffff => 46,
                    0xff50 => 36,
                    0xff57 => 35,
                    0xff51 => 0x100,
                    0xff53 => 0x101,
                    0xff52 => 0x102,
                    0xff54 => 0x103,
                    0xffc7 => 0x70,
                    0xffc5 => 0x108,
                    'a'...'z' => @intCast(symbol - 32),
                    else => if (symbol < 128) @intCast(symbol) else 0,
                };
                if (key == 'V' and event.input.state & 4 != 0 and app.dialog == .market and app.market.editing()) {
                    pending_paste = true;
                    _ = api.XConvertSelection(display, clipboard, utf8_string, paste_property, window, event.input.time);
                } else if (key == 'C' and event.input.state & 4 != 0 and app.clipboardReady()) {
                    if (app.copyImage()) |png| app.status_key = if (images.copy(png, event.input.time)) .status_copied else .clipboard_failed;
                } else if (key == 'V' and event.input.state & 4 != 0 and app.clipboardReady()) {
                    images.requestPaste(app.paste_generation, event.input.time);
                } else app.keyWithShift(key, event.input.state & 4 != 0, event.input.state & 1 != 0);
                if (event.input.state & 4 == 0 and length > 0) {
                    for (characters[0..@intCast(length)]) |character| app.character(character);
                }
            },
            28 => {
                if (event.property.state == 1) images.sendChunk(event) else if (images.incremental and event.property.window == window and event.property.atom == images.property) {
                    if (!images.receive(app, images.property)) app.status_key = .clipboard_failed;
                    if (!images.incremental) canvas.render(app, window);
                }
                continue;
            },
            29 => {
                images.clear();
                continue;
            },
            30 => {
                images.respond(event);
                continue;
            },
            31 => if (event.selection.requestor == window and event.selection.selection == images.selection and event.selection.target == images.png) {
                if (!images.receive(app, event.selection.property)) app.status_key = .clipboard_failed;
            } else if (pending_paste and event.selection.requestor == window and event.selection.selection == clipboard and event.selection.target == utf8_string) {
                pending_paste = false;
                defer _ = api.XDeleteProperty(display, window, paste_property);
                var actual: c_ulong = 0;
                var format: c_int = 0;
                var size: c_ulong = 0;
                var left: c_ulong = 0;
                var data: ?[*]u8 = null;
                if (event.selection.property == paste_property and api.XGetWindowProperty(display, window, paste_property, 0, 65, 1, utf8_string, &actual, &format, &size, &left, &data) == 0) {
                    if (data) |ptr| {
                        defer _ = api.XFree(ptr);
                        if (actual == utf8_string and format == 8 and app.dialog == .market) {
                            defer std.crypto.secureZero(u8, ptr[0..size]);
                            app.market.input(ptr[0..size]);
                        }
                    }
                }
            },
            3 => {
                if (!app.panning) continue;
                var characters: [8]u8 = undefined;
                var symbol: c_ulong = 0;
                _ = api.XLookupString(&event, &characters, characters.len, &symbol, null);
                if (symbol == 0xffe3 or symbol == 0xffe4) app.panning = false;
            },
            4, 5, 6 => if (!mouse(app, canvas, event.kind, if (event.kind == 6) 0 else event.input.button, event.input.state & 4 != 0, canvas.logical(event.input.x), canvas.logical(event.input.y))) continue,
            35 => if (!extended or !tablet.?.dispatch(&event.cookie, app, canvas, mouse)) continue,
            8 => app.pointerLeft(),
            10 => {
                if (tablet) |*device| device.contact = null;
                app.cancelStroke();
            },
            22 => {
                const width = @min(16000, canvas.logical(event.configure.width - 1) + 1);
                const height = @min(16000, canvas.logical(event.configure.height - 1) + 1);
                if (width == canvas.width and height == canvas.height) continue;
                _ = api.XFreePixmap(display, canvas.window);
                canvas.window = api.XCreatePixmap(display, window, @intCast(width), @intCast(height), 24);
                canvas.width = width;
                canvas.height = height;
                app.resize(canvas.width, canvas.height);
            },
            33 => if (@as(c_ulong, @bitCast(event.client.data[0])) == delete_atom) {
                app.close();
            },
            else => {},
        }
        canvas.render(app, window);
        if (smoke) {
            if (smoke_step == 0) {
                if (app.dialog != .market) return error.MarketSmokeFailed;
                app.key(27, false);
            } else {
                const button = smoke_events[smoke_step - 1];
                const drawing = button[0] == 4 or smoke_step == 4;
                if (app.dragging != drawing or app.stroke_right != (smoke_step >= 3)) return error.StrokeButtonFailed;
                if (smoke_step == 5) app.key('U', false);
                if (smoke_step == smoke_events.len) {
                    if (app.tool != .tone) return error.ToneShortcutFailed;
                    if (!app.dirty or app.stroke_color != app.other_color) return error.StrokeCommitFailed;
                    app.key('C', false);
                    canvas.render(app, window);
                    try checkImageClipboard(&images, api.XRootWindow(display, screen));
                    return;
                }
            }
            const push = api.library.lookup(*const fn (*Display, *Event) callconv(.c) c_int, "XPutBackEvent") orelse return error.MissingX11Symbol;
            const next = smoke_events[smoke_step];
            event = .{ .input = .{ .kind = @intCast(next[0]), .serial = 0, .send = 1, .display = display, .window = window, .root = api.XRootWindow(display, screen), .subwindow = 0, .time = 0, .x = 550, .y = 410, .root_x = 550, .root_y = 410, .state = 0, .button = next[1], .same_screen = 1 } };
            event.input.x = input.physical(event.input.x, dpi);
            event.input.y = input.physical(event.input.y, dpi);
            _ = push(display, &event);
            smoke_step += 1;
        }
    }
}
