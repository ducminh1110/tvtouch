using System.Text.Json.Nodes;
using System.Text.Json.Serialization;

namespace TVTouch.Host.Core.Protocol;

/// <summary>Tin JSON trên kênh TCP; luôn có <c>type</c>.</summary>
public abstract class WireMessage
{
    /// <summary>Khởi tạo với tên type.</summary>
    protected WireMessage(string type) => Type = type;

    /// <summary>Tên loại tin.</summary>
    [JsonPropertyName("type"), JsonPropertyOrder(-3)]
    public string Type { get; }
}

/// <summary>Tin mã hoá có <c>id</c> (tăng dần mỗi bên, từ 1) và <c>ts</c> (µs đơn điệu của bên gửi).</summary>
public abstract class TcpMessage : WireMessage
{
    /// <summary>Khởi tạo.</summary>
    protected TcpMessage(string type) : base(type) { }

    /// <summary>Số thứ tự tin.</summary>
    [JsonPropertyOrder(-2)] public long Id { get; set; }

    /// <summary>Thời điểm gửi (µs).</summary>
    [JsonPropertyOrder(-1)] public long Ts { get; set; }
}

/// <summary>Tin có <c>type</c> lạ (bỏ qua, ghi log).</summary>
public sealed class UnknownMessage : TcpMessage
{
    /// <summary>Tạo.</summary>
    public UnknownMessage(string type) : base(type) { }
}

// ---- Bắt tay (bản rõ) -------------------------------------------------------

/// <summary>S→H bản rõ, tin đầu tiên (§3.2 bước 1).</summary>
public sealed class SessionInitMessage : WireMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "session_init";
    /// <summary>Tạo.</summary>
    public SessionInitMessage() : base(TypeName) { }
    /// <summary>Phiên bản (=1).</summary>
    public int V { get; set; }
    /// <summary>UUID Sensor.</summary>
    public string DeviceId { get; set; } = "";
    /// <summary>Tên iPhone.</summary>
    public string DeviceName { get; set; } = "";
    /// <summary>b64u 16 byte.</summary>
    public string Nonce { get; set; } = "";
    /// <summary><c>known|qr|code</c>.</summary>
    public string Pairing { get; set; } = "";
}

/// <summary>H→S bản rõ (§3.2 bước 2).</summary>
public sealed class SessionInitAckMessage : WireMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "session_init_ack";
    /// <summary>Tạo.</summary>
    public SessionInitAckMessage() : base(TypeName) { }
    /// <summary>Phiên bản (=1).</summary>
    public int V { get; set; } = ProtocolConstants.Version;
    /// <summary>hostId.</summary>
    public string HostId { get; set; } = "";
    /// <summary>Tên Host.</summary>
    public string HostName { get; set; } = "";
    /// <summary>b64u 16 byte.</summary>
    public string Nonce { get; set; } = "";
}

// ---- Tin mã hoá (§4) -------------------------------------------------------

/// <summary>Xác nhận khoá (2 chiều).</summary>
public sealed class KeyConfirmMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "key_confirm";
    /// <summary>Tạo.</summary>
    public KeyConfirmMessage() : base(TypeName) { }
    /// <summary>b64u HMAC-SHA256.</summary>
    public string Mac { get; set; } = "";
}

/// <summary>H→S: đang chờ người dùng cho phép.</summary>
public sealed class PairPendingMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "pair_pending";
    /// <summary>Tạo.</summary>
    public PairPendingMessage() : base(TypeName) { }
    /// <summary>Thông điệp hiển thị.</summary>
    public string Message { get; set; } = "";
}

/// <summary>H→S: ghép đôi xong, bí mật mới.</summary>
public sealed class PairCompleteMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "pair_complete";
    /// <summary>Tạo.</summary>
    public PairCompleteMessage() : base(TypeName) { }
    /// <summary>b64u 32 byte.</summary>
    public string Secret { get; set; } = "";
    /// <summary>hostId.</summary>
    public string HostId { get; set; } = "";
    /// <summary>Tên Host.</summary>
    public string HostName { get; set; } = "";
}

/// <summary>Khả năng Sensor.</summary>
public sealed class SensorCapabilities
{
    /// <summary>Có LiDAR.</summary>
    public bool Lidar { get; set; }
    /// <summary>fps tối đa.</summary>
    public int MaxFps { get; set; }
    /// <summary>Số điểm tối đa.</summary>
    public int MaxTouches { get; set; }
}

/// <summary>S→H hello.</summary>
public sealed class HelloMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "hello";
    /// <summary>Tạo.</summary>
    public HelloMessage() : base(TypeName) { }
    /// <summary>Phiên bản giao thức (=1).</summary>
    public int Protocol { get; set; }
    /// <summary>Model iPhone.</summary>
    public string Model { get; set; } = "";
    /// <summary>Phiên bản app.</summary>
    public string AppVersion { get; set; } = "";
    /// <summary>Tên thiết bị.</summary>
    public string DeviceName { get; set; } = "";
    /// <summary>Khả năng.</summary>
    public SensorCapabilities Capabilities { get; set; } = new();
}

/// <summary>Mô tả màn hình trong <c>hello_ack.displays[]</c> (pixel vật lý trên desktop ảo).</summary>
public sealed class DisplayDescriptor
{
    /// <summary>ID.</summary>
    public string Id { get; set; } = "";
    /// <summary>Tên.</summary>
    public string Name { get; set; } = "";
    /// <summary>Rộng (px).</summary>
    public int WidthPx { get; set; }
    /// <summary>Cao (px).</summary>
    public int HeightPx { get; set; }
    /// <summary>Rộng (mm), 0 nếu không biết.</summary>
    public double WidthMm { get; set; }
    /// <summary>Cao (mm), 0 nếu không biết.</summary>
    public double HeightMm { get; set; }
    /// <summary>Hệ số co giãn.</summary>
    public double Scale { get; set; }
    /// <summary>Màn chính.</summary>
    public bool IsPrimary { get; set; }
    /// <summary>Gốc X (px).</summary>
    public int X { get; set; }
    /// <summary>Gốc Y (px).</summary>
    public int Y { get; set; }
}

/// <summary>Tính năng Host.</summary>
public sealed class HostFeatures
{
    /// <summary>Đa điểm.</summary>
    public bool MultiTouch { get; set; }
    /// <summary>Cử chỉ.</summary>
    public bool Gestures { get; set; }
    /// <summary><c>touch|mouse</c>.</summary>
    public string InputMode { get; set; } = "touch";
}

/// <summary>H→S hello_ack.</summary>
public sealed class HelloAckMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "hello_ack";
    /// <summary>Tạo.</summary>
    public HelloAckMessage() : base(TypeName) { }
    /// <summary>Phiên bản Host.</summary>
    public string HostVersion { get; set; } = "";
    /// <summary>windows|macos|linux.</summary>
    public string Os { get; set; } = "";
    /// <summary>Phiên bản HĐH.</summary>
    public string OsVersion { get; set; } = "";
    /// <summary>Danh sách màn hình.</summary>
    public List<DisplayDescriptor> Displays { get; set; } = [];
    /// <summary>Tính năng.</summary>
    public HostFeatures Features { get; set; } = new();
    /// <summary>Cổng UDP thật.</summary>
    public int UdpPort { get; set; }
    /// <summary>Màn đã chọn hoặc null.</summary>
    public string? SelectedDisplayId { get; set; }
    /// <summary>Cỡ inch hoặc null.</summary>
    public double? DiagonalInch { get; set; }
}

/// <summary>Chọn màn tivi (2 chiều).</summary>
public sealed class SelectDisplayMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "select_display";
    /// <summary>Tạo.</summary>
    public SelectDisplayMessage() : base(TypeName) { }
    /// <summary>ID màn.</summary>
    public string DisplayId { get; set; } = "";
    /// <summary>Cỡ inch (tuỳ chọn).</summary>
    public double? DiagonalInch { get; set; }
}

/// <summary>S→H bắt đầu hiệu chuẩn.</summary>
public sealed class CalibStartMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "calib_start";
    /// <summary>Tạo.</summary>
    public CalibStartMessage() : base(TypeName) { }
    /// <summary><c>full|quick|frame</c>.</summary>
    public string Mode { get; set; } = "full";
}

/// <summary>Điểm chuẩn hoá 0..1.</summary>
public sealed class NormPoint
{
    /// <summary>X 0..1.</summary>
    public double X { get; set; }
    /// <summary>Y 0..1.</summary>
    public double Y { get; set; }
}

/// <summary>S→H hiện mẫu hiệu chuẩn.</summary>
public sealed class CalibShowMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "calib_show";
    /// <summary>Tạo.</summary>
    public CalibShowMessage() : base(TypeName) { }
    /// <summary><c>black|qr|frame|dots|crosses|target</c>.</summary>
    public string Pattern { get; set; } = "black";
    /// <summary>Lượt.</summary>
    public int Round { get; set; }
    /// <summary>Bật chấm (dots).</summary>
    public bool On { get; set; } = true;
    /// <summary>Nonce 8 hex của phiên hiệu chuẩn.</summary>
    public string Nonce { get; set; } = "";
    /// <summary>Điểm chuẩn hoá.</summary>
    public List<NormPoint> Points { get; set; } = [];
    /// <summary>Đường kính chấm (tỉ lệ chiều rộng).</summary>
    public double DotDiameter { get; set; } = 0.02;
    /// <summary>Cạnh QR (tỉ lệ chiều cao).</summary>
    public double QrSize { get; set; } = 0.12;
}

/// <summary>H→S đã hiện mẫu.</summary>
public sealed class CalibShownMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "calib_shown";
    /// <summary>Tạo.</summary>
    public CalibShownMessage() : base(TypeName) { }
    /// <summary>id của calib_show.</summary>
    public long RequestId { get; set; }
    /// <summary>Thời điểm hiện (µs Host).</summary>
    public long ShownAt { get; set; }
    /// <summary>Mẫu.</summary>
    public string Pattern { get; set; } = "";
    /// <summary>Rộng màn (px).</summary>
    public int WidthPx { get; set; }
    /// <summary>Cao màn (px).</summary>
    public int HeightPx { get; set; }
}

/// <summary>S→H kết quả hiệu chuẩn.</summary>
public sealed class CalibResultMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "calib_result";
    /// <summary>Tạo.</summary>
    public CalibResultMessage() : base(TypeName) { }
    /// <summary>Đạt.</summary>
    public bool Ok { get; set; }
    /// <summary>RMS (px).</summary>
    public double RmsPx { get; set; }
    /// <summary>Số chấm tìm thấy.</summary>
    public int DotsFound { get; set; }
    /// <summary>Tổng số chấm.</summary>
    public int DotsTotal { get; set; }
    /// <summary>Lý do hoặc null.</summary>
    public string? Reason { get; set; }
    /// <summary>Thông điệp.</summary>
    public string? Message { get; set; }
}

/// <summary>S→H tắt lớp phủ hiệu chuẩn.</summary>
public sealed class CalibHideMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "calib_hide";
    /// <summary>Tạo.</summary>
    public CalibHideMessage() : base(TypeName) { }
}

/// <summary>Đồng bộ TouchConfig (2 chiều). <c>touch</c> có thể một phần.</summary>
public sealed class ConfigMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "config";
    /// <summary>Tạo.</summary>
    public ConfigMessage() : base(TypeName) { }
    /// <summary>Đối tượng TouchConfig (một phần hoặc đủ).</summary>
    public JsonObject? Touch { get; set; }
}

/// <summary>S→H trạng thái Sensor.</summary>
public sealed class StateMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "state";
    /// <summary>Tạo.</summary>
    public StateMessage() : base(TypeName) { }
    /// <summary><c>running|paused|calibrating|framing|recalibrating|stopped</c>.</summary>
    public string State { get; set; } = "";
    /// <summary>Lý do hoặc null.</summary>
    public string? Reason { get; set; }
}

/// <summary>H→S màn hình thay đổi.</summary>
public sealed class DisplayChangedMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "display_changed";
    /// <summary>Tạo.</summary>
    public DisplayChangedMessage() : base(TypeName) { }
    /// <summary>ID màn.</summary>
    public string DisplayId { get; set; } = "";
    /// <summary>Rộng (px).</summary>
    public int WidthPx { get; set; }
    /// <summary>Cao (px).</summary>
    public int HeightPx { get; set; }
    /// <summary>Cần hiệu chuẩn lại.</summary>
    public bool NeedsRecalibration { get; set; }
}

/// <summary>Ping (2 chiều).</summary>
public sealed class PingMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "ping";
    /// <summary>Tạo.</summary>
    public PingMessage() : base(TypeName) { }
    /// <summary>t1 theo đồng hồ bên gửi.</summary>
    public long T1 { get; set; }
}

/// <summary>Pong (2 chiều).</summary>
public sealed class PongMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "pong";
    /// <summary>Tạo.</summary>
    public PongMessage() : base(TypeName) { }
    /// <summary>t1 của ping.</summary>
    public long T1 { get; set; }
    /// <summary>Thời điểm nhận ping.</summary>
    public long T2 { get; set; }
    /// <summary>Thời điểm gửi pong.</summary>
    public long T3 { get; set; }
}

/// <summary>S→H số liệu mỗi giây.</summary>
public sealed class StatsMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "stats";
    /// <summary>Tạo.</summary>
    public StatsMessage() : base(TypeName) { }
    /// <summary>fps.</summary>
    public double Fps { get; set; }
    /// <summary>ms xử lý.</summary>
    public double ProcMs { get; set; }
    /// <summary>nominal|fair|serious|critical.</summary>
    public string Thermal { get; set; } = "nominal";
    /// <summary>Pin 0..1.</summary>
    public double Battery { get; set; }
    /// <summary>Đang sạc.</summary>
    public bool Charging { get; set; }
    /// <summary>Số gói đã gửi.</summary>
    public long PacketsSent { get; set; }
    /// <summary>Khung bị bỏ.</summary>
    public long DroppedFrames { get; set; }
}

/// <summary>Kết thúc phiên (2 chiều).</summary>
public sealed class ByeMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "bye";
    /// <summary>Tạo.</summary>
    public ByeMessage() : base(TypeName) { }
    /// <summary>Lý do.</summary>
    public string Reason { get; set; } = "";
}

/// <summary>H→S lỗi. Trong bắt tay gửi bản rõ (không id/ts có ý nghĩa).</summary>
public sealed class ErrorMessage : TcpMessage
{
    /// <summary>Tên type.</summary>
    public const string TypeName = "error";
    /// <summary>Tạo.</summary>
    public ErrorMessage() : base(TypeName) { }
    /// <summary><c>unknown_device|rate_limited|no_pairing_offer|version</c>...</summary>
    public string Code { get; set; } = "";
    /// <summary>Thông điệp.</summary>
    public string Message { get; set; } = "";
}

/// <summary>Mã lỗi chuẩn (§3.2).</summary>
public static class ErrorCodes
{
    /// <summary>Thiết bị chưa ghép.</summary>
    public const string UnknownDevice = "unknown_device";
    /// <summary>Quá giới hạn sai mã.</summary>
    public const string RateLimited = "rate_limited";
    /// <summary>Không có lời mời ghép QR/mã.</summary>
    public const string NoPairingOffer = "no_pairing_offer";
    /// <summary>Sai phiên bản.</summary>
    public const string Version = "version";
}
