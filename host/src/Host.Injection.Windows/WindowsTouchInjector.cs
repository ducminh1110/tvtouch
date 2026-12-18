using System.Runtime.InteropServices;
using Serilog;
using TVTouch.Host.Core.Injection;

namespace TVTouch.Host.Injection.Windows;

/// <summary>
/// Tạo chạm đa điểm thật bằng <c>InjectTouchInput</c> (Windows 8+). Con trỏ lơ lửng bằng SendInput.
/// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-injecttouchinput
/// </summary>
public sealed class WindowsTouchInjector : ITouchInjector
{
    private readonly TouchFrameBuilder _builder = new();
    private readonly object _lock = new();
    private InjectorContext? _context;
    private bool _initialized;
    private bool _timerPeriod;

    /// <inheritdoc />
    public string Name => "windows-injecttouchinput";

    /// <inheritdoc />
    public InjectorCapabilities Capabilities => InjectorCapabilities.MultiTouch | InjectorCapabilities.HoverCursor | InjectorCapabilities.Cancel;

    /// <summary>Số lần tiêm thất bại.</summary>
    public long Failures { get; private set; }

    /// <inheritdoc />
    public bool Initialize(InjectorContext context)
    {
        _context = context;
        if (!OperatingSystem.IsWindows()) return false;
        // Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-initializetouchinjection
        if (!Win32.InitializeTouchInjection(TouchFrameBuilder.MaxContacts, Win32.TOUCH_FEEDBACK_DEFAULT))
        {
            Log.Error("InitializeTouchInjection failed: error {Error}", Marshal.GetLastWin32Error());
            return false;
        }
        // Độ phân giải bộ định thời 1 ms cho vòng 16 ms (spec 10.3.1); bỏ qua nếu lỗi.
        try { _timerPeriod = Win32.timeBeginPeriod(1) == 0; } catch { }
        UpdateBounds();
        _initialized = true;
        Log.Information("Windows touch injection initialised (max {Max} contacts)", TouchFrameBuilder.MaxContacts);
        return true;
    }

    /// <inheritdoc />
    public void UpdateContext(InjectorContext context)
    {
        lock (_lock)
        {
            _context = context;
            UpdateBounds();
            // WM_DISPLAYCHANGE huỷ mọi điểm đang tiêm ⇒ quên trạng thái để lần sau bắt đầu bằng DOWN.
            _builder.Reset();
        }
    }

    private void UpdateBounds()
    {
        var vd = VirtualDesktop.Get(_context?.Display);
        _builder.Bounds = (vd.Left, vd.Top, vd.Left + vd.Width, vd.Top + vd.Height);
    }

    /// <inheritdoc />
    public void Inject(IReadOnlyList<TouchContact> contacts)
    {
        if (!_initialized) return;
        lock (_lock)
        {
            var frame = _builder.Build(contacts);
            if (frame.Length == 0) return;
            if (Win32.InjectTouchInput((uint)frame.Length, frame)) return;
            int err = Marshal.GetLastWin32Error();
            if (err == Win32.ERROR_NOT_READY)
            {
                // Lời gọi cách nhau < 0.1 ms: thử lại cùng khung (theo tài liệu).
                Thread.SpinWait(2000);
                if (Win32.InjectTouchInput((uint)frame.Length, frame)) return;
                err = Marshal.GetLastWin32Error();
            }
            Failures++;
            if (err == Win32.ERROR_INVALID_PARAMETER) _builder.Reset(); // hệ thống đã huỷ mọi điểm
            Log.Warning("InjectTouchInput failed: error {Error} ({Count} contacts)", err, frame.Length);
        }
    }

    /// <inheritdoc />
    public void MoveCursor(double x, double y)
    {
        if (!OperatingSystem.IsWindows()) return;
        var (dx, dy) = VirtualDesktop.Normalize(x, y, VirtualDesktop.Get(_context?.Display));
        SendInputHelper.Send(SendInputHelper.Mouse(dx, dy, 0,
            Win32.MOUSEEVENTF_MOVE | Win32.MOUSEEVENTF_ABSOLUTE | Win32.MOUSEEVENTF_VIRTUALDESK));
    }

    /// <inheritdoc />
    public void Dispose()
    {
        lock (_lock)
        {
            if (_initialized && _builder.ActiveCount > 0)
            {
                // Nhả mọi điểm còn giữ trước khi thoát.
                var frame = _builder.Build([]);
                for (int i = 0; i < frame.Length; i++) frame[i].pointerInfo.pointerFlags = Win32.POINTER_FLAG_UP | Win32.POINTER_FLAG_CANCELED;
                try { Win32.InjectTouchInput((uint)frame.Length, frame); } catch { }
                _builder.Reset();
            }
            if (_timerPeriod) { try { Win32.timeEndPeriod(1); } catch { } _timerPeriod = false; }
            _initialized = false;
        }
    }
}
