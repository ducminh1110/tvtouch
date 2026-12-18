using TVTouch.Host.Core.Mapping;

namespace TVTouch.Host.Injection.Windows;

/// <summary>Vùng desktop ảo và chuẩn hoá toạ độ tuyệt đối cho SendInput.</summary>
internal static class VirtualDesktop
{
    /// <summary>Hình chữ nhật desktop ảo (px vật lý khi tiến trình PerMonitorV2).</summary>
    public static (int Left, int Top, int Width, int Height) Get(DisplayInfo? fallback = null)
    {
        if (OperatingSystem.IsWindows())
        {
            int w = Win32.GetSystemMetrics(Win32.SM_CXVIRTUALSCREEN), h = Win32.GetSystemMetrics(Win32.SM_CYVIRTUALSCREEN);
            if (w > 0 && h > 0)
                return (Win32.GetSystemMetrics(Win32.SM_XVIRTUALSCREEN), Win32.GetSystemMetrics(Win32.SM_YVIRTUALSCREEN), w, h);
        }
        return fallback is null ? (0, 0, 1920, 1080) : (fallback.X, fallback.Y, fallback.WidthPx, fallback.HeightPx);
    }

    /// <summary>
    /// Đổi px desktop sang toạ độ chuẩn hoá 0..65535 của MOUSEEVENTF_ABSOLUTE|VIRTUALDESK: (0,0) = góc trên trái,
    /// (65535,65535) = góc dưới phải của desktop ảo.
    /// Source: https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-mouseinput
    /// </summary>
    public static (int Dx, int Dy) Normalize(double x, double y, (int Left, int Top, int Width, int Height) vd)
    {
        double nx = vd.Width <= 1 ? 0 : (x - vd.Left) * 65535.0 / (vd.Width - 1);
        double ny = vd.Height <= 1 ? 0 : (y - vd.Top) * 65535.0 / (vd.Height - 1);
        return ((int)Math.Clamp(Math.Round(nx), 0, 65535), (int)Math.Clamp(Math.Round(ny), 0, 65535));
    }
}
