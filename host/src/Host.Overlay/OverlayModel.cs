using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Settings;

namespace TVTouch.Host.Overlay;

/// <summary>Vòng tròn điểm chạm (px cục bộ của màn).</summary>
internal sealed class RingState
{
    public double X, Y, SizePx;
    public long DownUs;
    public long? UpUs;
}

/// <summary>Thông báo ngắn.</summary>
internal sealed record Toast(string Text, long UntilUs);

/// <summary>Ô của trình mở app (px cục bộ).</summary>
internal sealed record LauncherTile(LauncherItem Item, double X, double Y, double W, double H);

/// <summary>Trạng thái vẽ của lớp phủ — chỉ truy cập trên luồng UI.</summary>
internal sealed class OverlayModel
{
    public int WidthPx = 1920, HeightPx = 1080;
    public IReadOnlyList<PatternPrimitive>? Calibration;
    public readonly Dictionary<string, bool[,]> QrCache = new();
    public readonly Dictionary<int, RingState> Rings = new();
    public readonly List<Toast> Toasts = new();
    public bool ShowRings = true;
    public (double X, double Y, double R)? KeyboardButton;
    public List<LauncherTile>? Launcher;
    public readonly List<List<(double X, double Y)>> Strokes = new();
    public bool Annotating;
    public (double X, double Y)? AccuracyTarget;
    public string? AccuracyText;

    /// <summary>Có gì để vẽ không (để ẩn cửa sổ khi rỗng — quan trọng khi không xuyên chuột được, ví dụ Wayland).</summary>
    public bool HasContent(long nowUs) =>
        Calibration is not null || Launcher is not null || AccuracyTarget is not null || Strokes.Count > 0 || Annotating ||
        Toasts.Count > 0 || KeyboardButton is not null || (ShowRings && Rings.Count > 0);

    /// <summary>Bố cục lưới ô (tối đa 4 cột, ô vuông ~18% cạnh ngắn).</summary>
    public static List<LauncherTile> LayoutLauncher(IReadOnlyList<LauncherItem> items, int w, int h)
    {
        var tiles = new List<LauncherTile>();
        if (items.Count == 0) return tiles;
        int cols = Math.Min(4, items.Count), rows = (items.Count + cols - 1) / cols;
        double side = Math.Min(w, h) * 0.18, gap = side * 0.15;
        double totalW = cols * side + (cols - 1) * gap, totalH = rows * side + (rows - 1) * gap;
        double x0 = (w - totalW) / 2, y0 = (h - totalH) / 2;
        for (int i = 0; i < items.Count; i++)
        {
            int r = i / cols, c = i % cols;
            tiles.Add(new LauncherTile(items[i], x0 + c * (side + gap), y0 + r * (side + gap), side, side));
        }
        return tiles;
    }
}
