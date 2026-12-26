const std = @import("std");
const win = @import("win32");
const ui = @import("ui.zig");
const input = @import("input.zig");

const Object = [*c]win.IAccessible;
const Variant = win.VARIANT;
const Result = win.HRESULT;
const client: u32 = @bitCast(win.OBJID_CLIENT);

fn number(value: i32) Variant {
    var result = std.mem.zeroes(Variant);
    result.unnamed_0.unnamed_0.vt = win.VT_I4;
    result.unnamed_0.unnamed_0.unnamed_0.lVal = value;
    return result;
}

fn childId(value: Variant) ?i32 {
    if (value.unnamed_0.unnamed_0.vt != win.VT_I4) return null;
    const id = value.unnamed_0.unnamed_0.unnamed_0.lVal;
    return if (id >= 0) id else null;
}

pub fn Provider(comptime AppPtr: type, comptime Canvas: type) type {
    return struct {
        const App = std.meta.Child(AppPtr);
        var instance: ?AppPtr = null;
        var window: win.HWND = null;
        var font: win.HFONT = null;
        var dpi: *const u32 = undefined;
        var last_focus: ?i32 = null;
        var object = win.IAccessible{ .lpVtbl = &table };
        var table = win.IAccessibleVtbl{
            .QueryInterface = query,
            .AddRef = retain,
            .Release = retain,
            .GetTypeInfoCount = typeCount,
            .GetTypeInfo = typeInfo,
            .GetIDsOfNames = names,
            .Invoke = invoke,
            .get_accParent = parent,
            .get_accChildCount = count,
            .get_accChild = child,
            .get_accName = name,
            .get_accValue = noText,
            .get_accDescription = noText,
            .get_accRole = role,
            .get_accState = state,
            .get_accHelp = noText,
            .get_accHelpTopic = help,
            .get_accKeyboardShortcut = noText,
            .get_accFocus = focus,
            .get_accSelection = selection,
            .get_accDefaultAction = noText,
            .accSelect = select,
            .accLocation = location,
            .accNavigate = navigate,
            .accHitTest = hitTest,
            .accDoDefaultAction = action,
            .put_accName = put,
            .put_accValue = put,
        };

        pub fn attach(handle: win.HWND, app: AppPtr, face: win.HFONT, scale: *const u32) void {
            instance = app;
            window = handle;
            font = face;
            dpi = scale;
            last_focus = null;
        }

        pub fn detach() void {
            instance = null;
            window = null;
            font = null;
        }

        pub fn getObject(param: win.WPARAM) win.LRESULT {
            if (instance == null) return 0;
            return win.LresultFromObject(&win.IID_IAccessible, param, @ptrCast(&object));
        }

        fn field(app: AppPtr) ?App.Field {
            if (app.dialog == .none) return null;
            const dc = win.GetDC(window) orelse return null;
            defer _ = win.ReleaseDC(window, dc);
            const previous = win.SelectObject(dc, font);
            defer _ = win.SelectObject(dc, previous);
            return app.focusField(Canvas{ .dc = dc, .width = app.viewport_width, .height = app.viewport_height });
        }

        fn focused(app: AppPtr) i32 {
            if (field(app) != null) return 1;
            return if (app.focusTargets().current) |index| @intCast(index + 1) else 0;
        }

        pub fn notify(force: bool) void {
            const app = instance orelse return;
            if (win.GetFocus() != window) return;
            const id = focused(app);
            if (!force and last_focus == id) return;
            last_focus = id;
            win.NotifyWinEvent(win.EVENT_OBJECT_FOCUS, window, win.OBJID_CLIENT, id);
        }

        const Item = struct {
            bounds: ui.Rect,
            label: []const u8,
            kind: i32,
            flags: i32 = win.STATE_SYSTEM_FOCUSABLE,
        };

        fn lookup(value: Variant, buffer: []u8) ?Item {
            const app = instance orelse return null;
            const id = childId(value) orelse return null;
            if (id == 0) return .{
                .bounds = .{ .left = 0, .top = 0, .width = app.viewport_width, .height = app.viewport_height },
                .label = app.text(.window_title),
                .kind = win.ROLE_SYSTEM_CLIENT,
            };
            if (field(app)) |entry| return if (id == 1) .{
                .bounds = entry.bounds,
                .label = entry.name,
                .kind = win.ROLE_SYSTEM_TEXT,
                .flags = win.STATE_SYSTEM_FOCUSABLE | (if (entry.protected) @as(i32, win.STATE_SYSTEM_PROTECTED) else 0),
            } else null;
            const targets = app.focusTargets();
            const index: usize = @intCast(id - 1);
            if (index >= targets.count) return null;
            const control = targets.entries[index];
            const editing = control.action == .channel or control.action == .hex_edit;
            return .{
                .bounds = control.bounds,
                .label = app.focusName(control, buffer),
                .kind = if (editing) win.ROLE_SYSTEM_TEXT else win.ROLE_SYSTEM_PUSHBUTTON,
                .flags = win.STATE_SYSTEM_FOCUSABLE | (if (app.focusSelected(control)) @as(i32, win.STATE_SYSTEM_PRESSED) else 0),
            };
        }

        fn query(self: Object, iid: [*c]const win.IID, out: [*c]?*anyopaque) callconv(.c) Result {
            if (out == null or iid == null) return win.E_POINTER;
            out.* = null;
            if (!std.meta.eql(iid.*, win.IID_IUnknown) and !std.meta.eql(iid.*, win.IID_IDispatch) and !std.meta.eql(iid.*, win.IID_IAccessible)) return win.E_NOINTERFACE;
            out.* = @ptrCast(self);
            return win.S_OK;
        }

        fn retain(_: Object) callconv(.c) win.ULONG {
            return 1;
        }

        fn count(_: Object, out: [*c]win.LONG) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            out.* = 0;
            const app = instance orelse return win.S_FALSE;
            out.* = if (field(app) != null) 1 else @intCast(app.focusTargets().count);
            return win.S_OK;
        }

        fn name(_: Object, value: Variant, out: [*c]win.BSTR) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            out.* = null;
            var buffer: [1024]u8 = undefined;
            const item = lookup(value, &buffer) orelse return win.E_INVALIDARG;
            var wide: [1024]u16 = undefined;
            if (item.label.len > wide.len) return win.S_FALSE;
            const length = std.unicode.utf8ToUtf16Le(&wide, item.label) catch return win.S_FALSE;
            out.* = win.SysAllocStringLen(&wide, @intCast(length));
            return if (out.* == null) win.E_OUTOFMEMORY else win.S_OK;
        }

        fn role(_: Object, value: Variant, out: [*c]Variant) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            var buffer: [1024]u8 = undefined;
            const item = lookup(value, &buffer) orelse return win.E_INVALIDARG;
            out.* = number(item.kind);
            return win.S_OK;
        }

        fn state(_: Object, value: Variant, out: [*c]Variant) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            var buffer: [1024]u8 = undefined;
            const item = lookup(value, &buffer) orelse return win.E_INVALIDARG;
            var flags = item.flags;
            if (win.GetFocus() == window and childId(value) == focused(instance.?)) flags |= win.STATE_SYSTEM_FOCUSED;
            out.* = number(flags);
            return win.S_OK;
        }

        fn focus(_: Object, out: [*c]Variant) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            out.* = std.mem.zeroes(Variant);
            const app = instance orelse return win.S_FALSE;
            out.* = number(focused(app));
            return win.S_OK;
        }

        fn location(_: Object, left: [*c]win.LONG, top: [*c]win.LONG, width: [*c]win.LONG, height: [*c]win.LONG, value: Variant) callconv(.c) Result {
            if (left == null or top == null or width == null or height == null) return win.E_POINTER;
            var buffer: [1024]u8 = undefined;
            const item = lookup(value, &buffer) orelse return win.E_INVALIDARG;
            const bounds = item.bounds;
            var point: win.POINT = .{ .x = input.physical(bounds.left, dpi.*), .y = input.physical(bounds.top, dpi.*) };
            if (win.ClientToScreen(window, &point) == 0) return win.S_FALSE;
            left.* = point.x;
            top.* = point.y;
            width.* = input.physical(bounds.width, dpi.*);
            height.* = input.physical(bounds.height, dpi.*);
            return win.S_OK;
        }

        fn hitTest(_: Object, left: win.LONG, top: win.LONG, out: [*c]Variant) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            out.* = std.mem.zeroes(Variant);
            const app = instance orelse return win.S_FALSE;
            var point: win.POINT = .{ .x = left, .y = top };
            if (win.ScreenToClient(window, &point) == 0) return win.S_FALSE;
            const horizontal = input.logical(point.x, dpi.*);
            const vertical = input.logical(point.y, dpi.*);
            if (horizontal < 0 or vertical < 0 or horizontal >= app.viewport_width or vertical >= app.viewport_height) return win.S_FALSE;
            out.* = number(0);
            if (field(app)) |entry| {
                if (entry.bounds.contains(horizontal, vertical)) out.* = number(1);
            } else {
                const targets = app.focusTargets();
                for (targets.entries[0..targets.count], 1..) |entry, id| {
                    if (entry.bounds.contains(horizontal, vertical)) out.* = number(@intCast(id));
                }
            }
            return win.S_OK;
        }

        fn typeCount(_: Object, out: [*c]win.UINT) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            out.* = 0;
            return win.S_OK;
        }
        fn typeInfo(_: Object, _: win.UINT, _: win.LCID, _: [*c][*c]win.ITypeInfo) callconv(.c) Result {
            return win.E_NOTIMPL;
        }
        fn names(_: Object, _: [*c]const win.IID, _: [*c]win.LPOLESTR, _: win.UINT, _: win.LCID, _: [*c]win.DISPID) callconv(.c) Result {
            return win.E_NOTIMPL;
        }
        fn invoke(_: Object, _: win.DISPID, _: [*c]const win.IID, _: win.LCID, _: win.WORD, _: [*c]win.DISPPARAMS, _: [*c]Variant, _: [*c]win.EXCEPINFO, _: [*c]win.UINT) callconv(.c) Result {
            return win.E_NOTIMPL;
        }
        fn parent(_: Object, out: [*c][*c]win.IDispatch) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            out.* = null;
            return win.S_FALSE;
        }
        fn child(self: Object, _: Variant, out: [*c][*c]win.IDispatch) callconv(.c) Result {
            return parent(self, out);
        }
        fn noText(_: Object, _: Variant, out: [*c]win.BSTR) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            out.* = null;
            return win.S_FALSE;
        }
        fn help(_: Object, _: [*c]win.BSTR, _: Variant, _: [*c]win.LONG) callconv(.c) Result {
            return win.E_NOTIMPL;
        }
        fn selection(_: Object, out: [*c]Variant) callconv(.c) Result {
            if (out == null) return win.E_POINTER;
            out.* = std.mem.zeroes(Variant);
            return win.S_FALSE;
        }
        fn select(_: Object, _: win.LONG, _: Variant) callconv(.c) Result {
            return win.E_NOTIMPL;
        }
        fn navigate(_: Object, _: win.LONG, _: Variant, _: [*c]Variant) callconv(.c) Result {
            return win.E_NOTIMPL;
        }
        fn action(_: Object, _: Variant) callconv(.c) Result {
            return win.E_NOTIMPL;
        }
        fn put(_: Object, _: Variant, _: win.BSTR) callconv(.c) Result {
            return win.E_NOTIMPL;
        }
    };
}

pub fn checkFocus(window: win.HWND) !void {
    var pointer: ?*anyopaque = null;
    if (win.AccessibleObjectFromWindow(window, client, &win.IID_IAccessible, &pointer) != win.S_OK or pointer == null) return error.AccessibleWindowMissing;
    const object: Object = @ptrCast(@alignCast(pointer.?));
    const table = object.*.lpVtbl.*;
    defer _ = table.Release.?(object);
    var value: Variant = undefined;
    if (table.get_accFocus.?(object, &value) != win.S_OK or (childId(value) orelse 0) == 0) return error.AccessibleFocusMissing;
    var name: win.BSTR = null;
    defer win.SysFreeString(name);
    if (table.get_accName.?(object, value, &name) != win.S_OK or win.SysStringLen(name) == 0) return error.AccessibleNameMissing;
    var left: i32 = 0;
    var top: i32 = 0;
    var width: i32 = 0;
    var height: i32 = 0;
    if (table.accLocation.?(object, &left, &top, &width, &height, value) != win.S_OK or width <= 0 or height <= 0) return error.AccessibleBoundsMissing;
    var hit: Variant = undefined;
    if (table.accHitTest.?(object, left + @divTrunc(width, 2), top + @divTrunc(height, 2), &hit) != win.S_OK or childId(hit) != childId(value)) return error.AccessibleHitMismatch;
}
