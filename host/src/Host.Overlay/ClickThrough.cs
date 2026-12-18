using System.Runtime.InteropServices;
using Avalonia.Controls;
using Serilog;

namespace TVTouch.Host.Overlay;

/// <summary>
/// Làm cửa sổ lớp phủ "xuyên chuột" + luôn trên cùng + không lấy focus (spec 6.5). Avalonia 11 không có API công khai
/// cho việc này (issue https://github.com/AvaloniaUI/Avalonia/issues/21584) nên gọi thẳng API nền tảng trên handle gốc.
/// Mọi nhánh đều best-effort: lỗi chỉ được log.
/// </summary>
public static class ClickThrough
{
    /// <summary>Áp dụng cho cửa sổ đã mở.</summary>
    public static void Apply(Window window)
    {
        try
        {
            var handle = window.TryGetPlatformHandle();
            if (handle is null) { Log.Warning("Overlay has no platform handle; click-through not applied"); return; }
            if (OperatingSystem.IsWindows()) ApplyWindows(handle.Handle);
            else if (OperatingSystem.IsMacOS()) ApplyMac(handle.Handle, handle.HandleDescriptor);
            else if (OperatingSystem.IsLinux()) ApplyX11(handle.Handle, handle.HandleDescriptor);
        }
        catch (Exception ex)
        {
            Log.Warning(ex, "Click-through could not be applied");
        }
    }

    // ---- Windows -----------------------------------------------------------------------------
    // Source: https://learn.microsoft.com/en-us/windows/win32/winmsg/extended-window-styles
    // Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setwindowlongptrw
    // Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setlayeredwindowattributes
    private const int GWL_EXSTYLE = -20;
    private const long WS_EX_TOPMOST = 0x00000008, WS_EX_TRANSPARENT = 0x00000020, WS_EX_TOOLWINDOW = 0x00000080,
        WS_EX_LAYERED = 0x00080000, WS_EX_NOACTIVATE = 0x08000000;
    private const uint LWA_ALPHA = 0x2;
    private static readonly IntPtr HWND_TOPMOST = new(-1);
    private const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10, SWP_FRAMECHANGED = 0x20;

    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW", SetLastError = true)]
    private static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW", SetLastError = true)]
    private static extern IntPtr SetWindowLongPtr(IntPtr hWnd, int nIndex, IntPtr dwNewLong);
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetLayeredWindowAttributes(IntPtr hwnd, uint crKey, byte bAlpha, uint dwFlags);
    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);

    private static void ApplyWindows(IntPtr hwnd)
    {
        long ex = GetWindowLongPtr(hwnd, GWL_EXSTYLE).ToInt64();
        bool wasLayered = (ex & WS_EX_LAYERED) != 0;
        ex |= WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW;
        SetWindowLongPtr(hwnd, GWL_EXSTYLE, new IntPtr(ex));
        // Cửa sổ chưa layered phải đặt alpha, nếu không sẽ không được vẽ. Cửa sổ đã layered (trong suốt theo pixel) giữ nguyên.
        if (!wasLayered) SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);
        SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_FRAMECHANGED);
        Log.Information("Overlay click-through (Win32 ex-style 0x{Style:x}, wasLayered={Layered})", ex, wasLayered);
    }

    // ---- macOS ------------------------------------------------------------------------------
    // Source: https://developer.apple.com/documentation/appkit/nswindow/ignoresmouseevents
    // Source: https://developer.apple.com/documentation/appkit/nswindow/level (NSScreenSaverWindowLevel = 1000)
    private const string ObjC = "/usr/lib/libobjc.A.dylib";
    [DllImport(ObjC)] private static extern IntPtr sel_registerName(string name);
    [DllImport(ObjC, EntryPoint = "objc_msgSend")] private static extern IntPtr objc_msgSend_ptr(IntPtr receiver, IntPtr selector);
    [DllImport(ObjC, EntryPoint = "objc_msgSend")] private static extern void objc_msgSend_bool(IntPtr receiver, IntPtr selector, [MarshalAs(UnmanagedType.U1)] bool value);
    [DllImport(ObjC, EntryPoint = "objc_msgSend")] private static extern void objc_msgSend_long(IntPtr receiver, IntPtr selector, nint value);

    private static void ApplyMac(IntPtr handle, string? descriptor)
    {
        IntPtr window = handle;
        if (descriptor == "NSView") window = objc_msgSend_ptr(handle, sel_registerName("window"));
        if (window == IntPtr.Zero) return;
        objc_msgSend_bool(window, sel_registerName("setIgnoresMouseEvents:"), true);
        objc_msgSend_long(window, sel_registerName("setLevel:"), 1000);
        Log.Information("Overlay click-through (NSWindow ignoresMouseEvents, level screenSaver)");
    }

    // ---- X11 ---------------------------------------------------------------------------------
    // Source: https://www.x.org/releases/current/doc/libXext/shapelib.html (XShapeCombineRectangles, ShapeInput = 2)
    private const int ShapeInput = 2, ShapeSet = 0, Unsorted = 0;
    [DllImport("libX11.so.6")] private static extern IntPtr XOpenDisplay(IntPtr name);
    [DllImport("libX11.so.6")] private static extern int XCloseDisplay(IntPtr display);
    [DllImport("libX11.so.6")] private static extern int XFlush(IntPtr display);
    [DllImport("libXext.so.6")]
    private static extern void XShapeCombineRectangles(IntPtr display, IntPtr window, int kind, int x, int y, IntPtr rects, int n, int op, int ordering);

    private static void ApplyX11(IntPtr window, string? descriptor)
    {
        if (descriptor is not null && descriptor != "XID") { Log.Information("Overlay handle {Desc}: click-through unsupported (Wayland?)", descriptor); return; }
        var display = XOpenDisplay(IntPtr.Zero);
        if (display == IntPtr.Zero) return;
        try
        {
            XShapeCombineRectangles(display, window, ShapeInput, 0, 0, IntPtr.Zero, 0, ShapeSet, Unsorted);
            XFlush(display);
            Log.Information("Overlay click-through (X11 empty input shape)");
        }
        finally { XCloseDisplay(display); }
    }
}
