using Serilog;

namespace TVTouch.Host.Core.Mapping;

/// <summary>Loại thay đổi màn đã chọn.</summary>
public enum DisplayChangeKind
{
    /// <summary>Không đổi.</summary>
    None,
    /// <summary>Chỉ đổi vị trí trên desktop ảo.</summary>
    Moved,
    /// <summary>Đổi độ phân giải, cùng tỉ lệ khung (±1%): giữ hiệu chuẩn.</summary>
    ResolutionChangedSameAspect,
    /// <summary>Đổi tỉ lệ khung: cần hiệu chuẩn lại.</summary>
    AspectChanged,
    /// <summary>Màn biến mất: cần hiệu chuẩn lại.</summary>
    Removed,
}

/// <summary>Kết quả so sánh.</summary>
public sealed record DisplayChange(DisplayChangeKind Kind, DisplayInfo? Old, DisplayInfo? New)
{
    /// <summary>Cần gửi <c>display_changed{needsRecalibration:true}</c>.</summary>
    public bool NeedsRecalibration => Kind is DisplayChangeKind.AspectChanged or DisplayChangeKind.Removed;
    /// <summary>Cần báo Sensor (đổi kích thước hoặc phải hiệu chuẩn lại).</summary>
    public bool ShouldNotifySensor => Kind is not (DisplayChangeKind.None or DisplayChangeKind.Moved);
}

/// <summary>
/// Theo dõi màn đã chọn (spec 6.3): đổi độ phân giải cùng tỉ lệ ⇒ giữ hiệu chuẩn;
/// đổi tỉ lệ hoặc mất màn ⇒ báo Sensor và yêu cầu hiệu chuẩn lại.
/// </summary>
public sealed class DisplayConfigWatcher
{
    /// <summary>Dung sai tỉ lệ khung (1%).</summary>
    public const double AspectTolerance = 0.01;
    private static readonly ILogger Log = Serilog.Log.ForContext<DisplayConfigWatcher>();
    private DisplayInfo? _last;

    /// <summary>Phát khi có thay đổi khác None.</summary>
    public event Action<DisplayChange>? Changed;

    /// <summary>Màn đang theo dõi.</summary>
    public DisplayInfo? Current => _last;

    /// <summary>Đặt màn theo dõi (sau khi người dùng chọn), không phát sự kiện.</summary>
    public void Track(DisplayInfo? display) => _last = display;

    /// <summary>So sánh màn cũ và mới.</summary>
    public static DisplayChangeKind Compare(DisplayInfo old, DisplayInfo? now)
    {
        if (now is null) return DisplayChangeKind.Removed;
        if (old.WidthPx == now.WidthPx && old.HeightPx == now.HeightPx)
            return old.X == now.X && old.Y == now.Y ? DisplayChangeKind.None : DisplayChangeKind.Moved;
        double a0 = old.Aspect, a1 = now.Aspect;
        if (a0 > 0 && Math.Abs(a1 - a0) / a0 <= AspectTolerance) return DisplayChangeKind.ResolutionChangedSameAspect;
        return DisplayChangeKind.AspectChanged;
    }

    /// <summary>Đánh giá danh sách màn mới so với màn đang theo dõi.</summary>
    public DisplayChange Evaluate(IReadOnlyList<DisplayInfo> displays)
    {
        if (_last is null) return new DisplayChange(DisplayChangeKind.None, null, null);
        var now = displays.FirstOrDefault(d => d.Id == _last.Id);
        var kind = Compare(_last, now);
        var change = new DisplayChange(kind, _last, now);
        if (kind != DisplayChangeKind.None)
        {
            Log.Information("Display {Id} changed: {Kind} ({OldW}x{OldH} -> {NewW}x{NewH})",
                _last.Id, kind, _last.WidthPx, _last.HeightPx, now?.WidthPx, now?.HeightPx);
            if (now is not null) _last = now;
            Changed?.Invoke(change);
        }
        return change;
    }
}
