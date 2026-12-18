using System.Text.Json.Nodes;
using TVTouch.Host.Core.Protocol;
using TVTouch.Host.Core.Settings;

namespace TVTouch.Host.Core.Session;

/// <summary>Kết quả hiện mẫu hiệu chuẩn.</summary>
public sealed record CalibShownInfo(long ShownAtUs, int WidthPx, int HeightPx);

/// <summary>
/// Điểm nối giữa phiên và phần còn lại của Host (lớp phủ, cài đặt, giao diện). Mặc định không làm gì
/// (dùng trong test); Host.App ghi đè.
/// </summary>
public class SessionEvents
{
    /// <summary>Đồng hồ cho <see cref="ShowCalibrationAsync"/> mặc định.</summary>
    public Util.IClock Clock { get; init; } = Util.SystemClock.Instance;

    /// <summary>Kích thước màn mặc định trả về khi không có lớp phủ.</summary>
    public (int W, int H) DefaultSize { get; init; } = (1920, 1080);

    /// <summary>Bắt đầu hiệu chuẩn (<c>calib_start</c>): phủ đen màn đã chọn.</summary>
    public virtual void StartCalibration(SensorSession session, string mode) { }

    /// <summary>Hiện mẫu (<c>calib_show</c>); trả về sau khi khung đã lên màn (+50 ms).</summary>
    public virtual Task<CalibShownInfo> ShowCalibrationAsync(SensorSession session, CalibShowMessage message, CancellationToken ct)
        => Task.FromResult(new CalibShownInfo(Clock.NowUs, DefaultSize.W, DefaultSize.H));

    /// <summary>Tắt lớp phủ hiệu chuẩn.</summary>
    public virtual void HideCalibration(SensorSession session) { }

    /// <summary>Kết quả hiệu chuẩn.</summary>
    public virtual void OnCalibrationResult(SensorSession session, CalibResultMessage message) { }

    /// <summary>Sensor chọn màn.</summary>
    public virtual void OnSelectDisplay(SensorSession session, string displayId, double? diagonalInch) { }

    /// <summary>Sensor gửi TouchConfig (một phần).</summary>
    public virtual void OnConfig(SensorSession session, JsonObject? touch) { }

    /// <summary>Trạng thái Sensor.</summary>
    public virtual void OnSensorState(SensorSession session, string state, string? reason) { }

    /// <summary>Số liệu Sensor.</summary>
    public virtual void OnStats(SensorSession session, StatsMessage stats) { }

    /// <summary>Phiên đã vào trạng thái chạy.</summary>
    public virtual void OnSessionStarted(SensorSession session) { }

    /// <summary>Phiên kết thúc.</summary>
    public virtual void OnSessionEnded(SensorSession session, string reason) { }
}

/// <summary>Trạng thái Host cần cho <c>hello_ack</c> (cập nhật từ cài đặt). An toàn đa luồng.</summary>
public sealed class HostRuntimeState
{
    private volatile string? _selectedDisplayId;
    private double? _diagonalInch;
    private volatile int _inputMode;
    private readonly object _lock = new();

    /// <summary>Màn đã chọn.</summary>
    public string? SelectedDisplayId { get => _selectedDisplayId; set => _selectedDisplayId = value; }
    /// <summary>Cỡ inch.</summary>
    public double? DiagonalInch { get { lock (_lock) return _diagonalInch; } set { lock (_lock) _diagonalInch = value; } }
    /// <summary>Chế độ nhập.</summary>
    public InputMode InputMode { get => (InputMode)_inputMode; set => _inputMode = (int)value; }
    /// <summary>Bộ tạo sự kiện có đa điểm thật.</summary>
    public bool MultiTouch { get; set; } = true;
    /// <summary>Cử chỉ bật.</summary>
    public bool Gestures { get; set; } = true;
    /// <summary>TouchConfig hiện tại (gửi cho Sensor sau hello_ack).</summary>
    public TouchConfig Touch { get; set; } = new();
}
