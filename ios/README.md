# TVTouch Sensor (iPhone)

Ứng dụng iPhone biến tivi thành màn hình cảm ứng: camera nhìn ngón tay trên màn, suy luận chạm ngay trên máy, gửi sự kiện chạm (UDP mã hoá) tới TVTouch Host. Xem `docs/SPEC.md`, `docs/AUTOFRAME.md`, `protocol/protocol.md`.

## Yêu cầu
- macOS + Xcode 26 trở lên (Swift 6.2, cần cho RDPKit), [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- iPhone iOS 17+, có camera góc siêu rộng (khuyến nghị iPhone 11 trở lên). LiDAR là tuỳ chọn.
- Máy tính chạy TVTouch Host cùng mạng Wi-Fi.

## Cấu trúc
- `SensorApp/` — SwiftUI (Chào mừng, Chọn máy tính, Căn chỉnh, Hiệu chuẩn, Đang chạy, Cài đặt), `AppModel`, chuỗi `Localizable.xcstrings` (vi + en).
- `Packages/TVTouchKit/` — module: TVTouchProtocol, Transport, TouchEngine, CalibrationKit, CaptureKit, DepthKit, HandTracking, Diagnostics, ReplayCore + công cụ `tvtouch-replay`.
- `scripts/` — sinh project, build IPA. `ExportOptions-*.plist` — mẫu xuất IPA.

## Kiểm thử thư viện (macOS hoặc Linux)
```
cd Packages/TVTouchKit
swift build && swift test
swift run tvtouch-replay synth --out /tmp/session && swift run tvtouch-replay run /tmp/session
```
`run ... --baseline metrics.json` trả mã 1 nếu kém baseline quá 2%.

## Sinh project Xcode
```
export TVTOUCH_BUNDLE_PREFIX=tenban     # mặc định "example" → com.example.tvtouch.sensor
export DEVELOPMENT_TEAM=ABCDE12345      # Team ID, không ghi vào repo
./scripts/xcodegen.sh                   # CFBundleVersion = số commit git
open TVTouchSensor.xcodeproj
```

## Chạy trên máy bằng Apple ID miễn phí
1. Xcode → Settings → Accounts → thêm Apple ID.
2. Chọn target TVTouchSensor → Signing → Team = Personal Team; đổi `TVTOUCH_BUNDLE_PREFIX` thành tên riêng nếu bundle id bị trùng.
3. Cắm iPhone, chọn thiết bị, Run. Trên iPhone: Cài đặt → Cài đặt chung → VPN & Quản lý thiết bị → tin cậy nhà phát triển.
4. Hồ sơ miễn phí hết hạn sau 7 ngày, phải cài lại.

## IPA không ký (Sideloadly / AltStore)
```
./scripts/build-unsigned-ipa.sh   # → build/TVTouchSensor-unsigned.ipa
```
Mở Sideloadly hoặc AltStore, chọn file IPA, đăng nhập Apple ID để ký lại và cài. App không dùng entitlement đặc biệt.

## IPA có ký (Ad Hoc / TestFlight, cần tài khoản trả phí)
```
DEVELOPMENT_TEAM=ABCDE12345 ./scripts/build-signed-ipa.sh adhoc   # method release-testing
DEVELOPMENT_TEAM=ABCDE12345 ./scripts/build-signed-ipa.sh dev     # method debugging
```
UDID các iPhone phải có trong hồ sơ Ad Hoc. TestFlight: Xcode Organizer → Distribute App → App Store Connect.

## Cách dùng
1. Đặt iPhone nằm ngang dưới cạnh tivi, nghiêng ~30°, thấy đủ 4 góc màn. Dùng giá đỡ chắc.
2. Mở Host trên máy tính → "Ghép iPhone" → trên iPhone quét mã QR (hoặc nhập mã 6 số — kém an toàn hơn QR).
3. Màn Căn chỉnh: bấm **Tự căn khung** — app tự chọn ống kính (siêu rộng/rộng), zoom vừa khung, lấy nét, đèn xanh/vàng/đỏ cho độ phủ, độ nét, ánh sáng, góc.
4. **Hiệu chuẩn**: tivi hiện mã QR, lưới điểm, rồi 5 dấu thập — chạm nhẹ vào từng dấu. Sai số chiếu lại phải ≤ 2 px.
5. **Bắt đầu**: chạm nhẹ lên màn tivi. Màn hình tối giản hiện FPS, độ trễ, nhiệt độ, nút tạm dừng lớn.
6. Nếu iPhone bị xê dịch, app tự hiệu chuẩn nhanh lại (tắt được trong Cài đặt).

## Điều khiển trực tiếp qua RDP (không cần Host)
Màn chào → **Điều khiển trực tiếp qua RDP** → nhập IP, cổng (3389), tên đăng nhập (`user` hoặc `DOMAIN\user`), mật khẩu, độ phân giải và cỡ tivi → **Kết nối**. Lần đầu app hỏi chấp nhận dấu vân tay SHA-256 chứng chỉ máy tính, sau đó tự kiểm tra lại. Tiếp theo kéo 4 chấm TL/TR/BR/BL tới 4 góc tivi trên xem trước camera (hoặc **Tự dò khung tivi**) → **Xong, bắt đầu**.
- Thao tác như chuột: chạm = bấm trái, kéo = kéo, giữ yên 600 ms = chuột phải, hai ngón kéo = cuộn, hai ngón chụm/mở = Ctrl+cuộn (zoom), hai ngón chạm = chuột phải.
- Dùng [RDPKit](https://github.com/steelbrain/RDPKit) (RDP thuần Swift). Mật khẩu lưu trong Keychain. App không nhận ảnh màn hình từ máy tính.
- **Giới hạn quan trọng:** Windows Home/Pro khoá màn hình chính khi có phiên RDP, nên tivi sẽ chỉ hiện màn khoá. Chế độ này hợp với máy chia sẻ đúng phiên đang hiện trên tivi: Linux GNOME Remote Desktop (chế độ chia sẻ màn hình), KDE KRdp, hoặc Windows Server có shadow. Không có đa điểm thật, cử chỉ tuỳ biến hay lớp phủ hiệu chuẩn; muốn đủ tính năng hãy dùng TVTouch Host.

## Tivi qua AirPlay (không cần máy tính nối HDMI)
1. Màn chào → biểu tượng AirPlay (hoặc Trung tâm điều khiển → Phản chiếu màn hình) → chọn tivi/Apple TV. Tivi hiện giao diện riêng của TVTouch, không phải bản phản chiếu điện thoại.
2. Tivi tự hiện hướng dẫn "Đặt iPhone dưới mép tivi" và số góc QR camera đang thấy. Đủ 4 góc là tự hiệu chuẩn ngay trên tivi (tiến trình, lưới chấm, chạm thử 5 dấu cộng); lỗi thì ghi lý do và tự thử lại. Hồ sơ được lưu theo độ phân giải tivi và dùng lại nếu iPhone không bị xê dịch.
3. Trên tivi: chọn máy tính đã lưu hoặc **Thêm máy tính** và gõ IP / tài khoản / mật khẩu bằng bàn phím ảo trên tivi. Máy tính được yêu cầu desktop đúng độ phân giải tivi.
4. Dùng như màn cảm ứng thật: chạm, kéo, vuốt, chụm, xoay (MS-RDPEI). **Nút nổi** (kéo đi đâu cũng được) mở menu: Cài đặt (chế độ chạm, độ nhạy, cảm ứng thật, vòng tròn, con trỏ lơ lửng, chế độ nhanh), Đổi máy tính, Bàn phím (gõ vào máy tính), Hiệu chuẩn lại, Tạm dừng, Ngắt kết nối.
- Cần máy tính có RDP server (Windows Pro/Enterprise/Server, Linux xrdp / GNOME Remote Desktop, macOS qua phần mềm RDP server bên thứ ba). Không cần cài TVTouch Host.
- Cảm ứng đa điểm thật cần máy chủ hỗ trợ MS-RDPEI (Windows 8 / Server 2012 trở lên); không có thì tự dùng chuột.

## Giới hạn
- Phát hiện chạm thật dựa vào phản chiếu trên màn bóng; màn mờ chống chói tự chuyển sang "giữ yên để bấm" (hoặc gắn laser vạch Class 1/2 chiếu song song sát màn).
- Hai ngón thẳng hàng theo hướng camera có thể che nhau. Vision có thể bỏ sót tay ở góc nhìn rất xiên.
- iPhone nóng sẽ tự hạ 30 fps/720p; quá nóng sẽ tạm dừng.
- Chạm nhẹ, không ấn mạnh lên tấm nền tivi.
