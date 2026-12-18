using System.Runtime.InteropServices;

namespace TVTouch.Host.Injection.MacOS;

/// <summary>CGPoint (CGFloat = double trên 64-bit).</summary>
[StructLayout(LayoutKind.Sequential)]
internal struct CGPoint
{
    public double X;
    public double Y;
    public CGPoint(double x, double y) { X = x; Y = y; }
}

/// <summary>
/// P/Invoke CoreGraphics / CoreFoundation / ApplicationServices (mỏng; logic nằm ở Host.Core.MouseEmulator).
/// Source: https://developer.apple.com/documentation/coregraphics/cgevent
/// Source: https://developer.apple.com/documentation/coregraphics/1454356-cgeventcreatemouseevent
/// Source: https://developer.apple.com/documentation/coregraphics/1541327-cgeventcreatescrollwheelevent2
/// Source: https://developer.apple.com/documentation/coregraphics/1456564-cgeventcreatekeyboardevent
/// Source: https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions
/// </summary>
internal static class CG
{
    private const string CoreGraphics = "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics";
    private const string CoreFoundation = "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation";
    private const string ApplicationServices = "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices";

    // CGEventType — Source: https://developer.apple.com/documentation/coregraphics/cgeventtype
    public const uint kCGEventLeftMouseDown = 1, kCGEventLeftMouseUp = 2, kCGEventRightMouseDown = 3, kCGEventRightMouseUp = 4,
        kCGEventMouseMoved = 5, kCGEventLeftMouseDragged = 6;
    // CGMouseButton
    public const uint kCGMouseButtonLeft = 0, kCGMouseButtonRight = 1;
    // CGEventTapLocation
    public const uint kCGHIDEventTap = 0;
    // CGEventSourceStateID
    public const int kCGEventSourceStateHIDSystemState = 1;
    // CGScrollEventUnit
    public const uint kCGScrollEventUnitPixel = 0;
    // CGEventField — Source: https://developer.apple.com/documentation/coregraphics/cgeventfield
    public const uint kCGMouseEventClickState = 1;
    public const uint kCGScrollWheelEventIsContinuous = 88;
    public const uint kCGScrollWheelEventScrollPhase = 99;
    public const uint kCGScrollWheelEventMomentumPhase = 123;
    // CGScrollPhase — Source: https://developer.apple.com/documentation/coregraphics/cgscrollphase
    public const long kCGScrollPhaseBegan = 1, kCGScrollPhaseChanged = 2, kCGScrollPhaseEnded = 4;
    // CGEventFlags — Source: https://developer.apple.com/documentation/coregraphics/cgeventflags
    public const ulong kCGEventFlagMaskShift = 0x20000, kCGEventFlagMaskControl = 0x40000,
        kCGEventFlagMaskAlternate = 0x80000, kCGEventFlagMaskCommand = 0x100000;

    [DllImport(CoreGraphics)]
    public static extern IntPtr CGEventSourceCreate(int stateId);

    [DllImport(CoreGraphics)]
    public static extern IntPtr CGEventCreateMouseEvent(IntPtr source, uint mouseType, CGPoint mouseCursorPosition, uint mouseButton);

    [DllImport(CoreGraphics)]
    public static extern IntPtr CGEventCreateScrollWheelEvent2(IntPtr source, uint units, uint wheelCount, int wheel1, int wheel2, int wheel3);

    [DllImport(CoreGraphics)]
    public static extern IntPtr CGEventCreateKeyboardEvent(IntPtr source, ushort virtualKey, [MarshalAs(UnmanagedType.U1)] bool keyDown);

    [DllImport(CoreGraphics)]
    public static extern void CGEventSetIntegerValueField(IntPtr evt, uint field, long value);

    [DllImport(CoreGraphics)]
    public static extern void CGEventSetFlags(IntPtr evt, ulong flags);

    [DllImport(CoreGraphics)]
    public static extern void CGEventPost(uint tap, IntPtr evt);

    [DllImport(CoreFoundation)]
    public static extern void CFRelease(IntPtr cf);

    [DllImport(CoreFoundation)]
    public static extern IntPtr CFDictionaryCreate(IntPtr allocator, IntPtr[] keys, IntPtr[] values, nint numValues, IntPtr keyCallBacks, IntPtr valueCallBacks);

    [DllImport(ApplicationServices)]
    [return: MarshalAs(UnmanagedType.U1)]
    public static extern bool AXIsProcessTrustedWithOptions(IntPtr options);

    [DllImport(ApplicationServices)]
    [return: MarshalAs(UnmanagedType.U1)]
    public static extern bool AXIsProcessTrusted();

    /// <summary>Đọc biến toàn cục kiểu con trỏ được framework xuất (ví dụ kCFBooleanTrue).</summary>
    public static IntPtr ReadExportedPointer(string library, string symbol)
    {
        var lib = NativeLibrary.Load(library);
        return Marshal.ReadIntPtr(NativeLibrary.GetExport(lib, symbol));
    }

    /// <summary>Địa chỉ của biến toàn cục (ví dụ kCFTypeDictionaryKeyCallBacks là struct, truyền địa chỉ).</summary>
    public static IntPtr ExportAddress(string library, string symbol) => NativeLibrary.GetExport(NativeLibrary.Load(library), symbol);

    public static string CoreFoundationPath => CoreFoundation;
    public static string ApplicationServicesPath => ApplicationServices;
}
