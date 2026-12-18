using Avalonia;
using Avalonia.Controls;
using Avalonia.Media;
using Avalonia.Platform;
using TVTouch.Host.Core.Mapping;

namespace TVTouch.Host.Overlay;

/// <summary>Cửa sổ phủ toàn màn tivi: không viền, luôn trên cùng, trong suốt, xuyên chuột.</summary>
internal sealed class OverlayWindow : Window
{
    public OverlayWindow(OverlaySurface surface)
    {
        Title = "TVTouch Overlay";
        SystemDecorations = SystemDecorations.None;
        ExtendClientAreaToDecorationsHint = false;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        CanResize = false;
        Focusable = false;
        Background = Brushes.Transparent;
        TransparencyLevelHint = [WindowTransparencyLevel.Transparent];
        WindowStartupLocation = WindowStartupLocation.Manual;
        Content = surface;
        Opened += (_, _) => { ClickThrough.Apply(this); FitTo(_display); };
    }

    private DisplayInfo? _display;

    /// <summary>Đặt vị trí/kích thước khớp màn (px vật lý → DIP theo RenderScaling).</summary>
    public void FitTo(DisplayInfo? display)
    {
        _display = display;
        if (display is null) return;
        Position = new PixelPoint(display.X, display.Y);
        double s = RenderScaling > 0 ? RenderScaling : (display.Scale > 0 ? display.Scale : 1);
        Width = display.WidthPx / s;
        Height = display.HeightPx / s;
    }
}
