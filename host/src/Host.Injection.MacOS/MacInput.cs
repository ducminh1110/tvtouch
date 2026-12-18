using Serilog;
using TVTouch.Host.Core.Injection;

namespace TVTouch.Host.Injection.MacOS;

/// <summary>Quyền Trợ năng (Accessibility) — bắt buộc để CGEventPost có tác dụng.</summary>
public static class MacAccessibility
{
    /// <summary>
    /// Kiểm tra quyền; <paramref name="prompt"/> = true ⇒ macOS hiện hộp thoại mở System Settings › Privacy &amp; Security › Accessibility.
    /// Source: https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions
    /// </summary>
    public static bool IsTrusted(bool prompt)
    {
        if (!OperatingSystem.IsMacOS()) return false;
        try
        {
            if (!prompt) return CG.AXIsProcessTrusted();
            var key = CG.ReadExportedPointer(CG.ApplicationServicesPath, "kAXTrustedCheckOptionPrompt");
            var yes = CG.ReadExportedPointer(CG.CoreFoundationPath, "kCFBooleanTrue");
            var dict = CG.CFDictionaryCreate(IntPtr.Zero, [key], [yes], 1,
                CG.ExportAddress(CG.CoreFoundationPath, "kCFTypeDictionaryKeyCallBacks"),
                CG.ExportAddress(CG.CoreFoundationPath, "kCFTypeDictionaryValueCallBacks"));
            try { return CG.AXIsProcessTrustedWithOptions(dict); }
            finally { if (dict != IntPtr.Zero) CG.CFRelease(dict); }
        }
        catch (Exception ex)
        {
            Log.Warning(ex, "Accessibility check failed");
            return false;
        }
    }
}

/// <summary>Quy đổi px vật lý (Avalonia Screens) sang điểm toạ độ toàn cục Quartz (gốc trên-trái màn chính).</summary>
public static class MacCoordinates
{
    /// <summary>
    /// pt = px / scale của màn chứa điểm. Avalonia trên macOS báo Bounds = khung NSScreen (pt) × backingScaleFactor,
    /// nên phép chia là chính xác cho màn đó. (Chưa kiểm chứng trên cấu hình nhiều màn khác tỉ lệ.)
    /// </summary>
    public static (double X, double Y) ToPoints(double px, double py, double scale)
    {
        if (scale <= 0) scale = 1;
        return (px / scale, py / scale);
    }
}

/// <summary>Chuột ảo qua CGEvent (chế độ chuột — macOS không có API tiêm chạm công khai).</summary>
public sealed class MacMouseOutput : IMouseOutput
{
    private IntPtr _source;
    private InjectorContext? _context;
    private bool _leftDown;

    /// <inheritdoc />
    public string Name => "macos-cgevent-mouse";

    /// <inheritdoc />
    public bool Initialize(InjectorContext context)
    {
        _context = context;
        if (!OperatingSystem.IsMacOS()) return false;
        if (!MacAccessibility.IsTrusted(prompt: true))
            Log.Warning("Accessibility permission not granted yet; events will be ignored by macOS until it is");
        _source = CG.CGEventSourceCreate(CG.kCGEventSourceStateHIDSystemState);
        return true;
    }

    /// <inheritdoc />
    public void UpdateContext(InjectorContext context) => _context = context;

    private CGPoint Pt(double x, double y)
    {
        var (px, py) = MacCoordinates.ToPoints(x, y, _context?.Display.Scale ?? 1);
        return new CGPoint(px, py);
    }

    private void PostMouse(uint type, double x, double y, uint button, long clickState = 0)
    {
        if (!OperatingSystem.IsMacOS()) return;
        var e = CG.CGEventCreateMouseEvent(_source, type, Pt(x, y), button);
        if (e == IntPtr.Zero) return;
        try
        {
            if (clickState > 0) CG.CGEventSetIntegerValueField(e, CG.kCGMouseEventClickState, clickState);
            CG.CGEventPost(CG.kCGHIDEventTap, e);
        }
        finally { CG.CFRelease(e); }
    }

    /// <inheritdoc />
    public void MoveTo(double x, double y, bool dragging)
        => PostMouse(dragging || _leftDown ? CG.kCGEventLeftMouseDragged : CG.kCGEventMouseMoved, x, y, CG.kCGMouseButtonLeft);

    /// <inheritdoc />
    public void ButtonDown(MouseButton button, double x, double y)
    {
        if (button == MouseButton.Left) _leftDown = true;
        PostMouse(button == MouseButton.Left ? CG.kCGEventLeftMouseDown : CG.kCGEventRightMouseDown, x, y,
            button == MouseButton.Left ? CG.kCGMouseButtonLeft : CG.kCGMouseButtonRight, 1);
    }

    /// <inheritdoc />
    public void ButtonUp(MouseButton button, double x, double y)
    {
        if (button == MouseButton.Left) _leftDown = false;
        PostMouse(button == MouseButton.Left ? CG.kCGEventLeftMouseUp : CG.kCGEventRightMouseUp, x, y,
            button == MouseButton.Left ? CG.kCGMouseButtonLeft : CG.kCGMouseButtonRight, 1);
    }

    /// <inheritdoc />
    public void Scroll(double dxPx, double dyPx, ScrollPhase phase)
    {
        if (!OperatingSystem.IsMacOS()) return;
        double s = _context?.Display.Scale ?? 1;
        var (wy, wx) = ScrollDeltas(dxPx, dyPx, s);
        var e = CG.CGEventCreateScrollWheelEvent2(_source, CG.kCGScrollEventUnitPixel, 2, wy, wx, 0);
        if (e == IntPtr.Zero) return;
        try
        {
            CG.CGEventSetIntegerValueField(e, CG.kCGScrollWheelEventIsContinuous, 1);
            CG.CGEventSetIntegerValueField(e, CG.kCGScrollWheelEventScrollPhase, PhaseValue(phase));
            CG.CGEventSetIntegerValueField(e, CG.kCGScrollWheelEventMomentumPhase, 0);
            CG.CGEventPost(CG.kCGHIDEventTap, e);
        }
        finally { CG.CFRelease(e); }
    }

    /// <summary>
    /// px ngón → (wheel1 dọc, wheel2 ngang) theo điểm. Giá trị dương wheel1 = nội dung đi xuống (cuộn lên),
    /// tức theo ngón đi xuống (spec 6.4 "nội dung theo ngón"). Chưa kiểm chứng tương tác với "Natural scrolling".
    /// </summary>
    public static (int Wheel1, int Wheel2) ScrollDeltas(double dxPx, double dyPx, double scale)
    {
        if (scale <= 0) scale = 1;
        return ((int)Math.Round(dyPx / scale), (int)Math.Round(dxPx / scale));
    }

    /// <summary>ScrollPhase → kCGScrollPhase*.</summary>
    public static long PhaseValue(ScrollPhase p) => p switch
    {
        ScrollPhase.Began => CG.kCGScrollPhaseBegan,
        ScrollPhase.Changed => CG.kCGScrollPhaseChanged,
        _ => CG.kCGScrollPhaseEnded,
    };

    /// <inheritdoc />
    public void Dispose()
    {
        if (_source != IntPtr.Zero && OperatingSystem.IsMacOS()) CG.CFRelease(_source);
        _source = IntPtr.Zero;
    }
}

/// <summary>Bàn phím ảo qua CGEvent (Cmd+= / Cmd+- khi chụm, Ctrl+↑ Mission Control...).</summary>
public sealed class MacKeyboard : IKeyboardInjector
{
    private IntPtr _source;

    /// <inheritdoc />
    public string Name => "macos-cgevent-keyboard";

    /// <inheritdoc />
    public bool Initialize()
    {
        if (!OperatingSystem.IsMacOS()) return false;
        _source = CG.CGEventSourceCreate(CG.kCGEventSourceStateHIDSystemState);
        return true;
    }

    /// <inheritdoc />
    public void SendChord(KeyChord chord)
    {
        if (!OperatingSystem.IsMacOS() || KeyCode(chord.Key) is not { } code) return;
        ulong flags = Flags(chord.Modifiers);
        foreach (var down in new[] { true, false })
        {
            var e = CG.CGEventCreateKeyboardEvent(_source, code, down);
            if (e == IntPtr.Zero) continue;
            try
            {
                CG.CGEventSetFlags(e, flags);
                CG.CGEventPost(CG.kCGHIDEventTap, e);
            }
            finally { CG.CFRelease(e); }
        }
    }

    /// <summary>KeyModifiers → CGEventFlags.</summary>
    public static ulong Flags(KeyModifiers m)
    {
        ulong f = 0;
        if (m.HasFlag(KeyModifiers.Shift)) f |= CG.kCGEventFlagMaskShift;
        if (m.HasFlag(KeyModifiers.Ctrl)) f |= CG.kCGEventFlagMaskControl;
        if (m.HasFlag(KeyModifiers.Alt)) f |= CG.kCGEventFlagMaskAlternate;
        if (m.HasFlag(KeyModifiers.Meta)) f |= CG.kCGEventFlagMaskCommand;
        return f;
    }

    // kVK_* — Source: HIToolbox/Events.h (Carbon), "Virtual Keycodes" (bố cục ANSI)
    private static readonly ushort[] Letters =
    [
        0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E, // A..M
        0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06, // N..Z
    ];
    private static readonly ushort[] Digits = [0x1D, 0x12, 0x13, 0x14, 0x15, 0x17, 0x16, 0x1A, 0x1C, 0x19]; // 0..9
    private static readonly ushort[] FKeys = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F]; // F1..F12

    /// <summary>Key → kVK_*.</summary>
    public static ushort? KeyCode(Key key) => key switch
    {
        >= Key.A and <= Key.Z => Letters[key - Key.A],
        >= Key.D0 and <= Key.D9 => Digits[key - Key.D0],
        >= Key.F1 and <= Key.F12 => FKeys[key - Key.F1],
        Key.Tab => 0x30,
        Key.Enter => 0x24,
        Key.Escape => 0x35,
        Key.Space => 0x31,
        Key.Backspace => 0x33,
        Key.Delete => 0x75,
        Key.Up => 0x7E,
        Key.Down => 0x7D,
        Key.Left => 0x7B,
        Key.Right => 0x7C,
        Key.Home => 0x73,
        Key.End => 0x77,
        Key.PageUp => 0x74,
        Key.PageDown => 0x79,
        Key.Equal => 0x18,
        Key.Minus => 0x1B,
        _ => null,
    };

    /// <inheritdoc />
    public void Dispose()
    {
        if (_source != IntPtr.Zero && OperatingSystem.IsMacOS()) CG.CFRelease(_source);
        _source = IntPtr.Zero;
    }
}
