using System.Security.Cryptography;
using System.Text.Json;
using System.Text.Json.Serialization;
using Serilog;

namespace TVTouch.Host.Core.Settings;

/// <summary>Chế độ nhập.</summary>
public enum InputMode
{
    /// <summary>Cảm ứng thật (Windows, Linux).</summary>
    Touch,
    /// <summary>Chuột (mọi nền tảng).</summary>
    Mouse,
}

/// <summary>Một ô trong trình mở app (4 ngón vuốt lên).</summary>
public sealed class LauncherItem
{
    /// <summary>Nhãn.</summary>
    public string Title { get; set; } = "";
    /// <summary>Đường dẫn app (hoặc rỗng nếu là URL).</summary>
    public string? Path { get; set; }
    /// <summary>Tham số.</summary>
    public string? Args { get; set; }
    /// <summary>URL (http/https).</summary>
    public string? Url { get; set; }
}

/// <summary>Cài đặt Host, lưu JSON trong thư mục cấu hình người dùng.</summary>
public sealed class HostSettings
{
    /// <summary>hostId 16 hex, tạo một lần.</summary>
    public string HostId { get; set; } = "";
    /// <summary>Tên Host hiển thị.</summary>
    public string HostName { get; set; } = Environment.MachineName;
    /// <summary>Chế độ nhập.</summary>
    public InputMode InputMode { get; set; } = OperatingSystem.IsMacOS() ? InputMode.Mouse : InputMode.Touch;
    /// <summary>Màn đã chọn làm tivi.</summary>
    public string? SelectedDisplayId { get; set; }
    /// <summary>Cỡ đường chéo (inch).</summary>
    public double? DiagonalInch { get; set; }
    /// <summary>Hiện vòng tròn điểm chạm.</summary>
    public bool ShowTouchRings { get; set; } = true;
    /// <summary>Hiện nút bàn phím ảo nổi.</summary>
    public bool ShowKeyboardButton { get; set; } = true;
    /// <summary>Lơ lửng di chuyển con trỏ (ánh xạ tới <see cref="TouchConfig.HoverMovesCursor"/>).</summary>
    [JsonIgnore]
    public bool HoverMovesCursor { get => Touch.HoverMovesCursor; set => Touch.HoverMovesCursor = value; }
    /// <summary>Khởi động cùng HĐH (mặc định tắt).</summary>
    public bool StartWithOs { get; set; }
    /// <summary>Ngôn ngữ <c>vi|en</c>.</summary>
    public string Language { get; set; } = "vi";
    /// <summary>Cổng TCP.</summary>
    public int TcpPort { get; set; } = Protocol.ProtocolConstants.DefaultTcpPort;
    /// <summary>Cổng UDP.</summary>
    public int UdpPort { get; set; } = Protocol.ProtocolConstants.DefaultUdpPort;
    /// <summary>Tham số chạm.</summary>
    public TouchConfig Touch { get; set; } = new();
    /// <summary>Các ô trình mở app.</summary>
    public List<LauncherItem> Launcher { get; set; } =
    [
        new() { Title = "YouTube", Url = "https://www.youtube.com" },
        new() { Title = "Google", Url = "https://www.google.com" },
    ];

    /// <summary>Sinh hostId 8 byte ngẫu nhiên dạng 16 hex thường.</summary>
    public static string NewHostId() => Convert.ToHexString(RandomNumberGenerator.GetBytes(8)).ToLowerInvariant();
}

/// <summary>Đọc/ghi <see cref="HostSettings"/> an toàn luồng.</summary>
public sealed class SettingsStore
{
    private static readonly ILogger Log = Serilog.Log.ForContext<SettingsStore>();
    private readonly object _lock = new();

    /// <summary>Tạo store cho tệp <paramref name="path"/>.</summary>
    public SettingsStore(string path)
    {
        Path = path;
        Current = Load(path);
    }

    /// <summary>Đường dẫn tệp.</summary>
    public string Path { get; }

    /// <summary>Cài đặt hiện tại.</summary>
    public HostSettings Current { get; private set; }

    /// <summary>Phát khi cài đặt được lưu.</summary>
    public event Action<HostSettings>? Changed;

    /// <summary>Sửa và lưu.</summary>
    public void Update(Action<HostSettings> mutate)
    {
        HostSettings snapshot;
        lock (_lock)
        {
            mutate(Current);
            Save(Path, Current);
            snapshot = Current;
        }
        Changed?.Invoke(snapshot);
    }

    /// <summary>Đọc tệp; tạo mặc định nếu không có hoặc hỏng.</summary>
    public static HostSettings Load(string path)
    {
        HostSettings s;
        try
        {
            s = File.Exists(path)
                ? JsonSerializer.Deserialize<HostSettings>(File.ReadAllText(path), SettingsJson.Options) ?? new HostSettings()
                : new HostSettings();
        }
        catch (Exception ex) when (ex is JsonException or IOException or UnauthorizedAccessException)
        {
            Log.Warning(ex, "Settings file unreadable, using defaults: {Path}", path);
            s = new HostSettings();
        }
        s.Touch ??= new TouchConfig();
        s.Launcher ??= [];
        bool created = false;
        if (string.IsNullOrWhiteSpace(s.HostId) || s.HostId.Length != 16 || !s.HostId.All(Uri.IsHexDigit))
        {
            s.HostId = HostSettings.NewHostId();
            created = true;
        }
        if (string.IsNullOrWhiteSpace(s.HostName)) s.HostName = Environment.MachineName;
        if (created || !File.Exists(path))
        {
            try { Save(path, s); } catch (Exception ex) { Log.Warning(ex, "Cannot write settings {Path}", path); }
        }
        return s;
    }

    /// <summary>Ghi tệp.</summary>
    public static void Save(string path, HostSettings s)
        => SettingsJson.WriteAtomic(path, JsonSerializer.Serialize(s, SettingsJson.Options));
}
