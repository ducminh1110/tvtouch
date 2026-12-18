using TVTouch.Host.Core.Protocol;

namespace TVTouch.Host.Core.Mapping;

/// <summary>Một màn hình; toạ độ là pixel vật lý trên desktop ảo. mm = 0 nếu không biết.</summary>
public sealed record DisplayInfo(
    string Id,
    string Name,
    int X,
    int Y,
    int WidthPx,
    int HeightPx,
    double WidthMm,
    double HeightMm,
    double Scale,
    bool IsPrimary)
{
    /// <summary>Tỉ lệ khung W/H.</summary>
    public double Aspect => HeightPx == 0 ? 0 : (double)WidthPx / HeightPx;

    /// <summary>Đổi sang phần tử <c>displays[]</c>.</summary>
    public DisplayDescriptor ToDescriptor() => new()
    {
        Id = Id, Name = Name, WidthPx = WidthPx, HeightPx = HeightPx, WidthMm = WidthMm, HeightMm = HeightMm,
        Scale = Scale, IsPrimary = IsPrimary, X = X, Y = Y,
    };
}

/// <summary>Nguồn danh sách màn hình (Avalonia Screens ở App; giả trong test).</summary>
public interface IDisplayProvider
{
    /// <summary>Danh sách hiện tại.</summary>
    IReadOnlyList<DisplayInfo> GetDisplays();

    /// <summary>Phát khi cấu hình màn hình đổi.</summary>
    event Action? DisplaysChanged;
}

/// <summary>Nguồn màn hình tĩnh (test, chế độ không giao diện).</summary>
public sealed class StaticDisplayProvider : IDisplayProvider
{
    private IReadOnlyList<DisplayInfo> _displays;

    /// <summary>Tạo với danh sách cho trước.</summary>
    public StaticDisplayProvider(params DisplayInfo[] displays) => _displays = displays;

    /// <inheritdoc />
    public IReadOnlyList<DisplayInfo> GetDisplays() => _displays;

    /// <inheritdoc />
    public event Action? DisplaysChanged;

    /// <summary>Thay danh sách và phát sự kiện.</summary>
    public void Set(params DisplayInfo[] displays)
    {
        _displays = displays;
        DisplaysChanged?.Invoke();
    }

    /// <summary>Màn mặc định 1920×1080, 527×296 mm (24").</summary>
    public static DisplayInfo Default1080p => new("display-0", "Default", 0, 0, 1920, 1080, 527, 296, 1.0, true);
}

/// <summary>Chọn màn: theo id đã lưu, nếu không có thì màn không phải chính lớn nhất (thường là tivi), rồi màn chính.</summary>
public static class DisplaySelector
{
    /// <summary>Chọn màn đích.</summary>
    public static DisplayInfo? Select(IReadOnlyList<DisplayInfo> displays, string? selectedId)
    {
        if (displays.Count == 0) return null;
        if (selectedId is not null)
        {
            var m = displays.FirstOrDefault(d => d.Id == selectedId);
            if (m is not null) return m;
        }
        return displays.FirstOrDefault(d => d.IsPrimary) ?? displays[0];
    }
}
