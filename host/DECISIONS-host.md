# Quyết định & giả định — TVTouch Host

1. **Thư viện**: chỉ dùng danh sách cho phép (Avalonia 11.3.24 + Avalonia.Desktop + Avalonia.Themes.Fluent, QRCoder 1.6.0, Serilog 4.3 + Sinks.File 7 + Formatting.Compact 3, BouncyCastle.Cryptography 2.6.2, Makaretu.Dns.Multicast 0.27, xUnit). Phụ thuộc bắc cầu của Makaretu: Makaretu.Dns, Common.Logging, IPNetwork2, Tmds.LibC. Không thêm thư viện khác.
2. **Giao diện dựng bằng mã C#** (không XAML) cho gọn và tránh lỗi biên dịch XAML; localization bằng `.resx` (vi trung tính, en) + accessor `L`.
3. **Cạnh QR hiệu chuẩn `s`** = cạnh mã KHÔNG tính quiet zone; quiet zone 4 module trắng vẽ ra ngoài (lấn vào lề m).
4. **Kẹp thời gian trên Host**: `hostReleaseTimeoutMs` hiệu lực trong [50, 250] (không bao giờ quá 250 ms — spec "không kẹt chạm"), `hostReupdateMs` trong [4, 100].
5. **TouchTable**: `move` cho id chưa down ⇒ chỉ phát Down; Up luôn ở vị trí giữ cuối; `up` lặp ⇒ một Up; hover trên id đang giữ ⇒ Up rồi Hover.
6. **Nhiều Sensor**: phiên đầu tiên có hoạt động sở hữu đường ống; gói của phiên khác bị bỏ khi chủ đang giữ điểm. Thiết bị đã biết kết nối lại thay phiên cũ.
7. **Ghép đôi**: QR một lần, xoay sau khi dùng; không cần chấp thuận. Mã 6 số xoay mỗi 5 phút và sau mọi lần dùng đã qua key_confirm (kể cả bị từ chối); MAC sai không xoay mã nhưng tính vào giới hạn 3 lần/60 s toàn cục. Chấp thuận hết hạn 60 s = từ chối. Bắt tay/hello timeout 10 s; phiên idle 10 s.
8. **Chế độ `pairing` lạ** ⇒ `error{no_pairing_offer}` (protocol.md không quy định — cần xác nhận).
9. **"Hiệu chuẩn lại" từ Host**: protocol v1 không có tin H→S yêu cầu hiệu chuẩn ⇒ Host gửi `display_changed{needsRecalibration:true}` cho màn đang chọn (cần xác nhận/hoặc thêm tin vào protocol).
10. **Lưu bí mật**: Windows DPAPI (P/Invoke CryptProtectData, phạm vi user); macOS khoá chủ trong Keychain qua `/usr/bin/security` + AEAD ChaCha20-Poly1305 (khoá chủ lộ ngắn trên dòng lệnh khi tạo lần đầu — chấp nhận); Linux tệp chmod 600.
11. **Bind mạng**: TCP/UDP bind riêng từng địa chỉ IPv4 nội bộ (RFC1918, link-local, loopback), bind lại khi mạng đổi; từ chối kết nối từ IP không nội bộ. DSCP 46 best-effort.
12. **Windows injector**: pointerId cấp theo khe 0..9; mỗi lần gọi gửi đủ mọi điểm đang giữ; Up dùng vị trí đã tiêm cuối; ERROR_NOT_READY thử lại 1 lần; ERROR_INVALID_PARAMETER/WM_DISPLAYCHANGE ⇒ quên trạng thái. Cuộn chuột: 60 px ngón = 1 nấc (120). `timeBeginPeriod(1)`.
13. **Linux uinput**: thiết bị phủ toàn desktop ảo (gốc = góc trên-trái hợp các màn), ABS resolution = đơn vị/mm theo mm/px. Chuột ảo tuyệt đối riêng + bàn phím ảo riêng. REL_WHEEL_HI_RES 120/nấc kèm REL_WHEEL.
14. **macOS**: luôn chế độ Chuột; px→point = px / scale của màn đích; cuộn mượt đơn vị pixel với pha Began/Changed/Ended.
15. **MouseEmulator** hoãn nhấn trái tới khi vượt slop hoặc nhấc ngón (tránh click giả khi 2 ngón chạm / huỷ).
16. **Cử chỉ**: giữ ngón thứ 2/3 ≤ 80 ms để quyết định (2 ngón chạm ở chế độ chuột tới 250 ms); điểm đã giao cho HĐH bị huỷ bằng Up+CANCELED khi nhận ra cử chỉ ≥3 ngón. Chế độ vẽ: 3 ngón vuốt ngang = xoá nét.
17. **Lớp phủ** chỉ hiện khi có nội dung (quan trọng khi không xuyên chuột được, vd Wayland). `calib_shown` sau 2× RequestAnimationFrame + 50 ms.
18. **Màn hình**: Avalonia `Screens`; widthMm/heightMm = 0 (không đọc EDID) ⇒ mm/px theo cỡ inch nhập tay, nếu không có thì 96 dpi × scale.
19. **Xuất log**: zip thư mục log + settings.json; KHÔNG xuất devices.json (chứa bí mật).
