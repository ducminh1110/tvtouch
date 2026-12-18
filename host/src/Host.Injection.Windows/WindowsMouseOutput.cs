using TVTouch.Host.Core.Injection;

namespace TVTouch.Host.Injection.Windows;

/// <summary>
/// Đầu ra chuột (chế độ chuột) bằng SendInput: di chuyển tuyệt đối trên desktop ảo, nút trái/phải, cuộn bánh xe
/// độ phân giải cao (giá trị &lt; WHEEL_DELTA được phép).
/// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-mouseinput
/// </summary>
public sealed class WindowsMouseOutput : IMouseOutput
{
    /// <summary>Số px ngón tương ứng một nấc WHEEL_DELTA (≈3 dòng ≈ 60 px ở 100%).</summary>
    public const double PixelsPerNotch = 60;

    private InjectorContext? _context;
    private double _wheelAcc, _hwheelAcc;

    /// <inheritdoc />
    public string Name => "windows-sendinput-mouse";

    /// <inheritdoc />
    public bool Initialize(InjectorContext context) { _context = context; return OperatingSystem.IsWindows(); }

    /// <inheritdoc />
    public void UpdateContext(InjectorContext context) => _context = context;

    private INPUT Move(double x, double y, uint extra = 0)
    {
        var (dx, dy) = VirtualDesktop.Normalize(x, y, VirtualDesktop.Get(_context?.Display));
        return SendInputHelper.Mouse(dx, dy, 0, Win32.MOUSEEVENTF_MOVE | Win32.MOUSEEVENTF_ABSOLUTE | Win32.MOUSEEVENTF_VIRTUALDESK | extra);
    }

    /// <inheritdoc />
    public void MoveTo(double x, double y, bool dragging) => SendInputHelper.Send(Move(x, y));

    /// <inheritdoc />
    public void ButtonDown(MouseButton button, double x, double y)
        => SendInputHelper.Send(Move(x, y), SendInputHelper.Mouse(0, 0, 0, button == MouseButton.Left ? Win32.MOUSEEVENTF_LEFTDOWN : Win32.MOUSEEVENTF_RIGHTDOWN));

    /// <inheritdoc />
    public void ButtonUp(MouseButton button, double x, double y)
        => SendInputHelper.Send(Move(x, y), SendInputHelper.Mouse(0, 0, 0, button == MouseButton.Left ? Win32.MOUSEEVENTF_LEFTUP : Win32.MOUSEEVENTF_RIGHTUP));

    /// <inheritdoc />
    public void Scroll(double dxPx, double dyPx, ScrollPhase phase)
    {
        if (phase == ScrollPhase.Began) { _wheelAcc = 0; _hwheelAcc = 0; }
        var (wheel, hwheel) = WheelUnits(dxPx, dyPx, ref _wheelAcc, ref _hwheelAcc);
        var list = new List<INPUT>(2);
        // WHEEL dương = lăn ra xa người dùng = cuộn lên (nội dung đi xuống, theo ngón đi xuống).
        if (wheel != 0) list.Add(SendInputHelper.Mouse(0, 0, wheel, Win32.MOUSEEVENTF_WHEEL));
        // HWHEEL dương = nghiêng phải = cuộn sang phải (nội dung đi sang trái) ⇒ ngược dấu dx.
        if (hwheel != 0) list.Add(SendInputHelper.Mouse(0, 0, hwheel, Win32.MOUSEEVENTF_HWHEEL));
        SendInputHelper.Send(list.ToArray());
    }

    /// <summary>Đổi px ngón sang đơn vị bánh xe, giữ phần lẻ (thuần tuý, test được).</summary>
    internal static (int Wheel, int HWheel) WheelUnits(double dxPx, double dyPx, ref double wheelAcc, ref double hwheelAcc)
    {
        wheelAcc += dyPx * Win32.WHEEL_DELTA / PixelsPerNotch;
        hwheelAcc += -dxPx * Win32.WHEEL_DELTA / PixelsPerNotch;
        int w = (int)Math.Truncate(wheelAcc), h = (int)Math.Truncate(hwheelAcc);
        wheelAcc -= w;
        hwheelAcc -= h;
        return (w, h);
    }

    /// <inheritdoc />
    public void Dispose() { }
}
