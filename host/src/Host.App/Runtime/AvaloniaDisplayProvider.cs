using Avalonia.Controls;
using Avalonia.Threading;
using Serilog;
using TVTouch.Host.Core.Mapping;

namespace TVTouch.Host.App.Runtime;

/// <summary>
/// Liệt kê màn qua Avalonia <see cref="Screens"/> (Bounds là pixel vật lý). Kích thước mm không có từ Avalonia ⇒ 0
/// (CoordinateMapper dùng cỡ inch trong cài đặt hoặc 96 dpi × scale). Đọc EDID qua registry là tuỳ chọn, không làm.
/// </summary>
public sealed class AvaloniaDisplayProvider : IDisplayProvider
{
    private readonly Screens _screens;
    private IReadOnlyList<DisplayInfo> _cache = [];

    /// <summary>Tạo từ Screens của một cửa sổ.</summary>
    public AvaloniaDisplayProvider(Screens screens)
    {
        _screens = screens;
        Refresh();
        _screens.Changed += (_, _) =>
        {
            Refresh();
            DisplaysChanged?.Invoke();
        };
    }

    /// <inheritdoc />
    public event Action? DisplaysChanged;

    /// <inheritdoc />
    public IReadOnlyList<DisplayInfo> GetDisplays() => _cache;

    /// <summary>Đọc lại (luồng UI).</summary>
    public void Refresh()
    {
        if (!Dispatcher.UIThread.CheckAccess()) { Dispatcher.UIThread.Post(Refresh); return; }
        try
        {
            var list = new List<DisplayInfo>();
            int i = 0;
            foreach (var s in _screens.All)
            {
                var b = s.Bounds;
                string id = !string.IsNullOrWhiteSpace(s.DisplayName) ? s.DisplayName! : $"display-{i}";
                if (list.Any(d => d.Id == id)) id += $"-{i}";
                list.Add(new DisplayInfo(id, string.IsNullOrWhiteSpace(s.DisplayName) ? $"Display {i + 1}" : s.DisplayName!,
                    b.X, b.Y, b.Width, b.Height, 0, 0, s.Scaling, s.IsPrimary));
                i++;
            }
            _cache = list;
            Log.Information("Displays: {Displays}", string.Join("; ", list.Select(d => $"{d.Id} {d.WidthPx}x{d.HeightPx}@{d.X},{d.Y} s={d.Scale}")));
        }
        catch (Exception ex) { Log.Error(ex, "Display enumeration failed"); }
    }
}
