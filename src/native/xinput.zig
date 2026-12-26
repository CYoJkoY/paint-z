const std = @import("std");
const Display = *anyopaque;
const Window = c_ulong;
const Mask = extern struct { id: c_int, length: c_int, bits: [*]u8 };
const Class = extern struct { kind: c_int, source: c_int };
const Axis = extern struct {
    class: Class,
    number: c_int,
    label: c_ulong,
    minimum: f64,
    maximum: f64,
    current: f64,
    resolution: c_int,
    mode: c_int,
};
const Device = extern struct {
    id: c_int,
    name: [*:0]const u8,
    usage: c_int,
    attachment: c_int,
    enabled: c_int,
    count: c_int,
    classes: [*]*Class,
};
pub const Cookie = extern struct {
    kind: c_int,
    serial: c_ulong,
    send: c_int,
    display: Display,
    extension: c_int,
    event: c_int,
    cookie: c_uint,
    data: ?*anyopaque,
};
const Buttons = extern struct {
    length: c_int,
    bits: ?[*]const u8,

    fn has(self: Buttons, index: usize) bool {
        const bits = self.bits orelse return false;
        return index / 8 < self.length and bits[index / 8] & (@as(u8, 1) << @intCast(index % 8)) != 0;
    }
};
const Valuators = extern struct {
    mask: Buttons,
    values: ?[*]const f64,

    fn read(self: Valuators, index: usize) ?f64 {
        if (!self.mask.has(index)) return null;
        var position: usize = 0;
        for (0..index) |bit| position += @intFromBool(self.mask.has(bit));
        return (self.values orelse return null)[position];
    }
};
const Modifiers = extern struct { base: c_int, latched: c_int, locked: c_int, effective: c_int };
const Pointer = extern struct {
    kind: c_int,
    serial: c_ulong,
    send: c_int,
    display: Display,
    extension: c_int,
    event: c_int,
    time: c_ulong,
    device: c_int,
    source: c_int,
    detail: c_int,
    root: Window,
    window: Window,
    child: Window,
    root_x: f64,
    root_y: f64,
    horizontal: f64,
    vertical: f64,
    flags: c_int,
    buttons: Buttons,
    valuators: Valuators,
    modifiers: Modifiers,
    group: Modifiers,
};

const Pen = struct {
    id: c_int,
    index: usize,
    minimum: f64,
    maximum: f64,
    pressure: f64 = 0,
    eraser: bool,

    fn update(self: *Pen, axes: Valuators) void {
        const value = axes.read(self.index) orelse return;
        if (std.math.isFinite(value)) self.pressure = std.math.clamp((value - self.minimum) / (self.maximum - self.minimum), 0, 1);
    }
};

pub const Input = struct {
    library: std.DynLib,
    opcode: c_int = 0,
    XIQueryVersion: *const fn (Display, *c_int, *c_int) callconv(.c) c_int,
    XIQueryDevice: *const fn (Display, c_int, *c_int) callconv(.c) ?[*]Device,
    XIFreeDeviceInfo: *const fn ([*]Device) callconv(.c) void,
    XISelectEvents: *const fn (Display, Window, [*]Mask, c_int) callconv(.c) c_int,
    get: *const fn (Display, *Cookie) callconv(.c) c_int,
    free: *const fn (Display, *Cookie) callconv(.c) void,
    pens: [32]Pen = undefined,
    count: usize = 0,
    contact: ?c_int = null,
    pressure_atom: c_ulong = 0,

    pub fn open(xlib: *std.DynLib) ?Input {
        var library = std.DynLib.open("libXi.so.6") catch return null;
        var loaded = false;
        defer if (!loaded) library.close();
        const result = Input{
            .library = library,
            .XIQueryVersion = library.lookup(@FieldType(Input, "XIQueryVersion"), "XIQueryVersion") orelse return null,
            .XIQueryDevice = library.lookup(@FieldType(Input, "XIQueryDevice"), "XIQueryDevice") orelse return null,
            .XIFreeDeviceInfo = library.lookup(@FieldType(Input, "XIFreeDeviceInfo"), "XIFreeDeviceInfo") orelse return null,
            .XISelectEvents = library.lookup(@FieldType(Input, "XISelectEvents"), "XISelectEvents") orelse return null,
            .get = xlib.lookup(@FieldType(Input, "get"), "XGetEventData") orelse return null,
            .free = xlib.lookup(@FieldType(Input, "free"), "XFreeEventData") orelse return null,
        };
        loaded = true;
        return result;
    }

    pub fn select(self: *Input, api: anytype, display: anytype, window: Window) bool {
        const query = api.library.lookup(*const fn (Display, [*:0]const u8, *c_int, *c_int, *c_int) callconv(.c) c_int, "XQueryExtension") orelse return false;
        var event: c_int = 0;
        var failure: c_int = 0;
        if (query(display, "XInputExtension", &self.opcode, &event, &failure) == 0) return false;
        var major: c_int = 2;
        var minor: c_int = 0;
        if (self.XIQueryVersion(display, &major, &minor) != 0 or major < 2) return false;
        self.pressure_atom = api.XInternAtom(display, "Abs Pressure", 0);
        var pointers = [_]u8{(1 << 4) | (1 << 5) | (1 << 6)};
        var hierarchy = [_]u8{ 0, 1 << (11 - 8) };
        var masks = [_]Mask{
            .{ .id = 1, .length = pointers.len, .bits = &pointers },
            .{ .id = 0, .length = hierarchy.len, .bits = &hierarchy },
        };
        if (self.XISelectEvents(display, window, &masks, masks.len) != 0) return false;
        self.refresh(display);
        return true;
    }

    fn refresh(self: *Input, display: Display) void {
        self.count = 0;
        var count: c_int = 0;
        const devices = self.XIQueryDevice(display, 0, &count) orelse return;
        defer self.XIFreeDeviceInfo(devices);
        for (devices[0..@intCast(count)]) |device| {
            if (device.usage != 3 or device.enabled == 0 or device.count <= 0) continue;
            for (device.classes[0..@intCast(device.count)]) |class| {
                if (class.kind != 2) continue;
                const axis: *const Axis = @ptrCast(@alignCast(class));
                if (axis.label != self.pressure_atom or axis.mode != 1 or axis.number < 0 or axis.number >= 256 or !(axis.maximum > axis.minimum)) continue;
                self.pens[self.count] = .{
                    .id = device.id,
                    .index = @intCast(axis.number),
                    .minimum = axis.minimum,
                    .maximum = axis.maximum,
                    .eraser = std.ascii.findIgnoreCase(std.mem.span(device.name), "eraser") != null,
                };
                self.count += 1;
                if (self.count == self.pens.len) return;
                break;
            }
        }
    }

    pub fn dispatch(self: *Input, cookie: *Cookie, app: anytype, canvas: anytype, mouse: anytype) bool {
        const display = cookie.display;
        if (cookie.extension != self.opcode or self.get(display, cookie) == 0) return false;
        defer self.free(display, cookie);
        if (cookie.event == 11) {
            if (self.contact != null) app.cancelStroke();
            self.contact = null;
            self.refresh(display);
            return true;
        }
        if (cookie.event < 4 or cookie.event > 6) return false;
        const pointer: *const Pointer = @ptrCast(@alignCast(cookie.data orelse return false));
        const horizontal = canvas.logical(@intFromFloat(@floor(pointer.horizontal)));
        const vertical = canvas.logical(@intFromFloat(@floor(pointer.vertical)));
        const control = pointer.modifiers.effective & 4 != 0;
        if (self.contact != null and self.contact != pointer.source) return false;
        for (self.pens[0..self.count]) |*pen| {
            if (pen.id != pointer.source) continue;
            pen.update(pointer.valuators);
            switch (cookie.event) {
                4 => {
                    if (pointer.detail != 1 or self.contact != null or app.dragging) return false;
                    if (app.dialog != .none) {
                        app.dialogClick(canvas, horizontal, vertical);
                        return true;
                    }
                    self.contact = pen.id;
                    app.tabletDown(control, pointer.buttons.has(2) or pointer.buttons.has(3), pen.eraser, pen.pressure, horizontal, vertical);
                },
                5 => {
                    if (pointer.detail != 1 or self.contact == null) return false;
                    self.contact = null;
                    pen.pressure = 0;
                    app.tabletUp(horizontal, vertical);
                },
                6 => if (self.contact != null) app.tabletMove(control, pen.pressure, horizontal, vertical) else if (!app.dragging) app.pointerMotion(control, horizontal, vertical),
                else => unreachable,
            }
            return true;
        }
        return mouse(app, canvas, cookie.event, @intCast(@max(0, pointer.detail)), control, horizontal, vertical);
    }
};

test "XInput pressure uses packed valuators and retains missing samples" {
    var pen = Pen{ .id = 2, .index = 9, .minimum = 10, .maximum = 1010, .eraser = false };
    var bits = [_]u8{ 0b1001, 0b10 };
    var samples = [_]f64{ 22, 65, 260 };
    const axes = Valuators{ .mask = .{ .length = bits.len, .bits = &bits }, .values = &samples };
    pen.update(axes);
    try std.testing.expectEqual(0.25, pen.pressure);
    bits[1] = 0;
    samples[2] = 1500;
    pen.update(axes);
    try std.testing.expectEqual(0.25, pen.pressure);
    bits[1] = 2;
    pen.update(axes);
    try std.testing.expectEqual(1.0, pen.pressure);
    samples[2] = 0;
    pen.update(axes);
    try std.testing.expectEqual(0.0, pen.pressure);
}
