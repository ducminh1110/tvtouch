using TVTouch.Host.Core.Mapping;
using TVTouch.Host.Core.Settings;

namespace TVTouch.Host.Core.Injection;

/// <summary>Pha của một điểm gửi cho bộ tạo sự kiện.</summary>
public enum ContactPhase
{
    /// <summary>Chạm xuống.</summary>
    Down,
    /// <summary>Cập nhật.</summary>
    Update,
    /// <summary>Nhấc lên.</summary>
    Up,
}

/// <summary>Một điểm chạm cho HĐH: toạ độ pixel vật lý trên desktop ảo.</summary>
public readonly record struct TouchContact(
    int Id,
    ContactPhase Phase,
    double X,
    double Y,
    double ContactSizePx,
    bool Canceled = false,
    int Pressure = 512);

/// <summary>Khả năng bộ tạo sự kiện.</summary>
[Flags]
public enum InjectorCapabilities
{
    /// <summary>Không.</summary>
    None = 0,
    /// <summary>Cảm ứng đa điểm thật.</summary>
    MultiTouch = 1,
    /// <summary>Di chuyển con trỏ khi lơ lửng.</summary>
    HoverCursor = 2,
    /// <summary>Giả lập chuột.</summary>
    MouseEmulation = 4,
    /// <summary>Huỷ điểm chạm (POINTER_FLAG_CANCELED).</summary>
    Cancel = 8,
}

/// <summary>Ngữ cảnh khởi tạo: màn đích và cấu hình.</summary>
public sealed record InjectorContext(DisplayInfo Display, double MmPerPx, TouchConfig Config);

/// <summary>Tạo sự kiện chạm của HĐH (spec 6.1). Cài đặt riêng từng nền tảng.</summary>
public interface ITouchInjector : IDisposable
{
    /// <summary>Tên (log).</summary>
    string Name { get; }
    /// <summary>Khả năng.</summary>
    InjectorCapabilities Capabilities { get; }
    /// <summary>Khởi tạo. Trả false nếu nền tảng không hỗ trợ / thiếu quyền.</summary>
    bool Initialize(InjectorContext context);
    /// <summary>Cập nhật màn đích (đổi độ phân giải...).</summary>
    void UpdateContext(InjectorContext context);
    /// <summary>Gửi một khung: mọi điểm có thay đổi (Windows: mọi điểm đang hoạt động trong một lời gọi).</summary>
    void Inject(IReadOnlyList<TouchContact> contacts);
    /// <summary>Di chuyển con trỏ (lơ lửng).</summary>
    void MoveCursor(double x, double y);
}

/// <summary>Nút chuột.</summary>
public enum MouseButton
{
    /// <summary>Trái.</summary>
    Left,
    /// <summary>Phải.</summary>
    Right,
}

/// <summary>Pha cuộn mượt (macOS kCGScrollPhase*).</summary>
public enum ScrollPhase
{
    /// <summary>Bắt đầu.</summary>
    Began,
    /// <summary>Tiếp diễn.</summary>
    Changed,
    /// <summary>Kết thúc.</summary>
    Ended,
}

/// <summary>Đầu ra chuột thô của từng nền tảng (SendInput, CGEvent, uinput).</summary>
public interface IMouseOutput : IDisposable
{
    /// <summary>Tên.</summary>
    string Name { get; }
    /// <summary>Khởi tạo.</summary>
    bool Initialize(InjectorContext context);
    /// <summary>Cập nhật màn.</summary>
    void UpdateContext(InjectorContext context);
    /// <summary>Di chuyển con trỏ; <paramref name="dragging"/> = đang giữ nút trái.</summary>
    void MoveTo(double x, double y, bool dragging);
    /// <summary>Nhấn nút.</summary>
    void ButtonDown(MouseButton button, double x, double y);
    /// <summary>Nhả nút.</summary>
    void ButtonUp(MouseButton button, double x, double y);
    /// <summary>
    /// Cuộn mượt. <paramref name="dxPx"/>/<paramref name="dyPx"/> = độ dịch của ngón (px); nội dung đi theo ngón
    /// (dy &gt; 0: ngón đi xuống ⇒ nội dung đi xuống, tức cuộn lên).
    /// </summary>
    void Scroll(double dxPx, double dyPx, ScrollPhase phase);
}

/// <summary>Gửi tổ hợp phím (cử chỉ, zoom).</summary>
public interface IKeyboardInjector : IDisposable
{
    /// <summary>Tên.</summary>
    string Name { get; }
    /// <summary>Khởi tạo.</summary>
    bool Initialize();
    /// <summary>Nhấn rồi nhả tổ hợp phím.</summary>
    void SendChord(KeyChord chord);
}
