# TVTouch Host

Ứng dụng máy tính (C# / .NET 8 + Avalonia 11) nhận điểm chạm từ iPhone (TVTouch Sensor) qua mạng LAN và biến chúng thành sự kiện cảm ứng/chuột thật của hệ điều hành. Giao thức: `../protocol/protocol.md`.

## Cấu trúc
| Thư mục | Nội dung |
|---|---|
| `src/Host.Core` | Giao thức (UDP/TCP, tin JSON, URI ghép đôi, QR hiệu chuẩn), mật mã (HKDF, ChaCha20-Poly1305 .NET + BouncyCastle), ghép đôi, máy chủ phiên, TouchTable, ánh xạ toạ độ, cử chỉ, giả lập chuột, chẩn đoán, cài đặt, log, mDNS. Không phụ thuộc UI. |
| `src/Host.Injection.Windows` | `InjectTouchInput` + SendInput (chuột, phím), TabTip |
| `src/Host.Injection.MacOS` | CGEvent (chuột, cuộn mượt có pha, phím), quyền Accessibility |
| `src/Host.Injection.Linux` | `/dev/uinput`: màn cảm ứng MT type B, chuột tuyệt đối, bàn phím |
| `src/Host.Overlay` | Lớp phủ tivi: mẫu hiệu chuẩn, vòng chạm, thông báo, nút bàn phím, trình mở app, vẽ chú thích, bài kiểm tra độ chính xác |
| `src/Host.App` | Ứng dụng: khay hệ thống, các trang, chấp thuận ghép mã, khởi động cùng máy, Ctrl+Alt+T |
| `tests/Host.Tests` | xUnit: test vector chung, TouchTable, fuzz UDP, đầu-cuối với Sensor giả lập, cử chỉ, injector |
| `installer/` | Inno Setup (Windows), .deb + quy tắc udev (Linux), .app/.dmg (macOS) |

## Build & test
```bash
cd host
dotnet build TVTouch.Host.sln -c Release
dotnet test TVTouch.Host.sln -c Release
```

## Publish
```bash
cd host
dotnet publish src/Host.App -c Release -r win-x64   --self-contained -p:PublishSingleFile=true -o ../out/host-win-x64
dotnet publish src/Host.App -c Release -r linux-x64 --self-contained -p:PublishSingleFile=true -o ../out/host-linux-x64
dotnet publish src/Host.App -c Release -r osx-arm64 --self-contained -p:PublishSingleFile=true -o ../out/host-osx-arm64
```

## Cài đặt
- **Windows 10/11**: `iscc installer\windows\TVTouchHost.iss` → bộ cài; mở tường lửa TCP 47800 / UDP 47801 (mạng Private).
- **Linux**: `./installer/linux/build-deb.sh` → `../out/tvtouch-host_1.0.0_amd64.deb`; gói cài quy tắc udev `60-tvtouch-uinput.rules` (cấp quyền /dev/uinput) — đăng xuất/đăng nhập lại sau khi cài.
  ```bash
  sudo apt install ../out/tvtouch-host_1.0.0_amd64.deb
  ```
- **macOS**: `./installer/macos/build-dmg.sh 1.0.0 osx-arm64` (trên Mac). Cần ký Developer ID + notarize (biến `SIGN_ID`, `NOTARY_PROFILE`), rồi cấp quyền *System Settings › Privacy & Security › Accessibility*.

Cấu hình/log: Windows `%APPDATA%\TVTouch`, macOS `~/Library/Application Support/TVTouch`, Linux `~/.config/tvtouch` (ghi đè bằng biến `TVTOUCH_CONFIG_DIR`). Log JSON (CLEF) xoay vòng 10 MB × 5; không bao giờ ghi bí mật ghép đôi/khoá.

Tham số: `--minimized` (khởi động vào khay), `--debug` (log mức Debug).

## Giới hạn
- macOS không có API tiêm chạm công khai ⇒ chỉ chế độ Chuột (CGEvent). Toạ độ px→point chia theo scale của màn; chưa kiểm chứng trên Mac thật.
- Lớp phủ xuyên chuột: Windows (WS_EX_LAYERED|TRANSPARENT|TOPMOST|NOACTIVATE), macOS (ignoresMouseEvents), X11 (input shape rỗng). Wayland: không xuyên chuột được ⇒ lớp phủ chỉ hiện khi có nội dung.
- Linux/Wayland: compositor có thể ánh xạ thiết bị cảm ứng ảo lên một màn cố định (GNOME: Settings › Displays); X11 ánh xạ lên toàn desktop (thiết bị phủ toàn desktop ảo).
- Ctrl+Alt+T toàn cục chỉ trên Windows; macOS/Linux dùng menu khay.
- mDNS (Makaretu.Dns.Multicast 0.27) cần hệ thống hỗ trợ socket IPv6; nếu không, tự tắt khám phá — ghép QR (chứa IP) vẫn dùng được.
- Bàn phím ảo macOS: mở trang cài đặt Trợ năng › Bàn phím (không có API bật trực tiếp). Linux: chạy `onboard`.
- Mọi mã gọi API hệ điều hành chỉ được build/test trên Linux; hành vi thật trên Windows/macOS **chưa kiểm chứng**.
