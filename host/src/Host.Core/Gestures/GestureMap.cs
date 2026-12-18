using System.Text.Json;
using Serilog;
using TVTouch.Host.Core.Settings;

namespace TVTouch.Host.Core.Gestures;

/// <summary>Cử chỉ Host tự nhận dạng (spec 6.6).</summary>
public enum GestureKind
{
    /// <summary>3 ngón vuốt lên.</summary>
    ThreeFingerSwipeUp,
    /// <summary>3 ngón vuốt xuống.</summary>
    ThreeFingerSwipeDown,
    /// <summary>3 ngón vuốt trái.</summary>
    ThreeFingerSwipeLeft,
    /// <summary>3 ngón vuốt phải.</summary>
    ThreeFingerSwipeRight,
    /// <summary>4 ngón vuốt lên.</summary>
    FourFingerSwipeUp,
    /// <summary>4 ngón vuốt xuống.</summary>
    FourFingerSwipeDown,
    /// <summary>4 ngón vuốt trái.</summary>
    FourFingerSwipeLeft,
    /// <summary>4 ngón vuốt phải.</summary>
    FourFingerSwipeRight,
    /// <summary>2 ngón chạm (chế độ Chuột).</summary>
    TwoFingerTap,
}

/// <summary>Loại hành động.</summary>
public enum GestureActionType
{
    /// <summary>Phím tắt.</summary>
    Hotkey,
    /// <summary>Mở app.</summary>
    LaunchApp,
    /// <summary>Mở URL.</summary>
    OpenUrl,
    /// <summary>Chạy lệnh shell.</summary>
    RunCommand,
    /// <summary>Hành động tích hợp.</summary>
    BuiltIn,
}

/// <summary>Hành động tích hợp.</summary>
public enum BuiltInAction
{
    /// <summary>Task View / Mission Control.</summary>
    TaskView,
    /// <summary>Hiện desktop.</summary>
    ShowDesktop,
    /// <summary>Chuột phải tại vị trí cử chỉ.</summary>
    RightClick,
    /// <summary>Mở trình mở app trên lớp phủ.</summary>
    AppLauncher,
    /// <summary>Bật/tắt nhận chạm.</summary>
    ToggleTouch,
    /// <summary>Bàn phím ảo.</summary>
    VirtualKeyboard,
    /// <summary>Xoá vẽ chú thích.</summary>
    ClearAnnotations,
}

/// <summary>Hành động gắn với cử chỉ. Chỉ định nghĩa trên Host (spec 7.3).</summary>
public sealed class GestureAction
{
    /// <summary>Loại.</summary>
    public GestureActionType Type { get; set; }
    /// <summary>Phím (Hotkey), ví dụ "Ctrl+Alt+T".</summary>
    public string? Keys { get; set; }
    /// <summary>Đường dẫn app (LaunchApp).</summary>
    public string? Path { get; set; }
    /// <summary>Tham số (LaunchApp).</summary>
    public string? Args { get; set; }
    /// <summary>URL (OpenUrl), chỉ http/https.</summary>
    public string? Url { get; set; }
    /// <summary>Lệnh (RunCommand).</summary>
    public string? Command { get; set; }
    /// <summary>Hành động tích hợp (BuiltIn).</summary>
    public BuiltInAction? BuiltIn { get; set; }

    /// <summary>Tạo BuiltIn.</summary>
    public static GestureAction Of(BuiltInAction a) => new() { Type = GestureActionType.BuiltIn, BuiltIn = a };

    /// <summary>Mô tả ngắn để hiển thị.</summary>
    public string Describe() => Type switch
    {
        GestureActionType.Hotkey => "Hotkey " + Keys,
        GestureActionType.LaunchApp => "App " + Path + (string.IsNullOrEmpty(Args) ? "" : " " + Args),
        GestureActionType.OpenUrl => "URL " + Url,
        GestureActionType.RunCommand => "Cmd " + Command,
        _ => BuiltIn?.ToString() ?? "?",
    };
}

/// <summary>Một dòng ánh xạ.</summary>
public sealed class GestureBinding
{
    /// <summary>Cử chỉ.</summary>
    public GestureKind Gesture { get; set; }
    /// <summary>Hành động.</summary>
    public GestureAction Action { get; set; } = new();
    /// <summary>Bật.</summary>
    public bool Enabled { get; set; } = true;
}

/// <summary>Bảng cử chỉ → hành động, lưu JSON, sửa được trên trang Cử chỉ.</summary>
public sealed class GestureMap
{
    private static readonly ILogger Log = Serilog.Log.ForContext<GestureMap>();

    /// <summary>Các dòng ánh xạ.</summary>
    public List<GestureBinding> Bindings { get; set; } = [];

    /// <summary>
    /// Mặc định (spec 6.6): 3 lên → TaskView; 3 xuống → ShowDesktop; 2 chạm → RightClick (chế độ Chuột); 4 lên → AppLauncher.
    /// </summary>
    public static GestureMap Defaults() => new()
    {
        Bindings =
        [
            new() { Gesture = GestureKind.ThreeFingerSwipeUp, Action = GestureAction.Of(BuiltInAction.TaskView) },
            new() { Gesture = GestureKind.ThreeFingerSwipeDown, Action = GestureAction.Of(BuiltInAction.ShowDesktop) },
            new() { Gesture = GestureKind.TwoFingerTap, Action = GestureAction.Of(BuiltInAction.RightClick) },
            new() { Gesture = GestureKind.FourFingerSwipeUp, Action = GestureAction.Of(BuiltInAction.AppLauncher) },
        ],
    };

    /// <summary>Tìm hành động đang bật cho cử chỉ.</summary>
    public GestureAction? Find(GestureKind kind) => Bindings.FirstOrDefault(b => b.Enabled && b.Gesture == kind)?.Action;

    /// <summary>Có cử chỉ đang bật thoả điều kiện.</summary>
    public bool Has(Func<GestureKind, bool> predicate) => Bindings.Any(b => b.Enabled && predicate(b.Gesture));

    /// <summary>Số ngón của cử chỉ.</summary>
    public static int FingerCount(GestureKind k) => k switch
    {
        GestureKind.TwoFingerTap => 2,
        GestureKind.ThreeFingerSwipeUp or GestureKind.ThreeFingerSwipeDown or GestureKind.ThreeFingerSwipeLeft or GestureKind.ThreeFingerSwipeRight => 3,
        _ => 4,
    };

    /// <summary>Đọc tệp; không có/hỏng ⇒ mặc định.</summary>
    public static GestureMap Load(string path)
    {
        try
        {
            if (File.Exists(path))
                return JsonSerializer.Deserialize<GestureMap>(File.ReadAllText(path), SettingsJson.Options) ?? Defaults();
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException)
        {
            Log.Warning(ex, "Gesture map unreadable, using defaults");
        }
        return Defaults();
    }

    /// <summary>Lưu tệp.</summary>
    public void Save(string path) => SettingsJson.WriteAtomic(path, JsonSerializer.Serialize(this, SettingsJson.Options));
}
