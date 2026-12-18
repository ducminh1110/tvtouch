using System.Globalization;
using System.Resources;

namespace TVTouch.Host.App.Localization;

/// <summary>
/// Truy cập chuỗi giao diện có kiểu (spec 7.4). Mặc định tiếng Việt (tài nguyên trung tính), tiếng Anh ở Strings.en.resx.
/// Tệp này được sinh cùng các .resx — thêm khoá ở cả ba nơi.
/// </summary>
public static class L
{
    private static readonly ResourceManager Rm = new("TVTouch.Host.App.Localization.Strings", typeof(L).Assembly);

    /// <summary>Ngôn ngữ hiện tại.</summary>
    public static CultureInfo Culture { get; private set; } = new("vi");

    /// <summary>Đặt ngôn ngữ ("vi" | "en").</summary>
    public static void SetLanguage(string? lang)
    {
        Culture = new CultureInfo(lang == "en" ? "en" : "vi");
        CultureInfo.CurrentUICulture = Culture;
        CultureInfo.DefaultThreadCurrentUICulture = Culture;
    }

    /// <summary>Lấy chuỗi theo khoá (trả khoá nếu thiếu).</summary>
    public static string Get(string key) => Rm.GetString(key, Culture) ?? key;

    /// <summary>Định dạng chuỗi theo khoá.</summary>
    public static string F(string key, params object?[] args) => string.Format(Culture, Get(key), args);

    /// <summary>TVTouch Host</summary>
    public static string AppTitle => Get(nameof(AppTitle));
    /// <summary>Trang chủ</summary>
    public static string TabHome => Get(nameof(TabHome));
    /// <summary>Thiết bị</summary>
    public static string TabDevices => Get(nameof(TabDevices));
    /// <summary>Màn hình</summary>
    public static string TabDisplays => Get(nameof(TabDisplays));
    /// <summary>Cử chỉ</summary>
    public static string TabGestures => Get(nameof(TabGestures));
    /// <summary>Chẩn đoán</summary>
    public static string TabDiagnostics => Get(nameof(TabDiagnostics));
    /// <summary>Giới thiệu</summary>
    public static string TabAbout => Get(nameof(TabAbout));
    /// <summary>Đang chờ iPhone kết nối…</summary>
    public static string StatusWaiting => Get(nameof(StatusWaiting));
    /// <summary>Đã kết nối: {0}</summary>
    public static string StatusConnected => Get(nameof(StatusConnected));
    /// <summary>Nhận chạm đang TẮT</summary>
    public static string StatusTouchOff => Get(nameof(StatusTouchOff));
    /// <summary>Không khởi tạo được bộ tạo sự kiện ({0}). Xem README.</summary>
    public static string StatusInjectorFailed => Get(nameof(StatusInjectorFailed));
    /// <summary>Không mở được cổng mạng: {0}</summary>
    public static string StatusBindError => Get(nameof(StatusBindError));
    /// <summary>Ghép đôi iPhone</summary>
    public static string PairTitle => Get(nameof(PairTitle));
    /// <summary>Mở app TVTouch trên iPhone và quét mã QR này.</summary>
    public static string PairQrHint => Get(nameof(PairQrHint));
    /// <summary>Mã 6 số: {0}  (đổi sau {1})</summary>
    public static string PairCode => Get(nameof(PairCode));
    /// <summary>Mã 6 số kém an toàn hơn QR: chỉ dùng khi không quét được, và luôn phải bấm Cho phép trên máy này.</summary>
    public static string PairCodeWeaker => Get(nameof(PairCodeWeaker));
    /// <summary>Địa chỉ: {0}</summary>
    public static string PairAddress => Get(nameof(PairAddress));
    /// <summary>Hiệu chuẩn lại</summary>
    public static string BtnCalibrate => Get(nameof(BtnCalibrate));
    /// <summary>Tạo mã QR mới</summary>
    public static string BtnNewQr => Get(nameof(BtnNewQr));
    /// <summary>Ghép đôi bằng mã</summary>
    public static string ApproveTitle => Get(nameof(ApproveTitle));
    /// <summary>Cho phép iPhone «{0}» điều khiển máy này?</summary>
    public static string ApproveText => Get(nameof(ApproveText));
    /// <summary>Cho phép</summary>
    public static string Allow => Get(nameof(Allow));
    /// <summary>Từ chối</summary>
    public static string Deny => Get(nameof(Deny));
    /// <summary>Chưa có iPhone nào được ghép.</summary>
    public static string DevicesEmpty => Get(nameof(DevicesEmpty));
    /// <summary>Ghép lúc {0:g} · Lần cuối {1}</summary>
    public static string DevicePaired => Get(nameof(DevicePaired));
    /// <summary>chưa</summary>
    public static string Never => Get(nameof(Never));
    /// <summary>Đổi tên</summary>
    public static string Rename => Get(nameof(Rename));
    /// <summary>Thu hồi</summary>
    public static string Revoke => Get(nameof(Revoke));
    /// <summary>Lưu</summary>
    public static string Save => Get(nameof(Save));
    /// <summary>Huỷ</summary>
    public static string Cancel => Get(nameof(Cancel));
    /// <summary>Thêm</summary>
    public static string Add => Get(nameof(Add));
    /// <summary>Sửa</summary>
    public static string Edit => Get(nameof(Edit));
    /// <summary>Xoá</summary>
    public static string Delete => Get(nameof(Delete));
    /// <summary>Chọn màn hình tivi:</summary>
    public static string DisplaysPick => Get(nameof(DisplaysPick));
    /// <summary>Cỡ màn (inch, đường chéo):</summary>
    public static string DisplaysInch => Get(nameof(DisplaysInch));
    /// <summary>{0} · {1}×{2} px · tỉ lệ {3:0.##} · {4}</summary>
    public static string DisplaysInfo => Get(nameof(DisplaysInfo));
    /// <summary>Kích thước thật: {0:0} × {1:0} mm ({2})</summary>
    public static string DisplaysPhysical => Get(nameof(DisplaysPhysical));
    /// <summary>màn chính</summary>
    public static string Primary => Get(nameof(Primary));
    /// <summary>Chế độ nhập:</summary>
    public static string InputMode => Get(nameof(InputMode));
    /// <summary>Cảm ứng thật</summary>
    public static string ModeTouch => Get(nameof(ModeTouch));
    /// <summary>Chuột</summary>
    public static string ModeMouse => Get(nameof(ModeMouse));
    /// <summary>Hiện vòng tròn điểm chạm</summary>
    public static string ShowRings => Get(nameof(ShowRings));
    /// <summary>Hiện nút bàn phím ảo</summary>
    public static string ShowKeyboard => Get(nameof(ShowKeyboard));
    /// <summary>Di chuột khi ngón lơ lửng</summary>
    public static string HoverCursor => Get(nameof(HoverCursor));
    /// <summary>Khởi động cùng máy</summary>
    public static string StartWithOs => Get(nameof(StartWithOs));
    /// <summary>Chế độ vẽ chú thích</summary>
    public static string Annotate => Get(nameof(Annotate));
    /// <summary>Ngôn ngữ (khởi động lại để áp dụng):</summary>
    public static string Language => Get(nameof(Language));
    /// <summary>Cử chỉ do máy này nhận dạng; iPhone không thể ra lệnh chạy chương trình.</summary>
    public static string GesturesHint => Get(nameof(GesturesHint));
    /// <summary>Cử chỉ</summary>
    public static string GestureCol => Get(nameof(GestureCol));
    /// <summary>Hành động</summary>
    public static string ActionCol => Get(nameof(ActionCol));
    /// <summary>Loại hành động</summary>
    public static string ActionType => Get(nameof(ActionType));
    /// <summary>Giá trị (phím / đường dẫn / URL / lệnh)</summary>
    public static string ActionValue => Get(nameof(ActionValue));
    /// <summary>Tham số</summary>
    public static string ActionArgs => Get(nameof(ActionArgs));
    /// <summary>Khôi phục mặc định</summary>
    public static string Defaults => Get(nameof(Defaults));
    /// <summary>Độ trễ p50 {0:0} ms · p95 {1:0} ms · mẫu {2}</summary>
    public static string DiagLatency => Get(nameof(DiagLatency));
    /// <summary>Gói/giây {0:0} · mất gói {1:P1} · lỗi xác thực {2} · lỗi tạo sự kiện {3}</summary>
    public static string DiagRates => Get(nameof(DiagRates));
    /// <summary>iPhone: {0:0} fps · xử lý {1:0.0} ms · nhiệt {2} · pin {3:P0}</summary>
    public static string DiagSensor => Get(nameof(DiagSensor));
    /// <summary>Đồng hồ: lệch {0:0.0} ms · rtt {1:0.0} ms</summary>
    public static string DiagClock => Get(nameof(DiagClock));
    /// <summary>Bài kiểm tra độ chính xác (5×5)</summary>
    public static string AccuracyStart => Get(nameof(AccuracyStart));
    /// <summary>Sai số TB {0:0.0} mm · p95 {1:0.0} mm · lớn nhất {2:0.0} mm</summary>
    public static string AccuracyResult => Get(nameof(AccuracyResult));
    /// <summary>Xuất log…</summary>
    public static string ExportLogs => Get(nameof(ExportLogs));
    /// <summary>Mở thư mục log</summary>
    public static string OpenLogs => Get(nameof(OpenLogs));
    /// <summary>Ghi phiên chạm</summary>
    public static string Record => Get(nameof(Record));
    /// <summary>Dừng ghi</summary>
    public static string StopRecord => Get(nameof(StopRecord));
    /// <summary>Đã xuất: {0}</summary>
    public static string Exported => Get(nameof(Exported));
    /// <summary>TVTouch Host {0}</summary>
    public static string AboutText => Get(nameof(AboutText));
    /// <summary>Giấy phép thư viện</summary>
    public static string Licenses => Get(nameof(Licenses));
    /// <summary>Mở TVTouch</summary>
    public static string TrayOpen => Get(nameof(TrayOpen));
    /// <summary>Bật/tắt nhận chạm (Ctrl+Alt+T)</summary>
    public static string TrayToggle => Get(nameof(TrayToggle));
    /// <summary>Bật/tắt nhận chạm</summary>
    public static string TrayToggleNoHotkey => Get(nameof(TrayToggleNoHotkey));
    /// <summary>Thoát</summary>
    public static string TrayQuit => Get(nameof(TrayQuit));
    /// <summary>Mất kết nối iPhone</summary>
    public static string ToastDisconnected => Get(nameof(ToastDisconnected));
    /// <summary>iPhone «{0}» đã kết nối</summary>
    public static string ToastConnected => Get(nameof(ToastConnected));
    /// <summary>iPhone bị xê dịch, đang hiệu chuẩn lại</summary>
    public static string ToastMoved => Get(nameof(ToastMoved));
    /// <summary>Hiệu chuẩn xong (sai số {0:0.0} px)</summary>
    public static string ToastCalibOk => Get(nameof(ToastCalibOk));
    /// <summary>Hiệu chuẩn thất bại: {0}</summary>
    public static string ToastCalibFail => Get(nameof(ToastCalibFail));
    /// <summary>Đã BẬT nhận chạm</summary>
    public static string ToastTouchOn => Get(nameof(ToastTouchOn));
    /// <summary>Đã TẮT nhận chạm</summary>
    public static string ToastTouchOff => Get(nameof(ToastTouchOff));
    /// <summary>macOS cần quyền Trợ năng: System Settings › Privacy &amp; Security › Accessibility › bật TVTouch Host.</summary>
    public static string MacAccessibility => Get(nameof(MacAccessibility));
    /// <summary>Linux cần quyền ghi /dev/uinput: cài quy tắc udev 60-tvtouch-uinput.rules rồi đăng nhập lại.</summary>
    public static string LinuxUinput => Get(nameof(LinuxUinput));
}
