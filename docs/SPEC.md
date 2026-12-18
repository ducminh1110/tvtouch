# Spec TVTouch: biến tivi thành màn hình cảm ứng bằng iPhone

Bản gốc: Dec 18, 2026. Tệp này là bản lưu của spec trong repo; mọi quyết định khi spec thiếu hoặc mâu thuẫn ghi ở `DECISIONS.md`.

## 1. Tổng quan

TVTouch biến một tivi thường (đang làm màn hình cho máy tính qua HDMI) thành màn hình cảm ứng. iPhone đặt dưới mép tivi quay mặt màn hình, nhận ra ngón tay và gửi toạ độ chạm qua mạng LAN. App trên máy tính nhận toạ độ và tạo sự kiện cảm ứng hoặc chuột thật của hệ điều hành.

Hệ thống gồm hai app: TVTouch Sensor (iPhone, Swift, xuất IPA) và TVTouch Host (máy tính, chủ yếu nhận điều khiển).

### Mục tiêu
- Chạm, kéo, vuốt, chụm hai ngón trên tivi để điều khiển máy tính như màn hình cảm ứng thật.
- Lắp đặt dưới 2 phút: dựng iPhone, mở app, bấm "Hiệu chuẩn".
- Bản MVP không cần phần cứng thêm. Tuỳ chọn nâng cao: iPhone thứ hai ở góc kia, đèn laser vạch tạo mặt phẳng sáng.

### Chỉ số nghiệm thu bản 1.0
| Chỉ số | Mục tiêu (tivi 55", phòng đủ sáng) |
|---|---|
| Sai số vị trí | Trung bình ≤ 15 mm, p95 ≤ 30 mm |
| Độ trễ chạm → sự kiện trên máy tính | p50 ≤ 80 ms, p95 ≤ 120 ms |
| Nhận đúng thao tác chạm | ≥ 95% |
| Chạm ảo (không chạm mà máy nhận) | ≤ 1 lần / 10 phút dùng |
| Số điểm chạm cùng lúc | 2 (một iPhone), 5 (hai iPhone) |
| Tần số gửi sự kiện | 60 Hz, 120 Hz nếu máy hỗ trợ |
| Thời gian hiệu chuẩn | ≤ 10 giây |

### Phạm vi
- Trong phạm vi: app iOS, app Host cho Windows (nền tảng chính), macOS (phụ), Linux (thử nghiệm), giao thức truyền, hiệu chuẩn tự động, công cụ chẩn đoán.
- Ngoài phạm vi bản 1: phát hành App Store (chỉ cài qua Ad Hoc, Development hoặc TestFlight), Android làm cảm biến, điều khiển trực tiếp Android TV, cảm ứng lực.

### Thiết bị hỗ trợ
- iPhone: iOS 17 trở lên, iPhone 12 trở lên. LiDAR (dòng Pro) là tuỳ chọn, app phải chạy đủ chức năng khi không có LiDAR.
- Tivi: 32–85 inch, hiển thị màn hình máy tính qua HDMI (nhân bản hoặc mở rộng).
- Máy tính: Windows 10 1809+ / Windows 11 (cảm ứng đa điểm thật); macOS 13+ (giả lập chuột, cuộn, zoom); Ubuntu 22.04+ (thiết bị cảm ứng ảo qua uinput).

### Thuật ngữ
- Sensor: app trên iPhone. Host: app trên máy tính.
- Homography: ma trận 3×3 đổi toạ độ điểm ảnh camera sang toạ độ màn hình.
- Down / Move / Up: ba trạng thái của một điểm chạm.
- Hover: ngón tay ở gần màn nhưng chưa chạm.
- Session: một lần kết nối Sensor ↔ Host đã ghép đôi.

## 2. Kiến trúc hệ thống

Hệ thống có ba phần: Sensor trên iPhone, Host trên máy tính, và tivi nối máy tính qua HDMI. Giữa iPhone và máy tính chỉ có gói toạ độ nhỏ đi qua Wi-Fi, không có video.

Hiệu chuẩn là một vòng khép kín: Host vẽ mẫu lên tivi, camera iPhone nhìn thấy và tính homography. Khi chạy, gói chạm đi bằng UDP, còn lệnh điều khiển và hiệu chuẩn đi bằng TCP.

### Quyết định kiến trúc
- Xử lý ảnh trên iPhone, không gửi video sang máy tính: ít băng thông, trễ thấp, hình ảnh không rời điện thoại.
- Host một mã nguồn (.NET 8 + Avalonia) cho ba hệ điều hành; chỉ phần tạo sự kiện là riêng từng nền tảng.
- Mỗi gói UDP mang trạng thái đầy đủ của mọi điểm chạm, nên mất gói không làm sai trạng thái.
- Mọi ngưỡng khoảng cách tính bằng milimét trên màn tivi, không phụ thuộc độ phân giải camera hay cỡ tivi.
- Host là bên quyết định cuối: nó tự nhả điểm chạm khi mất tín hiệu, và chỉ nó giữ định nghĩa cử chỉ và hành động.

## 3. Ứng dụng iPhone: TVTouch Sensor

Sensor tự làm toàn bộ việc nhìn và suy luận ngay trên iPhone, rồi chỉ gửi sự kiện chạm (vài trăm byte mỗi khung hình), không gửi video sang máy tính.

### Công nghệ
- Swift 5.10+ (khuyến khích chế độ Swift 6), SwiftUI cho giao diện, Swift Concurrency (actor) cho pipeline.
- AVFoundation (camera), Vision (VNDetectHumanHandPoseRequest, VNDetectBarcodesRequest), Accelerate + simd (toán ma trận), Network.framework (UDP, TCP, Bonjour), Core Image hoặc Metal (tiền xử lý), AVFoundation LiDAR (builtInLiDARDepthCamera, tuỳ chọn).
- Không bắt buộc thư viện bên thứ ba. OpenCV chỉ được thêm nếu tự viết dò điểm hiệu chuẩn quá khó, và phải nằm sau một protocol để thay được.

### Cấu trúc module
| Module | Trách nhiệm |
|---|---|
| SensorApp | SwiftUI, điều hướng, cài đặt, vòng đời app |
| CaptureKit | Cấu hình camera, khoá phơi sáng, phát CVPixelBuffer + timestamp |
| DepthKit | Bản đồ độ sâu LiDAR đồng bộ với khung hình (tuỳ chọn) |
| CalibrationKit | Dò điểm hiệu chuẩn, tính homography, lưu, phát hiện điện thoại bị xê dịch |
| HandTracking | Vision hand pose, lấy đầu ngón tay, độ tin cậy |
| TouchEngine | Phân loại hover/chạm, máy trạng thái, gán ID, lọc nhiễu |
| Transport | Bonjour, ghép đôi, UDP/TCP, mã hoá, đo trễ |
| Diagnostics | Lớp phủ debug, log, ghi lại phiên để phát lại khi kiểm thử |
| TVTouchProtocol | Kiểu gói tin dùng chung (sinh từ schema ở mục 5) |

Mỗi module là một target trong Swift Package nội bộ, có unit test riêng, không phụ thuộc SwiftUI (trừ SensorApp).

### Camera
- Mặc định dùng camera góc siêu rộng (builtInUltraWideCamera) để phủ cả màn tivi. Khi bật LiDAR thì chuyển sang builtInLiDARDepthCamera (đi cùng camera góc rộng) và nhắc người dùng lùi iPhone ra xa hơn.
- Độ phân giải 1920×1080 ở 60 fps. Nếu máy hỗ trợ 1280×720 ở 120 fps thì bật trong "Chế độ nhanh".
- Pixel format kCVPixelFormatType_420YpCbCr8BiPlanarFullRange.
- Sau khi hiệu chuẩn: khoá phơi sáng (thời gian phơi ≤ 1/120 s để ngón tay không nhoè), khoá cân bằng trắng, khoá lấy nét.
- Tắt chống rung video và HDR tự động, vì chúng làm lệch homography.
- Khoá giao diện nằm ngang; ghi hướng camera vào dữ liệu hiệu chuẩn.
- alwaysDiscardsLateVideoFrames = true, hàng đợi riêng QoS .userInteractive.

### Xử lý mỗi khung hình
1. Nhận CVPixelBuffer + presentationTimeStamp.
2. Cắt vùng quan tâm: tứ giác màn hình nới rộng 8%, bỏ phần ảnh bên ngoài.
3. Chạy VNDetectHumanHandPoseRequest (maximumHandCount = 2) trên vùng đã cắt; lấy đầu các ngón có độ tin cậy ≥ 0,3.
4. Với mỗi đầu ngón: ước lượng điểm tiếp xúc (mục 4), chiếu qua homography ra toạ độ màn hình chuẩn hoá 0..1.
5. TouchEngine quyết định trạng thái, gán ID ổn định, lọc nhiễu.
6. Đóng gói, gửi qua Transport, ghi timestamp để đo trễ.

Ngân sách thời gian: ≤ 12 ms mỗi khung ở 60 fps trên iPhone 13.

### LiDAR (tuỳ chọn)
- Chỉ bật được trên máy có LiDAR, mặc định tắt.
- Dùng để: bỏ đầu ngón nằm xa mặt phẳng màn hơn 25 cm (người đi phía sau), ước lượng khoảng cách ngón–màn cho hover, phát hiện iPhone bị xê dịch.
- Không bao giờ dùng LiDAR làm điều kiện duy nhất để kết luận "đã chạm".

### Màn hình giao diện
1. Chào mừng: hướng dẫn đặt máy bằng hình minh hoạ, góc gợi ý.
2. Chọn máy tính: danh sách Bonjour, nhập IP thủ công, quét mã QR ghép đôi hiện trên Host.
3. Căn chỉnh: xem trước camera, khung màn hình phát hiện được, đèn xanh/vàng/đỏ cho độ phủ, độ nét, ánh sáng, góc.
4. Hiệu chuẩn: tiến trình và sai số chiếu lại (pixel).
5. Đang chạy: giao diện tối giản, độ sáng thấp, hiện FPS, độ trễ, nhiệt độ, nút tạm dừng lớn.
6. Cài đặt: độ nhạy chạm, chế độ nhập (chạm thật hoặc giữ yên để bấm), chế độ nhanh, LiDAR, lớp phủ debug, xuất log.

### Chạy liên tục
- isIdleTimerDisabled = true khi đang chạy; hạ độ sáng màn iPhone, khôi phục khi dừng.
- Theo dõi ProcessInfo.thermalState: mức .serious thì hạ xuống 30 fps và 720p; mức .critical thì tạm dừng và báo người dùng.
- Cảnh báo khi pin dưới 20% mà không cắm sạc.
- App vào nền thì iOS dừng camera: gửi gói pause để Host nhả mọi điểm chạm đang giữ.

### Quyền và Info.plist
- NSCameraUsageDescription, NSLocalNetworkUsageDescription.
- NSBonjourServices = _tvtouch._udp, _tvtouch._tcp.
- Không xin quyền vị trí, micro, ảnh.

## 4. Hiệu chuẩn và nhận diện chạm

Host tự hiện mẫu lên tivi để Sensor tính homography trong ≤ 10 giây. Sau đó, việc khó nhất là phân biệt ngón tay đang chạm hay chỉ lơ lửng; spec dùng nhiều bộ dò kết hợp và luôn có chế độ dự phòng "giữ yên để bấm".

### 4.1 Hiệu chuẩn tự động
1. Người dùng chọn trên Host màn hình nào là tivi (khi máy có nhiều màn). Sensor gửi calib_start.
2. Host phủ nền đen toàn màn tivi, hiện 4 mã QR ở 4 góc. Mỗi mã chứa ID góc, độ phân giải màn và nonce của phiên; cạnh mã bằng 12% chiều cao màn.
3. Sensor dùng VNDetectBarcodesRequest lấy 4 góc của mỗi mã, được 16 cặp điểm, tính homography thô bằng DLT có chuẩn hoá Hartley.
4. Tinh chỉnh: Host hiện lưới 6×4 = 24 chấm trắng (đường kính 2% chiều rộng màn), bật/tắt 3 lượt. Sensor lấy ảnh hiệu giữa khung bật và tắt, tìm tâm chấm ở mức dưới pixel.
5. Tính homography cuối bằng RANSAC (ngưỡng 3 px), rồi tối ưu Levenberg–Marquardt để giảm sai số chiếu lại.
6. Chấp nhận khi sai số chiếu lại RMS ≤ 2 px và tìm được ≥ 20/24 chấm. Nếu không đạt, báo đúng lý do (thiếu sáng, bị che, ngoài khung, nhoè) và gợi ý cách chỉnh.
7. Nếu sai số còn lại có quy luật (méo ống kính góc siêu rộng), dựng thêm lưới hiệu chỉnh 6×4 nội suy song tuyến chồng lên homography.
8. Bước chạm thử: Host hiện 5 dấu cộng (4 góc và giữa), người dùng chạm lần lượt. Hệ thống tính độ lệch giữa đầu ngón Vision trả về và điểm thật, lưu thành bảng bù 3×3 nội suy song tuyến.
9. Lưu hồ sơ hiệu chuẩn: homography, lưới hiệu chỉnh, bảng bù chạm, độ phân giải ảnh, hướng máy, ID và độ phân giải màn Host, kích thước tivi (inch), ảnh tham chiếu thu nhỏ, thời điểm.

Giữ isGeometricDistortionCorrectionEnabled = true trên camera góc siêu rộng.

### 4.2 Phát hiện iPhone bị xê dịch
- Mỗi 2 giây, so khung hiện tại với ảnh tham chiếu bằng VNHomographicImageRegistrationRequest, chỉ dùng vùng viền ngoài màn hình (viền tivi, tường) vì nội dung trên màn luôn thay đổi.
- Lệch > 4 px: ngừng gửi chạm, nhả các điểm đang giữ, tự chạy lại hiệu chuẩn nhanh bằng 4 mã QR (< 2 giây). Nhanh thất bại thì yêu cầu hiệu chuẩn đầy đủ.

### 4.3 Đổi pixel sang milimét
- Kích thước tivi lấy từ EDID trên Host nếu có, người dùng xác nhận hoặc nhập số inch.
- Mọi ngưỡng khoảng cách trong TouchEngine tính bằng milimét trên màn, không tính bằng pixel, để chạy đúng với mọi cỡ tivi.

### 4.4 Phân biệt chạm và lơ lửng
Mỗi bộ dò trả về điểm số 0..1 cho từng đầu ngón; bộ kết hợp quyết định trạng thái.

| Bộ dò | Cách làm | Khi nào dùng |
|---|---|---|
| A. Phản chiếu | Lật mẫu ảnh quanh đầu ngón, tìm ảnh phản chiếu bằng tương quan chéo chuẩn hoá; khoảng hở g (px) giữa đầu ngón và ảnh phản chiếu tỉ lệ với độ cao ngón | Mặc định khi màn tivi bóng; tự tắt nếu 10 giây đầu không tìm được phản chiếu |
| B. Laser vạch | Đèn laser vạch chiếu song song, cách mặt màn 3–5 mm; ngón chạm thì sáng lên thành đốm gần bão hoà | Khi người dùng bật "Có laser" trong cài đặt |
| C. Hai iPhone | Tam giác hoá từ hai camera ở hai góc dưới, ra khoảng cách ngón–màn | Bản 1.2, khi ghép thêm iPhone thứ hai |
| D. LiDAR | Loại đầu ngón xa mặt màn > 25 cm; thêm tín hiệu tiến lại gần | Chỉ để lọc và hỗ trợ, không tự kết luận chạm |
| E. Giữ yên để bấm | Không dò chạm: ngón trong vùng màn là con trỏ; giữ yên trong bán kính 8 mm suốt 600 ms là bấm; giữ thêm 600 ms là bắt đầu kéo | Dự phòng, luôn có sẵn |

Quy tắc kết hợp: score = Σ wᵢ·sᵢ trên các bộ dò đang bật (trọng số mặc định A 0,7, B 1,0, C 1,0; D chỉ làm cổng chặn). Chạm xuống khi score ≥ 0,6 trong 2 khung liên tiếp; nhấc lên khi score ≤ 0,4 trong 2 khung liên tiếp. Ngưỡng bộ A mặc định: chạm khi g ≤ 4 px, nhả khi g ≥ 8 px (trễ có chủ đích để không nhấp nháy).

Giai đoạn sau: mô hình Core ML phân loại mảnh ảnh 64×64 quanh đầu ngón (chạm/lơ lửng). Dữ liệu gán nhãn bằng chế độ thu thập: người dùng giữ phím trên Host trong lúc ngón đang chạm thật.

### 4.5 Máy trạng thái điểm chạm
- Trạng thái: không có → lơ lửng → chạm xuống → di chuyển → nhấc lên.
- Mất dấu ngón khi đang chạm: ngoại suy vị trí theo vận tốc tối đa 100 ms; quá thời gian đó thì gửi nhấc lên tại vị trí cuối.
- Gán ID bằng ghép cặp Hungarian theo khoảng cách giữa khung trước và khung này; cổng chặn 80 mm × (dt / 16,7 ms). ID 0–9, dùng lại khi rảnh.
- Vùng chết đầu thao tác (touch slop): sau khi chạm xuống, chưa gửi di chuyển cho tới khi ngón đi quá 4 mm, để bấm không bị biến thành kéo.
- Chống chạm bằng lòng bàn tay: bỏ cả bàn tay nếu có > 3 đầu ngón cùng sát màn; bỏ điểm nằm ngoài màn quá 2%.

### 4.6 Lọc nhiễu và bù trễ
- Bộ lọc One Euro cho mỗi điểm, mỗi trục, tính bằng milimét: min_cutoff = 1,0 Hz, beta = 0,007, d_cutoff = 1,0 Hz, chỉnh được trong cài đặt.
- Không lọc vị trí khung chạm xuống, để điểm bấm đúng chỗ.
- Dự đoán trước theo vận tốc 0–16 ms (mặc định 8 ms) cho thao tác kéo, tắt được.

## 5. Giao thức truyền thông

Sensor và Host nói chuyện qua hai kênh trong mạng LAN: TCP cho lệnh điều khiển cần chắc chắn tới nơi, UDP cho sự kiện chạm 60–120 gói mỗi giây. Cả hai kênh mã hoá bằng khoá tạo lúc ghép đôi.

### 5.1 Khám phá và ghép đôi
- Host quảng bá Bonjour _tvtouch._tcp ở cổng TCP 47800, bản ghi TXT gồm v=1, name, os, id. Cổng UDP mặc định 47801.
- Ghép đôi bằng QR (mặc định): Host hiện mã chứa tvtouch://pair?h=<ip>:47800&id=<hostId>&k=<bí mật 32 byte, base64url>. Sensor quét bằng camera.
- Ghép đôi thủ công: Host hiện mã 6 số, người dùng nhập trên iPhone, và Host luôn hỏi lại "Cho phép iPhone «tên» điều khiển máy này?". Chế độ này yếu hơn QR, ghi rõ trong giao diện.
- Mỗi phiên: hai bên gửi nonce ngẫu nhiên 16 byte; khoá phiên = HKDF-SHA256(bí mật ghép đôi, salt = nonceSensor‖nonceHost, info = "tvtouch v1 session"), tách ra khoá TCP và khoá UDP. Tin key_confirm chứa HMAC của transcript để xác nhận hai bên cùng khoá.
- Mã hoá ChaCha20-Poly1305 (CryptoKit trên iOS; trên Host dùng ChaCha20Poly1305 của .NET khi IsSupported, nếu không thì BouncyCastle.Cryptography).
- Host lưu danh sách thiết bị đã ghép, cho phép thu hồi.

### 5.2 Kênh TCP: lệnh điều khiển
Khung tin: 4 byte độ dài (big-endian) + nonce 12 byte + bản mã JSON UTF-8 + tag 16 byte. Mọi tin có type, id (số tăng dần) và ts.

| Tin | Chiều | Nội dung |
|---|---|---|
| hello | S→H | Phiên bản giao thức, model iPhone, phiên bản app, khả năng (LiDAR, fps tối đa) |
| hello_ack | H→S | Phiên bản Host, hệ điều hành, danh sách màn hình {id, name, widthPx, heightPx, widthMm, heightMm, scale, isPrimary}, tính năng hỗ trợ (đa điểm, cử chỉ), cổng UDP |
| select_display | hai chiều | ID màn hình là tivi |
| calib_show | S→H | Mẫu cần hiện: qr hoặc dots, lượt, toạ độ chấm |
| calib_shown | H→S | Đã hiện xong (sau vsync + 50 ms), kèm thời điểm |
| calib_result | S→H | Sai số RMS, đạt hay không, lý do |
| calib_hide | S→H | Tắt lớp phủ hiệu chuẩn |
| config | hai chiều | Cài đặt chạm đồng bộ (độ nhạy, chế độ nhập, bộ lọc) |
| state | S→H | running, paused, recalibrating, kèm lý do |
| ping / pong | hai chiều | t1, t2, t3 để tính lệch đồng hồ |
| stats | S→H | Mỗi giây: fps, ms xử lý, nhiệt, pin, số gói gửi |
| bye | hai chiều | Kết thúc phiên |

### 5.3 Kênh UDP: sự kiện chạm
Gói nhị phân little-endian, tối đa 10 điểm chạm. Phần đầu (từ magic tới seq) là dữ liệu xác thực kèm (AAD); phần còn lại được mã hoá; nonce = 4 byte muối phiên + 8 byte seq.

| Trường | Kiểu | Ghi chú |
|---|---|---|
| magic | u16 | 0x5454 ("TT") |
| version | u8 | 1 |
| flags | u8 | bit0 tạm dừng, bit1 đang hiệu chuẩn, bit2 nhịp tim |
| seq | u32 | Tăng dần, bỏ gói có seq cũ hơn gói đã nhận |
| captureTimeUs | u64 | Thời điểm chụp khung, đồng hồ Sensor |
| count | u8 | Số điểm chạm (0–10) |
| mỗi điểm: id | u8 | 0–9 |
| mỗi điểm: state | u8 | 0 lơ lửng, 1 chạm xuống, 2 di chuyển, 3 nhấc lên |
| mỗi điểm: x, y | u16, u16 | Toạ độ chuẩn hoá 0–65535 trên màn tivi |
| mỗi điểm: confidence | u8 | 0–255 |
| mỗi điểm: hoverMm | u8 | Khoảng cách ước lượng tới màn, 255 = không biết |
| mỗi điểm: sizeMm | u16 | Đường kính vùng chạm ước lượng ×10 |

Quy tắc:
- Mỗi gói mang trạng thái đầy đủ của mọi điểm đang hoạt động, không gửi phần chênh, nên mất gói vẫn không sai trạng thái.
- Trạng thái nhấc lên được gửi lặp trong 3 gói liên tiếp rồi mới bỏ điểm đó.
- Không có điểm nào thì gửi gói nhịp tim 10 Hz. Host không nhận gói nào trong 250 ms thì tự nhả mọi điểm chạm (an toàn, tránh "kẹt" kéo).
- Gói tối đa 17 byte đầu + 10 × 10 byte mỗi điểm + 16 byte tag = 133 byte.

### 5.4 Đồng bộ đồng hồ và đo trễ
- ping mỗi 2 giây; lệch đồng hồ = ((t2 − t1) + (t3 − t4)) / 2, lấy mẫu có thời gian khứ hồi nhỏ nhất trong 8 mẫu gần nhất.
- Host tính trễ = thời điểm tạo sự kiện trên hệ điều hành − (captureTimeUs + lệch), hiện trên giao diện và ghi log.

### 5.5 Đường truyền
- Mặc định Wi-Fi cùng mạng, khuyến nghị băng 5 GHz. Socket UDP dùng serviceClass = .interactiveVoice trên iOS và DSCP 46 trên Host.
- Bản 1.1: kết nối qua cáp USB bằng usbmux. Ở chế độ này iPhone làm server, Host kết nối vào cổng 47800 qua usbmuxd (Windows cần Apple Mobile Device Support). Cùng định dạng tin, chỉ đổi lớp vận chuyển.

## 6. Ứng dụng máy tính: TVTouch Host

Host nhận gói chạm và biến chúng thành sự kiện cảm ứng thật của hệ điều hành. Ngoài ra Host hiện lớp phủ hiệu chuẩn trên tivi, chạy ở khay hệ thống, và có thêm cử chỉ tuỳ biến, bàn phím ảo, trình mở app và công cụ chẩn đoán.

### 6.1 Công nghệ
Một mã nguồn chung: .NET 8 + Avalonia UI 11 cho Windows, macOS và Linux. Phần tạo sự kiện riêng từng nền tảng nằm sau interface ITouchInjector.

| Nền tảng | Cách tạo sự kiện | Mức hỗ trợ |
|---|---|---|
| Windows 10 1809+ / 11 (chính) | InitializeTouchInjection(10, TOUCH_FEEDBACK_DEFAULT) + InjectTouchInput qua P/Invoke | Đa điểm thật: chạm, kéo, vuốt, chụm, xoay, cử chỉ cạnh màn hình của Windows |
| macOS 13+ | CGEvent chuột (nhấn, kéo, thả), cuộn mượt bằng sự kiện cuộn có pha, qua P/Invoke CoreGraphics | Một điểm như chuột; hai ngón thành cuộn; chụm thành Cmd+ / Cmd−. Cần quyền Accessibility |
| Ubuntu 22.04+ | Thiết bị cảm ứng ảo qua /dev/uinput (giao thức đa điểm loại B) | Đa điểm; người dùng gán thiết bị vào đúng màn hình (X11: xinput map-to-output) |

### 6.2 Module
| Module | Trách nhiệm |
|---|---|
| Host.Core | Bonjour, giao thức, mã hoá, quản lý phiên, bảng điểm chạm, ánh xạ toạ độ, nhận dạng cử chỉ tuỳ biến |
| Host.Injection.Windows / .MacOS / .Linux | Cài ITouchInjector cho từng nền tảng |
| Host.Overlay | Cửa sổ phủ toàn màn tivi: mẫu hiệu chuẩn, vòng tròn điểm chạm, thông báo |
| Host.App | Avalonia: khay hệ thống, cửa sổ cài đặt, ghép đôi, chẩn đoán |
| Host.Tests | Unit test và test phát lại phiên đã ghi |

### 6.3 Ánh xạ toạ độ
- Toạ độ chuẩn hoá (0–65535) đổi ra pixel vật lý của màn hình đã chọn: px = bounds.Left + x / 65535 × bounds.Width, tương tự với y.
- Windows: khai báo DPI awareness PerMonitorV2 trong manifest, dùng pixel vật lý khi tạo sự kiện.
- Màn nhân bản (laptop + tivi khác độ phân giải): dùng biên của màn nguồn.
- Nghe sự kiện đổi cấu hình màn hình (WM_DISPLAYCHANGE, NSApplicationDidChangeScreenParametersNotification, RandR). Đổi độ phân giải cùng tỉ lệ khung: giữ hiệu chuẩn. Đổi tỉ lệ khung hoặc mất màn: báo Sensor và yêu cầu hiệu chuẩn lại.

### 6.4 Từ gói chạm ra sự kiện hệ điều hành
Windows
- Mỗi điểm thành một POINTER_TOUCH_INFO, pointerId = id. Chạm xuống: DOWN | INRANGE | INCONTACT. Di chuyển: UPDATE | INRANGE | INCONTACT. Nhấc lên: UP.
- touchMask = CONTACTAREA | PRESSURE; rcContact tính từ sizeMm; pressure = 512.
- Mọi điểm đang hoạt động được gửi trong một lời gọi InjectTouchInput mỗi khung.
- Đang giữ mà chưa có gói mới: tự gửi lại UPDATE mỗi 16 ms để Windows không huỷ điểm chạm, tối đa tới mốc an toàn 250 ms.
- Lơ lửng: tuỳ chọn di chuyển con trỏ chuột theo ngón (SendInput), để người dùng thấy mình đang chỉ vào đâu.

macOS
- Điểm đầu tiên thành chuột trái: nhấn, kéo, thả, gửi vào kCGHIDEventTap.
- Hai điểm: dịch chuyển trọng tâm thành cuộn mượt (có pha began/changed/ended); khoảng cách đổi quá 15% thành Cmd+ hoặc Cmd−.
- Giữ yên 600 ms thành chuột phải (chỉnh được).
- Lần đầu chạy: gọi AXIsProcessTrustedWithOptions để xin quyền Accessibility, hướng dẫn bằng hình.

Linux
- Tạo thiết bị uinput với ABS_MT_SLOT, ABS_MT_TRACKING_ID, ABS_MT_POSITION_X/Y (khoảng = kích thước màn), BTN_TOUCH, INPUT_PROP_DIRECT.
- Gói cài đặt kèm luật udev cấp quyền /dev/uinput cho nhóm người dùng.

### 6.5 Lớp phủ trên tivi
- Cửa sổ toàn màn tivi, luôn trên cùng, không nhận chuột (Windows: WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOPMOST | WS_EX_NOACTIVATE; macOS: mức cửa sổ .screenSaver, ignoresMouseEvents = true; X11: input shape rỗng).
- Chế độ hiệu chuẩn: nền đen đục, vẽ mã QR và chấm theo pixel vật lý chính xác, không qua co giãn DPI.
- Chế độ hiển thị chạm (bật/tắt): vòng tròn tại mỗi điểm, gợn sóng khi chạm xuống.
- Thông báo ngắn: "Mất kết nối iPhone", "iPhone bị xê dịch, đang hiệu chuẩn lại".

### 6.6 Tính năng tích hợp
| Tính năng | Mô tả | Bản |
|---|---|---|
| Khay hệ thống | Trạng thái kết nối, bật/tắt nhận chạm (Ctrl+Alt+T), hiệu chuẩn lại, mở cài đặt | 1.0 |
| Chế độ nhập | Cảm ứng thật (Windows, Linux) hoặc Chuột (mọi nền tảng) | 1.0 |
| Cử chỉ tuỳ biến | Bảng ánh xạ cử chỉ → hành động. Mặc định: 3 ngón vuốt lên mở Task View / Mission Control; 3 ngón vuốt xuống hiện desktop; 2 ngón chạm là chuột phải (chế độ Chuột). Hành động: phím tắt, mở app, mở URL, chạy lệnh | 1.0 |
| Bàn phím ảo | Nút nổi trên lớp phủ mở bàn phím ảo của hệ điều hành (Windows: bàn phím cảm ứng; macOS: Accessibility Keyboard; Linux: Onboard) | 1.0 |
| Trình mở app | Lưới ô lớn các app và URL hay dùng, mở bằng 4 ngón vuốt lên, hợp cho tivi phòng khách | 1.1 |
| Vẽ chú thích | Vẽ tạm lên màn hình bằng ngón khi trình chiếu, 3 ngón vuốt ngang để xoá | 1.1 |
| Chẩn đoán | Bản đồ nhiệt sai số, đồ thị độ trễ, fps, tỉ lệ mất gói; ghi log; bài kiểm tra độ chính xác hiện mục tiêu ngẫu nhiên | 1.0 |
| Khởi động cùng máy | Tuỳ chọn, mặc định tắt | 1.0 |
| Tự cập nhật | Kiểm tra bản mới, tải và cài | 1.1 |

Cử chỉ tuỳ biến do Host tự nhận dạng từ dòng điểm chạm, rồi nuốt các điểm thuộc cử chỉ đó để không gửi trùng sang hệ điều hành.

### 6.7 Màn hình Host
1. Trang chủ: trạng thái, mã QR ghép đôi, mã 6 số, nút hiệu chuẩn.
2. Thiết bị: iPhone đã ghép, đổi tên, thu hồi.
3. Màn hình: chọn tivi, nhập cỡ inch, xem độ phân giải.
4. Cử chỉ: bảng ánh xạ cử chỉ, thêm/sửa/xoá.
5. Chẩn đoán: số liệu trực tiếp, bài kiểm tra độ chính xác, xuất log.
6. Giới thiệu: phiên bản, giấy phép thư viện.

## 7. Yêu cầu phi chức năng

Tổng độ trễ từ lúc chụp khung tới lúc hệ điều hành nhận sự kiện phải đạt p50 ≤ 80 ms; không bao giờ được để điểm chạm bị kẹt; không hình ảnh nào rời iPhone.

### 7.1 Ngân sách độ trễ
| Chặng | Ngân sách |
|---|---|
| Phơi sáng + đọc cảm biến camera | 8–16 ms (60 fps), 4–8 ms (120 fps) |
| Xử lý trên Sensor | ≤ 12 ms |
| Mạng Wi-Fi LAN | ≤ 10 ms p50, ≤ 30 ms p95 |
| Host giải mã + tạo sự kiện | ≤ 2 ms |
| Xác nhận chạm (2 khung liên tiếp) | 17 ms (60 fps), 8 ms (120 fps) |

### 7.2 Tài nguyên và độ bền
- Sensor chạy liên tục 2 giờ ở 60 fps trên iPhone 13 đang sạc, phòng 25°C, mà không chạm mức nhiệt .critical.
- Host dùng ≤ 3% CPU và ≤ 150 MB RAM khi đang nhận chạm.
- Mất Wi-Fi: tự kết nối lại trong ≤ 3 giây sau khi mạng có lại, không cần ghép đôi lại.
- Không điểm chạm nào được giữ quá 250 ms khi không có gói mới; Sensor bị tắt đột ngột thì Host vẫn nhả hết.
- Host bắt mọi lỗi tạo sự kiện, ghi log và tiếp tục chạy; không sập vì một gói hỏng.

### 7.3 Bảo mật và riêng tư
- Video và ảnh chỉ xử lý trên iPhone. Ngoại lệ duy nhất: người dùng tự bấm xuất gói debug có ảnh, kèm cảnh báo.
- Chỉ chạy trong LAN; không máy chủ đám mây, không thu thập số liệu sử dụng.
- Host chỉ lắng nghe trên giao diện mạng nội bộ, từ chối thiết bị chưa ghép đôi, giới hạn 3 lần nhập sai mã 6 số mỗi phút.
- Sensor chỉ gửi được điểm chạm và lệnh hiệu chuẩn. Mọi hành động mạnh (chạy lệnh, mở app) chỉ được định nghĩa trên Host; Sensor không thể yêu cầu Host chạy lệnh.
- Bí mật ghép đôi lưu trong Keychain (iOS, macOS), DPAPI (Windows), tệp quyền 600 (Linux).

### 7.4 Ngôn ngữ, log, an toàn
- Giao diện tiếng Việt và tiếng Anh: String Catalog (.xcstrings) trên iOS, tệp .resx trên Host.
- Log JSON có cấu trúc, xoay vòng 10 MB × 5 tệp, không chứa ảnh.
- Giao diện nhắc chạm nhẹ, không ấn mạnh lên tấm nền LCD/OLED. Hướng dẫn laser chỉ khuyên loại công suất thấp (Class 1 hoặc 2) và chiếu song song màn hình, không hướng vào mắt.

## 8. Cấu trúc repo, build và xuất IPA

Toàn bộ dự án nằm trong một repo. Project iOS sinh bằng XcodeGen từ project.yml (AI không tự viết tệp .xcodeproj). IPA xuất được theo hai đường: có ký bằng tài khoản Apple Developer, hoặc không ký rồi ký lại bằng công cụ sideload.

### 8.1 Cấu trúc repo
```
tvtouch/
  protocol/        protocol.md + test-vectors/*.json (byte hex + giá trị giải mã)
  ios/
    project.yml    cấu hình XcodeGen
    SensorApp/     SwiftUI app
    Packages/TVTouchKit/  CaptureKit, CalibrationKit, HandTracking, TouchEngine, Transport, ...
    Tests/
    ExportOptions-adhoc.plist, ExportOptions-dev.plist
  host/
    TVTouch.Host.sln
    src/Host.Core, Host.Injection.*, Host.Overlay, Host.App
    tests/Host.Tests
  tools/           replay (phát lại phiên), packet-fuzzer, latency-analyzer
  .github/workflows/  ios.yml, host.yml
```
Các tệp test-vectors dùng chung cho test Swift và C#, để hai bên chắc chắn đọc/ghi gói tin giống hệt nhau.

### 8.2 Cấu hình iOS
- Bundle ID com.<tên-bạn>.tvtouch.sensor, deployment target iOS 17.0, chỉ iPhone, khoá hướng ngang.
- CFBundleVersion lấy từ số commit git; CFBundleShortVersionString theo semver.
- Signing: DEVELOPMENT_TEAM đọc từ biến môi trường, không ghi cứng vào repo.

### 8.3 Xuất IPA có ký
Cần tài khoản Apple Developer Program trả phí cho Ad Hoc hoặc TestFlight. Tài khoản Apple ID miễn phí chỉ cài thẳng từ Xcode vào máy của mình, hồ sơ hết hạn sau 7 ngày.
```
cd ios
xcodegen generate
xcodebuild -scheme TVTouchSensor -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/TVTouchSensor.xcarchive archive
xcodebuild -exportArchive \
  -archivePath build/TVTouchSensor.xcarchive \
  -exportOptionsPlist ExportOptions-adhoc.plist \
  -exportPath build/ipa
```
ExportOptions-adhoc.plist dùng method = release-testing (tên cũ ad-hoc); bản dev dùng debugging (tên cũ development). UDID các iPhone đích phải có trong hồ sơ Ad Hoc.

### 8.4 Xuất IPA không ký (để ký lại bằng công cụ sideload)
```
xcodebuild -scheme TVTouchSensor -configuration Release -sdk iphoneos \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
mkdir -p build/Payload
cp -R build/Build/Products/Release-iphoneos/TVTouchSensor.app build/Payload/
(cd build && zip -qr TVTouchSensor-unsigned.ipa Payload)
```
IPA này chưa cài được; người dùng ký lại bằng công cụ như Sideloadly hoặc AltStore với Apple ID của họ. App không dùng entitlement đặc biệt nào, nên ký lại bằng Apple ID miễn phí vẫn chạy đủ tính năng.

### 8.5 Đóng gói Host
| Nền tảng | Lệnh build | Gói cài | Ghi chú |
|---|---|---|---|
| Windows | dotnet publish -c Release -r win-x64 --self-contained -p:PublishSingleFile=true | Inno Setup hoặc MSIX | Không ký số thì SmartScreen cảnh báo. Muốn chạm vào cửa sổ chạy quyền admin cần uiAccess=true, ký số và cài trong Program Files; bản 1.0 chấp nhận giới hạn này |
| macOS | dotnet publish -c Release -r osx-arm64 (và osx-x64) | .app trong .dmg | Ký Developer ID + notarize để phát hành; quyền Accessibility gắn với chữ ký nên mỗi lần đổi chữ ký phải cấp lại |
| Linux | dotnet publish -c Release -r linux-x64 --self-contained | .deb kèm luật udev | AppImage tuỳ chọn |

### 8.6 CI
- ios.yml chạy trên runner macOS: XcodeGen, build, unit test trên simulator, xuất IPA không ký làm artifact. Ký thật chỉ chạy khi có secret chứng chỉ.
- host.yml chạy ma trận Windows, macOS, Ubuntu: build, test, publish, đính kèm gói cài.
- Cả hai chạy test bằng protocol/test-vectors.

## 9. Lộ trình, kiểm thử và nghiệm thu

Làm theo 5 giai đoạn, mỗi giai đoạn chỉ bắt đầu khi cổng trước đó đạt. Giai đoạn 1 cố ý chưa làm chạm thật, để kiểm tra độ chính xác vị trí trước. Mỗi cổng đo bằng bài kiểm tra ở 9.2; bản 1.0 chỉ phát hành khi đạt đủ bảng chỉ số ở mục 1.

### 9.1 Kiểm thử tự động
- Unit test: homography DLT trên điểm tổng hợp (sai số < 1e-6), bộ lọc One Euro, máy trạng thái (chuỗi đầu vào → chuỗi sự kiện mong đợi), ghép cặp Hungarian, mã hoá và giải mã gói, test vectors.
- Test phát lại: thư viện ≥ 20 phiên ghi (video + nhãn chạm gán tay), phủ tivi bóng và mờ, phòng sáng và tối, một và hai tay, kéo nhanh. CI báo precision/recall chạm và sai số vị trí, fail khi tệ hơn bản trước quá 2%.
- Test Host: injector giả ghi lại lệnh, kiểm tra thứ tự down/update/up, tự nhả khi mất gói 250 ms, fuzz gói UDP hỏng mà không sập.

### 9.2 Kiểm thử trên thiết bị thật
1. Độ chính xác: Host hiện 25 mục tiêu lưới 5×5, chạm mỗi mục 3 lần; ra sai số trung bình, p95 và bản đồ nhiệt theo vùng.
2. Độ trễ: quay video 240 fps cảnh ngón chạm và vòng tròn lớp phủ hiện lên; đếm khung từ lúc chạm tới lúc vòng hiện. Ghi riêng trễ hiển thị của tivi (bật Game Mode khi đo).
3. Chạm ảo: 10 phút di chuyển tay sát màn mà không chạm, đếm sự kiện sai.
4. Độ bền: chạy 2 giờ, ghi nhiệt độ, fps, số lần rớt kết nối.
5. Thao tác thật: kéo thả tệp, cuộn trang web, chụm để phóng ảnh, vẽ trong Paint, gõ bằng bàn phím ảo, vuốt 3 ngón.

Ma trận thiết bị tối thiểu: iPhone 12, iPhone 13, một máy Pro có LiDAR; tivi 43" màn mờ, 55" màn bóng, 65"; Windows 11, macOS 14, Ubuntu 24.04.

## 10. Rủi ro, câu hỏi mở và quy tắc cho AI viết code

Rủi ro lớn nhất là bộ dò chạm không đủ tin cậy trên tivi màn mờ; vì vậy chế độ "giữ yên để bấm" phải chạy tốt từ giai đoạn đầu.

### 10.1 Rủi ro
| Rủi ro | Ảnh hưởng | Giảm thiểu |
|---|---|---|
| Tivi màn mờ chống chói, không thấy phản chiếu | Bộ dò A không chạy | Tự chuyển sang "giữ yên để bấm"; gợi ý laser vạch |
| Vision bỏ sót tay ở góc nhìn xiên hoặc tay bị che một phần | Mất chạm, kéo bị đứt | Ngoại suy 100 ms; thu dữ liệu bằng chế độ ghi; cân nhắc mô hình Core ML riêng |
| iPhone nóng, hạ xung | Giảm fps, tăng trễ | Tự hạ 30 fps, 720p; khuyên tháo ốp, để thoáng |
| Wi-Fi giật | Trễ p95 vượt 120 ms | Luôn dùng gói mới nhất, không bộ đệm; chế độ cáp USB bản 1.1 |
| Windows huỷ điểm chạm giả lập hoặc chặn cửa sổ admin (UIPI) | Kéo bị đứt, không chạm được app admin | Gửi lại UPDATE mỗi 16 ms; ghi rõ giới hạn admin |
| macOS không hỗ trợ màn cảm ứng | Cử chỉ đa điểm bị hạn chế | Chế độ Chuột + cuộn + phím zoom |
| Hai ngón thẳng hàng che nhau | Chụm sai | Chấp nhận ở bản 1.0; iPhone thứ hai ở bản 1.2 |
| Hồ sơ ký miễn phí hết hạn sau 7 ngày | Phải cài lại định kỳ | Khuyên dùng tài khoản Apple Developer trả phí |

### 10.2 Câu hỏi mở
- Cỡ và loại mặt màn (bóng hay mờ) của tivi chính là gì?
- Windows có chắc là nền tảng Host chính không?
- Có chấp nhận phần cứng phụ (laser vạch, giá đỡ iPhone) không?
- Dùng cá nhân hay phát hành cho người khác (ảnh hưởng tới ký số và cách cài)?

### 10.3 Quy tắc cho AI viết code
1. Làm đúng thứ tự các giai đoạn ở mục 9. Mỗi giai đoạn kết thúc bằng bản build chạy được, test xanh và README cập nhật.
2. Viết protocol/ và test vectors trước tiên; Swift và C# phải cùng qua test vectors trước khi làm tiếp.
3. Không đoán API. API Apple hoặc Windows nào chưa chắc thì kiểm tra tài liệu chính thức và ghi nguồn trong comment.
4. Mọi tham số (ngưỡng, trọng số, bộ lọc, thời gian) gom vào một kiểu TouchConfig có giá trị mặc định đúng như spec, chỉnh được qua tin config.
5. Code xử lý ảnh phải test được không cần camera: đầu vào từ video hoặc chuỗi ảnh ghi sẵn qua tools/replay.
6. Thư viện cho phép: iOS không cần thư viện ngoài (OpenCV tuỳ chọn, sau protocol); Host dùng Avalonia, Makaretu.Dns.Multicast (mDNS), QRCoder, Serilog, BouncyCastle.Cryptography, xUnit. Thêm thư viện khác phải ghi lý do vào DECISIONS.md.
7. Spec thiếu hoặc mâu thuẫn: chọn cách đơn giản nhất, ghi vào DECISIONS.md, làm tiếp, không dừng lại hỏi.
8. Log ở mọi ranh giới module; không log ảnh, không log bí mật ghép đôi.
9. Bàn giao mỗi giai đoạn: mã nguồn, README build và cài, IPA không ký, gói cài Host Windows, báo cáo số đo so với chỉ số nghiệm thu.
