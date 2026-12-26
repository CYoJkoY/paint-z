const std = @import("std");
const win = @import("win32");
const ui = @import("ui.zig");
const input = @import("input.zig");
const access = @import("windows_access.zig");
var window_dpi: u32 = 96;
const codec = @import("paintz").codec;
const clipboard_allocator = std.heap.page_allocator;

fn publish(format: win.UINT, bytes: []const u8) bool {
    if (format == 0) return false;
    const handle = win.GlobalAlloc(win.GMEM_MOVEABLE, bytes.len) orelse return false;
    if (win.GlobalLock(handle)) |address| {
        @memcpy(@as([*]u8, @ptrCast(address))[0..bytes.len], bytes);
        _ = win.GlobalUnlock(handle);
        if (win.SetClipboardData(format, handle) != null) return true;
    }
    _ = win.GlobalFree(handle);
    return false;
}

fn copyImage(window: win.HWND, png: []const u8) bool {
    var pixels = codec.decodePng(clipboard_allocator, png) catch return false;
    defer pixels.deinit();
    const bmp = codec.encodeBmp(clipboard_allocator, pixels) catch return false;
    defer clipboard_allocator.free(bmp);
    if (win.OpenClipboard(window) == 0) return false;
    defer _ = win.CloseClipboard();
    if (win.EmptyClipboard() == 0) return false;
    const posted = publish(win.RegisterClipboardFormatA("PNG"), png);
    return publish(win.CF_DIB, bmp[14..]) or posted;
}

fn bitmapFile(dib: []const u8) ![]u8 {
    if (dib.len < 40 or dib.len > 256 * 1024 * 1024 - 14) return error.InvalidBmp;
    const header = std.mem.readInt(u32, dib[0..4], .little);
    if (header < 40 or header > dib.len) return error.InvalidBmp;
    const compression = std.mem.readInt(u32, dib[16..20], .little);
    const colors = std.mem.readInt(u32, dib[32..36], .little);
    const masks: u32 = if (header == 40 and compression == 3) 12 else 0;
    if (masks > dib.len - header or colors > (dib.len - header - masks) / 4) return error.InvalidBmp;
    const result = try clipboard_allocator.alloc(u8, dib.len + 14);
    @memcpy(result[0..2], "BM");
    std.mem.writeInt(u32, result[2..6], @intCast(result.len), .little);
    @memset(result[6..10], 0);
    std.mem.writeInt(u32, result[10..14], 14 + header + masks + colors * 4, .little);
    @memcpy(result[14..], dib);
    return result;
}

fn pngStream(bytes: []const u8) []const u8 {
    var offset: usize = 8;
    while (offset <= bytes.len and bytes.len - offset >= 12) {
        const length = std.mem.readInt(u32, bytes[offset..][0..4], .big);
        if (length > bytes.len - offset - 12) break;
        const end = offset + 12 + length;
        if (length == 0 and std.mem.eql(u8, bytes[offset + 4 ..][0..4], "IEND")) return bytes[0..end];
        offset = end;
    }
    return bytes;
}

fn pasteImage(window: win.HWND, app: anytype) void {
    app.status_key = .clipboard_failed;
    if (win.OpenClipboard(window) == 0) return;
    defer _ = win.CloseClipboard();
    const png = win.RegisterClipboardFormatA("PNG");
    for ([_]win.UINT{ png, win.CF_DIBV5, win.CF_DIB }) |format| {
        if (format == 0) continue;
        const handle = win.GetClipboardData(format) orelse continue;
        const size = win.GlobalSize(handle);
        if (size == 0 or size > 256 * 1024 * 1024) continue;
        const address: [*]const u8 = @ptrCast(win.GlobalLock(handle) orelse continue);
        defer _ = win.GlobalUnlock(handle);
        const bytes = address[0..size];
        if (format == png) {
            if (app.pasteImage(pngStream(bytes))) return;
        } else {
            const bmp = bitmapFile(bytes) catch continue;
            defer clipboard_allocator.free(bmp);
            if (app.pasteImage(bmp)) return;
        }
    }
}

fn pasteToken(window: win.HWND, market: anytype) void {
    if (win.OpenClipboard(window) == 0) return;
    defer _ = win.CloseClipboard();
    const handle = win.GetClipboardData(win.CF_TEXT) orelse return;
    const ptr: [*]const u8 = @ptrCast(win.GlobalLock(handle) orelse return);
    defer _ = win.GlobalUnlock(handle);
    const bytes = ptr[0..@min(257, win.GlobalSize(handle))];
    market.input(std.mem.sliceTo(bytes, 0));
}

const Canvas = struct {
    dc: win.HDC,
    width: i32,
    height: i32,
    pixels: ?[*]u32 = null,

    const Raster = struct {
        pixels: [*]u32,
        stride: usize,

        pub fn get(self: Raster, horizontal: i32, vertical: i32) u32 {
            return self.pixels[@as(usize, @intCast(vertical)) * self.stride + @as(usize, @intCast(horizontal))];
        }

        pub fn put(self: Raster, horizontal: i32, vertical: i32, rgb: u32) void {
            self.pixels[@as(usize, @intCast(vertical)) * self.stride + @as(usize, @intCast(horizontal))] = rgb;
        }
    };

    pub fn raster(self: Canvas, bounds: ui.Rect, painter: anytype) void {
        const pixels = self.pixels orelse return;
        var clip: win.RECT = undefined;
        if (win.GetClipBox(self.dc, &clip) <= win.NULLREGION) return;
        const region = bounds.intersection(.{ .left = clip.left, .top = clip.top, .width = clip.right - clip.left, .height = clip.bottom - clip.top });
        if (region.width <= 0 or region.height <= 0) return;
        _ = win.GdiFlush();
        ui.raster(Raster{ .pixels = pixels, .stride = @intCast(self.width) }, region, painter);
    }

    fn nativeColor(color: u32) u32 {
        return (color & 0xff) << 16 | (color & 0xff00) | ((color >> 16) & 0xff);
    }

    pub fn fill(self: Canvas, left: i32, top: i32, width: i32, height: i32, color: u32) void {
        if (width <= 0 or height <= 0) return;
        const brush = win.CreateSolidBrush(nativeColor(color));
        defer _ = win.DeleteObject(brush);
        const rect: win.RECT = .{ .left = left, .top = top, .right = left + width, .bottom = top + height };
        _ = win.FillRect(self.dc, &rect, brush);
    }

    pub fn text(self: Canvas, left: i32, baseline: i32, value: []const u8, color: u32) void {
        var buffer: [4096]u16 = undefined;
        const length = std.unicode.utf8ToUtf16Le(&buffer, value) catch return;
        _ = win.SetTextColor(self.dc, nativeColor(color));
        _ = win.SetBkMode(self.dc, win.TRANSPARENT);
        _ = win.SetTextAlign(self.dc, win.TA_BASELINE);
        _ = win.TextOutW(self.dc, left, baseline, &buffer, @intCast(length));
    }

    pub fn textWidth(self: Canvas, value: []const u8) i32 {
        var buffer: [4096]u16 = undefined;
        const length = std.unicode.utf8ToUtf16Le(&buffer, value) catch return std.math.maxInt(i32);
        var size: win.SIZE = undefined;
        if (win.GetTextExtentPoint32W(self.dc, &buffer, @intCast(length), &size) == 0) return std.math.maxInt(i32);
        return size.cx;
    }

    pub fn baselineOffset(self: Canvas) i32 {
        var metrics: win.TEXTMETRICW = undefined;
        return if (win.GetTextMetricsW(self.dc, &metrics) != 0) @divTrunc(metrics.tmAscent - metrics.tmDescent, 2) else 5;
    }

    pub fn labelText(_: Canvas, value: []const u8, fallback: []const u8) []const u8 {
        return if (value.len == 0) fallback else value;
    }

    pub fn line(self: Canvas, start_x: i32, start_y: i32, end_x: i32, end_y: i32, color: u32) void {
        const pen = win.CreatePen(win.PS_SOLID, 1, nativeColor(color));
        defer _ = win.DeleteObject(pen);
        const previous = win.SelectObject(self.dc, pen);
        defer _ = win.SelectObject(self.dc, previous);
        _ = win.MoveToEx(self.dc, start_x, start_y, null);
        _ = win.LineTo(self.dc, end_x, end_y);
    }

    pub fn ellipse(self: Canvas, left: i32, top: i32, width: i32, height: i32, color: u32) void {
        const pen = win.CreatePen(win.PS_SOLID, 1, nativeColor(color));
        defer _ = win.DeleteObject(pen);
        const previous_pen = win.SelectObject(self.dc, pen);
        defer _ = win.SelectObject(self.dc, previous_pen);
        const previous_brush = win.SelectObject(self.dc, win.GetStockObject(win.NULL_BRUSH));
        defer _ = win.SelectObject(self.dc, previous_brush);
        _ = win.Ellipse(self.dc, left, top, left + width + 1, top + height + 1);
    }

    pub fn beginClip(self: Canvas, left: i32, top: i32, width: i32, height: i32) void {
        _ = win.SaveDC(self.dc);
        _ = win.IntersectClipRect(self.dc, left, top, left + width, top + height);
    }

    pub fn endClip(self: Canvas) void {
        _ = win.RestoreDC(self.dc, -1);
    }

    pub fn image(self: Canvas, left: i32, top: i32, width: u32, height: u32, zoom: f64, pixels: []const u32) void {
        var info: win.BITMAPINFO = std.mem.zeroes(win.BITMAPINFO);
        info.bmiHeader = .{ .biSize = @sizeOf(win.BITMAPINFOHEADER), .biWidth = @intCast(width), .biHeight = -@as(i32, @intCast(height)), .biPlanes = 1, .biBitCount = 32, .biCompression = win.BI_RGB, .biSizeImage = 0, .biXPelsPerMeter = 0, .biYPelsPerMeter = 0, .biClrUsed = 0, .biClrImportant = 0 };
        _ = win.SetStretchBltMode(self.dc, win.COLORONCOLOR);
        _ = win.StretchDIBits(self.dc, left, top, @max(1, @as(i32, @intFromFloat(@as(f64, @floatFromInt(width)) * zoom))), @max(1, @as(i32, @intFromFloat(@as(f64, @floatFromInt(height)) * zoom))), 0, 0, @intCast(width), @intCast(height), pixels.ptr, &info, win.DIB_RGB_COLORS, win.SRCCOPY);
    }
};

fn coordinate(value: win.LPARAM, shift: u6) i32 {
    return input.logical(rawCoordinate(value, shift), window_dpi);
}

fn rawCoordinate(value: win.LPARAM, shift: u6) i32 {
    return @as(i16, @bitCast(@as(u16, @truncate(@as(usize, @bitCast(value)) >> shift))));
}

fn dimension(value: win.LPARAM, shift: u6) i32 {
    return input.logical(@intCast(@as(u16, @truncate(@as(usize, @bitCast(value)) >> shift))), window_dpi);
}

pub fn preferredLocale(_: *const std.process.Environ.Map, buffer: []u8) []const u8 {
    var wide: [win.LOCALE_NAME_MAX_LENGTH]u16 = undefined;
    const size = win.LCIDToLocaleName(win.GetUserDefaultUILanguage(), &wide, wide.len, 0);
    if (size <= 1) return "en";
    const length = std.unicode.utf16LeToUtf8(buffer, wide[0..@intCast(size - 1)]) catch return "en";
    return buffer[0..length];
}

pub fn run(app: anytype, smoke: bool) !void {
    const Access = access.Provider(@TypeOf(app), Canvas);
    const initialized = win.CoInitialize(null) >= 0;
    defer if (initialized) win.CoUninitialize();
    _ = win.SetProcessDpiAwarenessContext(@ptrFromInt(@as(usize, @bitCast(@as(isize, -4)))));
    const Handler = struct {
        var instance: @TypeOf(app) = undefined;
        var painted: bool = false;
        var high_surrogate: ?u16 = null;
        var tracking_leave: bool = false;
        var font: win.HFONT = null;
        var backbuffer_dc: win.HDC = null;
        var backbuffer_bitmap: win.HBITMAP = null;
        var backbuffer_previous: win.HGDIOBJ = null;
        var backbuffer_pixels: ?[*]u32 = null;
        var backbuffer_width: i32 = 0;
        var backbuffer_height: i32 = 0;

        fn releaseBackbuffer() void {
            if (backbuffer_dc != null and backbuffer_previous != null) _ = win.SelectObject(backbuffer_dc, backbuffer_previous);
            if (backbuffer_bitmap != null) _ = win.DeleteObject(backbuffer_bitmap);
            if (backbuffer_dc != null) _ = win.DeleteDC(backbuffer_dc);
            backbuffer_dc = null;
            backbuffer_bitmap = null;
            backbuffer_previous = null;
            backbuffer_pixels = null;
            backbuffer_width = 0;
            backbuffer_height = 0;
        }

        fn ensureBackbuffer(dc: win.HDC, width: i32, height: i32) bool {
            if (backbuffer_dc != null and backbuffer_width == width and backbuffer_height == height) return true;
            releaseBackbuffer();
            backbuffer_dc = win.CreateCompatibleDC(dc);
            if (backbuffer_dc == null) return false;
            var bitmap_info: win.BITMAPINFO = std.mem.zeroes(win.BITMAPINFO);
            bitmap_info.bmiHeader = .{ .biSize = @sizeOf(win.BITMAPINFOHEADER), .biWidth = width, .biHeight = -height, .biPlanes = 1, .biBitCount = 32, .biCompression = win.BI_RGB, .biSizeImage = 0, .biXPelsPerMeter = 0, .biYPelsPerMeter = 0, .biClrUsed = 0, .biClrImportant = 0 };
            var bits: ?*anyopaque = null;
            backbuffer_bitmap = win.CreateDIBSection(backbuffer_dc, &bitmap_info, win.DIB_RGB_COLORS, &bits, null, 0);
            if (backbuffer_bitmap == null or bits == null) {
                releaseBackbuffer();
                return false;
            }
            backbuffer_previous = win.SelectObject(backbuffer_dc, backbuffer_bitmap);
            if (backbuffer_previous == null) {
                releaseBackbuffer();
                return false;
            }
            backbuffer_pixels = @ptrCast(@alignCast(bits.?));
            backbuffer_width = width;
            backbuffer_height = height;
            return true;
        }

        fn updatePanelTimer(window: win.HWND) void {
            if (instance.panelDelay()) |delay| {
                _ = win.SetTimer(window, 1, @max(1, delay), null);
            } else {
                _ = win.KillTimer(window, 1);
            }
        }

        fn checkMouse(window: win.HWND) !void {
            var point: win.POINT = .{ .x = 320, .y = 300 };
            if (win.ClientToScreen(window, &point) == 0) return error.CoordinateSmokeFailed;
            const screen: win.LPARAM = (@as(win.LPARAM, point.y) << 16) | (point.x & 0xffff);
            const diameter = instance.diameter;
            _ = win.SendMessageW(window, win.WM_MOUSEWHEEL, 120 << 16, screen);
            if (instance.diameter != diameter + 1 or instance.pointer_x != 320 or instance.pointer_y != 300) return error.ScrollSmokeFailed;
            _ = win.SendMessageW(window, win.WM_MOUSEWHEEL, 0xff88 << 16, screen);
            if (instance.diameter != diameter or instance.pan_x != 0 or instance.pan_y != 0) return error.ScrollSmokeFailed;
            _ = win.SendMessageW(window, win.WM_MOUSEWHEEL, (120 << 16) | win.MK_CONTROL, screen);
            if (instance.zoom != 1.25 or instance.diameter != diameter) return error.ZoomSmokeFailed;
            _ = win.SendMessageW(window, win.WM_MOUSEWHEEL, (0xff88 << 16) | @as(win.WPARAM, win.MK_CONTROL), screen);
            if (instance.zoom != 1 or instance.diameter != diameter) return error.ZoomSmokeFailed;
            const start = (300 << 16) | 320;
            const end = (290 << 16) | 350;
            _ = win.SendMessageW(window, win.WM_MBUTTONDOWN, win.MK_CONTROL | win.MK_MBUTTON, start);
            _ = win.SendMessageW(window, win.WM_MOUSEMOVE, win.MK_CONTROL | win.MK_MBUTTON, end);
            if (!instance.panning or instance.radial_open or instance.pan_x != 30 or instance.pan_y != -10) return error.PanSmokeFailed;
            _ = win.SendMessageW(window, win.WM_MBUTTONUP, win.MK_CONTROL, start);
            if (instance.panning or instance.pan_x != 0 or instance.pan_y != 0) return error.PanSmokeFailed;
        }

        fn checkStroke(window: win.HWND) !void {
            const horizontal = @divTrunc(backbuffer_width, 2);
            const vertical = @divTrunc(backbuffer_height, 2);
            const start: win.LPARAM = (vertical << 16) | horizontal;
            const end = start + 32;
            const pixels = backbuffer_pixels orelse return error.PaintSmokeFailed;
            const index: usize = @intCast(vertical * backbuffer_width + horizontal);
            _ = win.GdiFlush();
            const before = pixels[index] & 0xffffff;
            _ = win.SendMessageW(window, win.WM_LBUTTONDOWN, 1, start);
            _ = win.GdiFlush();
            if (!instance.dragging or (pixels[index] & 0xffffff) == before) return error.StrokePreviewSmokeFailed;
            _ = win.SendMessageW(window, win.WM_MOUSEMOVE, 1, end);
            _ = win.SendMessageW(window, win.WM_LBUTTONUP, 0, end);
            if (instance.dragging or !instance.dirty) return error.StrokeCommitSmokeFailed;
            _ = win.SendMessageW(window, win.WM_RBUTTONDOWN, win.MK_RBUTTON, start);
            _ = win.GdiFlush();
            if (!instance.dragging or (pixels[index] & 0xffffff) != instance.other_color >> 8) return error.RightStrokePreviewFailed;
            _ = win.SendMessageW(window, win.WM_LBUTTONUP, win.MK_RBUTTON, start);
            if (!instance.dragging) return error.WrongButtonCommitted;
            _ = win.SendMessageW(window, win.WM_RBUTTONUP, 0, end);
            if (instance.dragging or win.GetCapture() == window) return error.RightStrokeCommitFailed;
            const previous = instance.tool;
            _ = win.SendMessageW(window, win.WM_KEYDOWN, 'U', 0);
            if (instance.tool != .tone) return error.ToneShortcutFailed;
            _ = win.SendMessageW(window, win.WM_RBUTTONDOWN, win.MK_RBUTTON, start);
            _ = win.GdiFlush();
            if (!instance.dragging or (pixels[index] & 0xffffff) >= instance.other_color >> 8) return error.BurnPreviewFailed;
            _ = win.SendMessageW(window, win.WM_RBUTTONUP, 0, start);
            instance.tool = previous;
        }

        fn procedure(window: win.HWND, message: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) callconv(.winapi) win.LRESULT {
            var present_stroke_start = false;
            switch (message) {
                win.WM_GETOBJECT => {
                    if (@as(i32, @truncate(lparam)) == win.OBJID_CLIENT) return Access.getObject(wparam);
                    return win.DefWindowProcW(window, message, wparam, lparam);
                },
                win.WM_SETFOCUS => Access.notify(true),
                win.WM_CLOSE => {
                    instance.close();
                    if (instance.quit) _ = win.DestroyWindow(window) else _ = win.InvalidateRect(window, null, 0);
                    return 0;
                },
                win.WM_DESTROY => {
                    Access.detach();
                    releaseBackbuffer();
                    win.PostQuitMessage(0);
                    return 0;
                },
                win.WM_ERASEBKGND => return 1,
                win.WM_DPICHANGED => {
                    window_dpi = @intCast(wparam & 0xffff);
                    const suggested: *win.RECT = @ptrFromInt(@as(usize, @bitCast(lparam)));
                    _ = win.SetWindowPos(window, null, suggested.left, suggested.top, suggested.right - suggested.left, suggested.bottom - suggested.top, win.SWP_NOZORDER | win.SWP_NOACTIVATE);
                    _ = win.InvalidateRect(window, null, 0);
                    return 0;
                },
                win.WM_GETMINMAXINFO => {
                    const info: *win.MINMAXINFO = @ptrFromInt(@as(usize, @bitCast(lparam)));
                    var rect: win.RECT = .{ .left = 0, .top = 0, .right = input.physical(ui.min_window_width, window_dpi), .bottom = input.physical(ui.min_window_height, window_dpi) };
                    _ = win.AdjustWindowRectExForDpi(&rect, win.WS_OVERLAPPEDWINDOW, 0, 0, window_dpi);
                    info.ptMinTrackSize.x = rect.right - rect.left;
                    info.ptMinTrackSize.y = rect.bottom - rect.top;
                    return 0;
                },
                win.WM_PAINT => {
                    var paint: win.PAINTSTRUCT = undefined;
                    const dc = win.BeginPaint(window, &paint);
                    defer _ = win.EndPaint(window, &paint);
                    var rect: win.RECT = undefined;
                    _ = win.GetClientRect(window, &rect);
                    if (rect.right <= 0 or rect.bottom <= 0) return 0;
                    const width = @max(1, input.logical(rect.right, window_dpi));
                    const height = @max(1, input.logical(rect.bottom, window_dpi));
                    if (!ensureBackbuffer(dc, width, height)) return 0;
                    const previous_font = if (font != null) win.SelectObject(backbuffer_dc, font) else null;
                    defer {
                        if (previous_font) |selected| _ = win.SelectObject(backbuffer_dc, selected);
                    }
                    instance.draw(Canvas{ .dc = backbuffer_dc, .width = width, .height = height, .pixels = backbuffer_pixels });
                    _ = win.SetStretchBltMode(dc, win.HALFTONE);
                    _ = win.StretchBlt(dc, 0, 0, rect.right, rect.bottom, backbuffer_dc, 0, 0, width, height, win.SRCCOPY);
                    painted = true;
                    return 0;
                },
                win.WM_LBUTTONDOWN => {
                    if (@as(usize, @bitCast(win.GetMessageExtraInfo())) & 0xffffff00 == 0xff515700) return 0;
                    if (instance.dialog == .none) {
                        const was_dragging = instance.dragging;
                        instance.pointerDown(wparam & win.MK_CONTROL != 0, coordinate(lparam, 0), coordinate(lparam, 16));
                        present_stroke_start = !was_dragging and instance.dragging and instance.tool.freehand();
                    } else {
                        const dc = win.GetDC(window);
                        defer _ = win.ReleaseDC(window, dc);
                        const previous = if (font != null) win.SelectObject(dc, font) else null;
                        defer if (previous != null) {
                            _ = win.SelectObject(dc, previous);
                        };
                        instance.dialogClick(Canvas{ .dc = dc, .width = instance.viewport_width, .height = instance.viewport_height }, coordinate(lparam, 0), coordinate(lparam, 16));
                    }
                },
                win.WM_MOUSEMOVE => {
                    if (@as(usize, @bitCast(win.GetMessageExtraInfo())) & 0xffffff00 == 0xff515700) return 0;
                    if (!tracking_leave) {
                        var tracking: win.TRACKMOUSEEVENT = .{ .cbSize = @sizeOf(win.TRACKMOUSEEVENT), .dwFlags = win.TME_LEAVE, .hwndTrack = window, .dwHoverTime = 0 };
                        tracking_leave = win.TrackMouseEvent(&tracking) != 0;
                    }
                    instance.pointerMotion(wparam & win.MK_CONTROL != 0, coordinate(lparam, 0), coordinate(lparam, 16));
                },
                win.WM_MOUSEWHEEL => {
                    var point: win.POINT = .{ .x = rawCoordinate(lparam, 0), .y = rawCoordinate(lparam, 16) };
                    if (win.ScreenToClient(window, &point) == 0) return 0;
                    const delta: i16 = @bitCast(@as(u16, @truncate(wparam >> 16)));
                    instance.scrollWithControl(wparam & win.MK_CONTROL != 0, delta, input.logical(point.x, window_dpi), input.logical(point.y, window_dpi));
                },
                win.WM_MOUSELEAVE => {
                    tracking_leave = false;
                    instance.pointerLeft();
                },
                win.WM_TIMER => if (wparam == 1) {
                    if (instance.expirePanel()) _ = win.InvalidateRect(window, null, 0);
                    updatePanelTimer(window);
                    return 0;
                },
                win.WM_LBUTTONUP => {
                    if (@as(usize, @bitCast(win.GetMessageExtraInfo())) & 0xffffff00 == 0xff515700) return 0;
                    instance.up(coordinate(lparam, 0), coordinate(lparam, 16));
                },
                win.WM_RBUTTONDOWN => {
                    if (@as(usize, @bitCast(win.GetMessageExtraInfo())) & 0xffffff00 == 0xff515700) return 0;
                    const was_dragging = instance.dragging;
                    instance.rightDown(wparam & win.MK_CONTROL != 0, coordinate(lparam, 0), coordinate(lparam, 16));
                    present_stroke_start = !was_dragging and instance.dragging and instance.tool.freehand();
                },
                win.WM_RBUTTONUP => {
                    if (@as(usize, @bitCast(win.GetMessageExtraInfo())) & 0xffffff00 == 0xff515700) return 0;
                    instance.buttonUp(true, coordinate(lparam, 0), coordinate(lparam, 16));
                },
                win.WM_POINTERDOWN, win.WM_POINTERUPDATE, win.WM_POINTERUP => {
                    var pen: win.POINTER_PEN_INFO = undefined;
                    if (win.GetPointerPenInfo(@intCast(wparam & 0xffff), &pen) == 0) return win.DefWindowProcW(window, message, wparam, lparam);
                    var point = pen.pointerInfo.ptPixelLocation;
                    if (win.ScreenToClient(window, &point) == 0) return 0;
                    const x = input.logical(point.x, window_dpi);
                    const y = input.logical(point.y, window_dpi);
                    const pressure = input.pressure(pen.pressure, pen.penMask & win.PEN_MASK_PRESSURE != 0);
                    const control = win.GetKeyState(win.VK_CONTROL) < 0;
                    if (pen.pointerInfo.pointerFlags & win.POINTER_FLAG_CANCELED != 0) {
                        instance.cancelStroke();
                    } else if (message == win.WM_POINTERDOWN) {
                        instance.tabletDown(control, pen.penFlags & win.PEN_FLAG_BARREL != 0, pen.penFlags & (win.PEN_FLAG_ERASER | win.PEN_FLAG_INVERTED) != 0, pressure, x, y);
                        present_stroke_start = instance.dragging;
                    } else if (message == win.WM_POINTERUP) instance.tabletUp(x, y) else instance.tabletMove(control, pressure, x, y);
                },
                win.WM_MBUTTONDOWN => instance.middleDown(wparam & win.MK_CONTROL != 0, coordinate(lparam, 0), coordinate(lparam, 16)),
                win.WM_MBUTTONUP => instance.middleUp(wparam & win.MK_CONTROL != 0, coordinate(lparam, 0), coordinate(lparam, 16)),
                win.WM_XBUTTONDOWN, win.WM_XBUTTONUP => {
                    const back = (wparam >> 16) & 0xffff == win.XBUTTON1;
                    if (message == win.WM_XBUTTONDOWN) {
                        instance.radialDown(if (back) .back else .forward, coordinate(lparam, 0), coordinate(lparam, 16));
                    } else {
                        instance.radialUp(if (back) .back else .forward, coordinate(lparam, 0), coordinate(lparam, 16));
                    }
                },
                win.WM_SIZE => instance.resize(dimension(lparam, 0), dimension(lparam, 16)),
                win.WM_KILLFOCUS, win.WM_CANCELMODE, win.WM_CAPTURECHANGED => instance.cancelStroke(),
                win.WM_SYSKEYDOWN, win.WM_SYSKEYUP, win.WM_KEYUP => {
                    if (message == win.WM_KEYUP and wparam == win.VK_CONTROL and instance.panning) {
                        instance.panning = false;
                    } else {
                        if (wparam != win.VK_F10 or (lparam & (1 << 29)) != 0) return win.DefWindowProcW(window, message, wparam, lparam);
                        if (message == win.WM_SYSKEYDOWN and (lparam & (1 << 30)) == 0) instance.key(0x70, false);
                    }
                },
                win.WM_KEYDOWN => {
                    if (wparam == win.VK_F10 and (lparam & (1 << 30)) != 0) return 0;
                    const key: u32 = switch (wparam) {
                        win.VK_LEFT => 0x100,
                        win.VK_RIGHT => 0x101,
                        win.VK_UP => 0x102,
                        win.VK_DOWN => 0x103,
                        win.VK_OEM_4 => '[',
                        win.VK_OEM_6 => ']',
                        win.VK_OEM_PLUS => '+',
                        win.VK_OEM_MINUS => '-',
                        win.VK_F10 => 0x70,
                        win.VK_F8 => 0x108,
                        else => @intCast(wparam),
                    };
                    const control = win.GetKeyState(win.VK_CONTROL) < 0;
                    if (control and (key == 'C' or key == 'V' or key == 'S') and lparam & (1 << 30) != 0) return 0;
                    if (control and key == 'V' and instance.dialog == .market and instance.market.editing()) {
                        pasteToken(window, &instance.market);
                    } else if (control and key == 'C' and instance.clipboardReady()) {
                        if (instance.copyImage()) |png| instance.status_key = if (copyImage(window, png)) .status_copied else .clipboard_failed;
                    } else if (control and key == 'V' and instance.clipboardReady()) {
                        pasteImage(window, instance);
                    } else instance.keyWithShift(key, control, win.GetKeyState(win.VK_SHIFT) < 0);
                },
                win.WM_CHAR => {
                    const unit: u16 = @truncate(wparam);
                    if (unit >= 0xd800 and unit <= 0xdbff) {
                        high_surrogate = unit;
                    } else {
                        if (unit >= 0xdc00 and unit <= 0xdfff) {
                            if (high_surrogate) |high| instance.character(0x10000 + (@as(u32, high) - 0xd800) * 1024 + unit - 0xdc00);
                        } else instance.character(unit);
                        high_surrogate = null;
                    }
                },
                else => return win.DefWindowProcW(window, message, wparam, lparam),
            }
            if (instance.pressed_control != null or instance.layer_drag != null or instance.dragging or instance.panning or instance.color_drag != null or (instance.radial_open and instance.radial_keyboard == null)) {
                if (win.GetCapture() != window) _ = win.SetCapture(window);
            } else if (win.GetCapture() == window) _ = win.ReleaseCapture();
            updatePanelTimer(window);
            switch (message) {
                win.WM_KEYDOWN, win.WM_LBUTTONDOWN, win.WM_LBUTTONUP, win.WM_RBUTTONDOWN, win.WM_POINTERDOWN, win.WM_POINTERUP => Access.notify(false),
                else => {},
            }
            if (instance.quit) {
                _ = win.DestroyWindow(window);
            } else {
                _ = win.InvalidateRect(window, null, 0);
                if (present_stroke_start or (message == win.WM_LBUTTONDOWN and instance.pressed_control != null)) _ = win.UpdateWindow(window);
            }
            return if (message == win.WM_XBUTTONDOWN or message == win.WM_XBUTTONUP) 1 else 0;
        }
    };
    Handler.instance = app;
    Handler.painted = false;
    var font_family: [97]u16 = undefined;
    const family = if (app.extensions.font) |*style| style.family[0..style.family_length] else "Segoe UI";
    const font_length = try std.unicode.utf8ToUtf16Le(&font_family, family);
    const font_height: i32 = if (app.extensions.font) |style| -@as(i32, style.pixel_height) else -15;
    const font_weight: i32 = if (app.extensions.font) |style| style.weight else win.FW_NORMAL;
    font_family[font_length] = 0;
    const italic = @as(u8, @intFromBool(app.extensions.font != null and app.extensions.font.?.italic != 0));
    Handler.font = win.CreateFontW(font_height, 0, 0, 0, font_weight, italic, 0, 0, win.DEFAULT_CHARSET, win.OUT_DEFAULT_PRECIS, win.CLIP_DEFAULT_PRECIS, win.CLEARTYPE_QUALITY, win.DEFAULT_PITCH, @ptrCast(&font_family));
    if (Handler.font == null) Handler.font = win.CreateFontW(-15, 0, 0, 0, win.FW_NORMAL, 0, 0, 0, win.DEFAULT_CHARSET, win.OUT_DEFAULT_PRECIS, win.CLIP_DEFAULT_PRECIS, win.CLEARTYPE_QUALITY, win.DEFAULT_PITCH, std.unicode.utf8ToUtf16LeStringLiteral("Segoe UI"));
    defer if (Handler.font != null) {
        _ = win.DeleteObject(Handler.font);
    };
    const module = win.GetModuleHandleW(null);
    var class: win.WNDCLASSW = std.mem.zeroes(win.WNDCLASSW);
    const name = std.unicode.utf8ToUtf16LeStringLiteral("PaintZNative");
    class.lpfnWndProc = Handler.procedure;
    class.hInstance = module;
    class.lpszClassName = name;
    class.hCursor = win.LoadCursorW(null, @ptrFromInt(32512));
    class.hIcon = win.LoadIconW(module, @ptrFromInt(100));
    if (win.RegisterClassW(&class) == 0) return error.RegisterWindowFailed;
    defer _ = win.UnregisterClassW(name, module);
    var title_buffer: [512]u16 = undefined;
    const title_length = std.unicode.utf8ToUtf16Le(title_buffer[0 .. title_buffer.len - 1], app.text(.window_title)) catch
        try std.unicode.utf8ToUtf16Le(title_buffer[0 .. title_buffer.len - 1], @import("localization.zig").english(.window_title));
    title_buffer[title_length] = 0;
    const window = win.CreateWindowExW(0, name, @ptrCast(&title_buffer), win.WS_OVERLAPPEDWINDOW, win.CW_USEDEFAULT, win.CW_USEDEFAULT, 1100, 820, null, null, module, null) orelse return error.CreateWindowFailed;
    window_dpi = if (smoke) 96 else @max(96, win.GetDpiForWindow(window));
    if (initialized) Access.attach(window, app, Handler.font, &window_dpi);
    defer Access.detach();
    const dark: win.BOOL = 1;
    if (win.DwmSetWindowAttribute(window, 20, &dark, @sizeOf(win.BOOL)) != 0) _ = win.DwmSetWindowAttribute(window, 19, &dark, @sizeOf(win.BOOL));
    const caption = Canvas.nativeColor(ui.color.rail);
    _ = win.DwmSetWindowAttribute(window, 35, &caption, @sizeOf(u32));
    _ = win.ShowWindow(window, if (smoke) win.SW_SHOWNOACTIVATE else win.SW_SHOW);
    _ = win.InvalidateRect(window, null, 0);
    _ = win.UpdateWindow(window);
    if (smoke) {
        defer _ = win.DestroyWindow(window);
        if (!Handler.painted) return error.PaintSmokeFailed;
        if (app.dialog != .market) return error.MarketSmokeFailed;
        _ = win.SendMessageW(window, win.WM_KEYDOWN, win.VK_ESCAPE, 0);
        _ = win.SendMessageW(window, win.WM_KEYDOWN, win.VK_TAB, 0);
        try access.checkFocus(window);
        const button_point = (20 << 16) | 24;
        Handler.painted = false;
        _ = win.SendMessageW(window, win.WM_LBUTTONDOWN, win.MK_LBUTTON, button_point);
        if (!Handler.painted or app.pressed_control == null or win.GetCapture() != window) return error.ButtonPressFailed;
        _ = win.SendMessageW(window, win.WM_LBUTTONUP, 0, button_point);
        if (app.pressed_control != null or win.GetCapture() == window) return error.ButtonReleaseFailed;
        _ = win.SendMessageW(window, win.WM_KEYDOWN, win.VK_ESCAPE, 0);
        try Handler.checkMouse(window);
        try Handler.checkStroke(window);
        _ = win.SendMessageW(window, win.WM_MOUSEMOVE, 0, @divTrunc(app.viewport_width, 2));
        if (app.panel != .none) return error.EdgeRecallSmokeFailed;
        const tools = try app.panelButton(.tools);
        _ = win.SendMessageW(window, win.WM_MOUSEMOVE, 0, ((tools.top + 4) << 16) | (tools.left + 4));
        _ = win.UpdateWindow(window);
        if (app.panel != .tools) return error.BrushCaseSmokeFailed;
        const layers = try app.panelButton(.layers);
        _ = win.SendMessageW(window, win.WM_MOUSEMOVE, 0, ((layers.top + 4) << 16) | (layers.left + 4));
        _ = win.UpdateWindow(window);
        if (app.panel != .layers) return error.LayerListSmokeFailed;
        _ = win.SendMessageW(window, win.WM_KEYDOWN, win.VK_ESCAPE, 0);
        _ = win.SendMessageW(window, win.WM_KEYDOWN, 'T', 0);
        for ([_]i32{ 6, 7 }) |column| {
            const point = ((app.viewport_height - 26 - 116 + 60) << 16) | (12 + @divTrunc(app.viewport_width - 12, 8) * column);
            _ = win.SendMessageW(window, win.WM_LBUTTONDOWN, win.MK_LBUTTON, point);
            _ = win.SendMessageW(window, win.WM_LBUTTONUP, 0, point);
            _ = win.UpdateWindow(window);
            if (app.dialog != .export_gif and app.dialog != .export_mp4) return error.ExportSmokeFailed;
            _ = win.SendMessageW(window, win.WM_KEYDOWN, win.VK_ESCAPE, 0);
        }
        _ = win.SendMessageW(window, win.WM_KEYDOWN, 'T', 0);
        var minimum: win.RECT = .{ .left = 0, .top = 0, .right = ui.min_window_width, .bottom = ui.min_window_height };
        _ = win.AdjustWindowRectEx(&minimum, win.WS_OVERLAPPEDWINDOW, 0, 0);
        if (win.SetWindowPos(window, null, 0, 0, minimum.right - minimum.left, minimum.bottom - minimum.top, win.SWP_NOMOVE | win.SWP_NOZORDER | win.SWP_NOACTIVATE) == 0) return error.ResizeSmokeFailed;
        _ = win.UpdateWindow(window);
        if (Handler.backbuffer_width != ui.min_window_width or Handler.backbuffer_height != ui.min_window_height) return error.ResizeSmokeFailed;
        _ = win.SendMessageW(window, win.WM_KEYDOWN, 'P', 0);
        if (Handler.instance.tool != .pencil) return error.PencilSmokeFailed;
        try Handler.checkStroke(window);
        return;
    }
    var message: win.MSG = undefined;
    while (true) {
        const result = win.GetMessageW(&message, null, 0, 0);
        if (result < 0) return error.MessageFailed;
        if (result == 0) break;
        _ = win.TranslateMessage(&message);
        _ = win.DispatchMessageW(&message);
    }
}

test "Windows image formats keep transparent pixels and tolerate clipboard padding" {
    const core = @import("paintz");
    const heap = std.testing.allocator;
    var source = try core.Surface.init(heap, 3, 2);
    defer source.deinit();
    const pixel = core.Color.rgba(17, 91, 201, 105);
    try source.set(1, 1, pixel);
    const original = try codec.encodeBmp(heap, source);
    defer heap.free(original);
    const rebuilt = try bitmapFile(original[14..]);
    defer clipboard_allocator.free(rebuilt);
    var decoded = try codec.decodeBmp(heap, rebuilt);
    defer decoded.deinit();
    try std.testing.expectEqual(pixel, decoded.get(1, 1));
    try std.testing.expectEqual(core.Color.transparent, decoded.get(0, 0));
    try std.testing.expectError(error.InvalidBmp, bitmapFile(original[14..35]));
    const png = try codec.encodePng(heap, source);
    defer heap.free(png);
    const padded = try std.mem.concat(heap, u8, &.{ png, &.{ 0, 0, 0 } });
    defer heap.free(padded);
    try std.testing.expectEqualSlices(u8, png, pngStream(padded));
}
