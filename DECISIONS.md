# DECISIONS

Ghi lại các chỗ spec thiếu/mâu thuẫn và lựa chọn đã chốt (quy tắc 10.3.7), cùng lý do thêm thư viện (10.3.6).

## Giao thức

| # | Vấn đề | Quyết định | Lý do |
|---|---|---|---|
| P1 | Spec nói "17 byte đầu" nhưng AAD chỉ là "magic tới seq" | AAD = 8 byte (magic, version, flags, seq). `captureTimeUs` + `count` (9 byte) nằm trong phần mã hoá. Tổng đầu 17 byte giữ đúng | Khớp cả hai câu của spec; 133 byte tối đa vẫn đúng |
| P2 | "nonce = 4 byte muối + 8 byte seq" trong khi seq là u32 | `nonce = udpSalt(4) ‖ u64le(seq)` | Đơn giản, cùng endianness với gói |
| P3 | Nonce phiên phải trao đổi trước khi có khoá | Hai tin đầu tiên (`session_init`, `session_init_ack`) là khung bản rõ `u32be len ‖ JSON` | Không cách nào khác mà không cần PAKE |
| P4 | "Tách ra khoá TCP và khoá UDP" | HKDF L=100: tcpKey, udpKey, confirmKey (HMAC key_confirm), udpSalt | Tách khoá theo mục đích; confirmKey không dùng để mã hoá |
| P5 | Một khoá TCP cho cả hai chiều | Nonce TCP 12 byte ngẫu nhiên mỗi khung | Lưu lượng TCP rất nhỏ, xác suất trùng nonce 96 bit không đáng kể |
| P6 | Ghép bằng mã 6 số không có cơ chế mật mã | `pairingSecret = HKDF(code, salt=hostId)`; sau khi người dùng cho phép, Host gửi `pair_complete` với bí mật ngẫu nhiên mới | Spec chấp nhận "yếu hơn QR"; bí mật mới làm các phiên sau không phụ thuộc mã 6 số |
| P7 | Bí mật QR dùng lại được không | Dùng một lần, ghép xong Host gửi `pair_complete` và sinh QR mới | Ảnh chụp QR cũ không còn giá trị |
| P8 | Gói UDP không có ID phiên | Host chọn phiên theo IP nguồn rồi thử giải mã | Chỉ có 1–2 phiên; giữ đúng định dạng spec |
| P9 | Spec có `calib_start` ở 4.1 nhưng bảng 5.2 không có | Thêm `calib_start{mode}`; thêm `key_confirm`, `pair_pending`, `pair_complete`, `display_changed`, `error` | Cần cho luồng thực tế; bên nhận bỏ qua type lạ nên tương thích |
| P10 | Ý nghĩa `ts` | µs theo đồng hồ đơn điệu của bên gửi (Sensor: cùng đồng hồ `captureTimeUs`) | Cần cho đo trễ |
| P11 | "Độ nhạy chạm" chưa định nghĩa | `sensitivity` 0..1 (mặc định 0,5): ngưỡng hiệu dụng = `touchDownScore − (sensitivity−0,5)×0,2` và `touchUpScore − (sensitivity−0,5)×0,2` | Một thanh trượt, mặc định đúng giá trị spec |
| P12 | Hướng ping | Cả hai bên đều có thể ping; Host ping mỗi 2 s để tính offset dùng cho đo trễ | Spec ghi "hai chiều" |
| P13 | Mã QR hiệu chuẩn chứa gì | `TVT1:<TL\|TR\|BR\|BL>:<W>x<H>:<nonce8hex>`, lề 2% chiều cao | Ngắn → mã QR ít module, dễ đọc từ xa |

## Tự khung hình (yêu cầu bổ sung)

| # | Vấn đề | Quyết định | Lý do |
|---|---|---|---|
| A1 | Dùng camera ảo dual-wide để tự đổi ống kính? | Không. Dùng camera vật lý (siêu rộng hoặc rộng) do `AutoFramer` chọn | Camera ảo tự đổi ống kính và không khoá được `lensPosition` (tài liệu Apple, xem RESEARCH.md) → phá homography |
| A2 | Zoom tối đa | `min(videoZoomFactorUpscaleThreshold, autoframeMaxZoom=2)` | Không phóng to mất nét |
| A3 | Đổi zoom/focus sau hiệu chuẩn | Khoá; mọi thay đổi kéo theo hiệu chuẩn lại | Homography phụ thuộc hình học quang học |
| A4 | Camera siêu rộng lấy nét cố định | Bỏ bước lấy nét, chỉ đo độ nét để cảnh báo | Nhiều đời iPhone không có AF ở ống siêu rộng |

## Thư viện

| Thư viện | Ở đâu | Lý do |
|---|---|---|
| `cryptography` (Python) | `protocol/gen_test_vectors.py` (công cụ, không phát hành) | Bản cài đặt tham chiếu thứ ba, độc lập, để sinh test vectors |
| `numpy` (Python) | như trên | Tính homography mẫu |

## Chi tiết theo phần
- Host (.NET): xem `host/DECISIONS-host.md`. Lỗ hổng spec đã chốt: `pairing` lạ → `error{no_pairing_offer}`; Host yêu cầu hiệu chuẩn lại bằng `display_changed{needsRecalibration:true}`.
- Sensor (iOS): xem `ios/DECISIONS-ios.md` (I1–I14). `detectMode` = `auto|touch|dwell` (ghi vào protocol.md §6).

## D1 — Điều khiển trực tiếp qua RDP, không cần Host (yêu cầu bổ sung)
- Người dùng yêu cầu: nhập IP, username, password trên iPhone rồi điều khiển máy tính qua RDP, không cài TVTouch Host.
- Thư viện: **RDPKit** (github.com/steelbrain/RDPKit, MIT, thư viện của app RDPeek), RDP client thuần Swift; kéo theo swift-nio và swift-nio-ssl. Lý do: người dùng chỉ định; trái quy tắc "iOS không thư viện ngoài" nên chỉ app target phụ thuộc, TVTouchKit vẫn không phụ thuộc. Cần Swift 6.2 / Xcode 26 (CI đã chọn Xcode 26).
- RDPKit không có kênh cảm ứng (RDPEI) → module `DirectControl.PointerEmulator` đổi điểm chạm sang chuột: chạm = trái, kéo = kéo, giữ 600 ms = phải, 2 ngón = cuộn, chụm 15 % = Ctrl+cuộn, 2 ngón chạm = phải.
- Không có lớp phủ trên tivi → hiệu chuẩn bằng 4 góc người dùng kéo (gợi ý bằng VNDetectRectanglesRequest), homography DLT 4 điểm; phát hiện xê dịch thì yêu cầu chỉnh lại góc.
- Không nhận ảnh màn hình từ server (`onGraphicsFrame = nil`); mật khẩu chỉ trong Keychain; chứng chỉ máy chủ: hỏi người dùng lần đầu rồi ghim SHA-256 (TOFU).
- Giới hạn: Windows Home/Pro khoá màn hình chính khi có phiên RDP, tivi sẽ hiện màn khoá. Hợp với GNOME Remote Desktop / KDE KRdp (chia sẻ phiên đang hiện) hoặc Windows Server có shadow. Ghi rõ trên giao diện.

## D2 — Chế độ tivi qua AirPlay, không cần máy tính nối HDMI (yêu cầu bổ sung)
- iPhone tự làm "màn hình" cho tivi qua AirPlay (hoặc cáp): cảnh màn ngoài `UISceneSession.Role.windowExternalDisplayNonInteractive` (iOS 16+). iOS 27 trở đi chỉ nhận cảnh này sau khi đăng ký `UISceneAccessory.externalNonInteractive` (Apple: "Presenting content on a connected display"); CI chỉ có Xcode 26 (SDK iOS 26, chưa có API này) nên app đăng ký qua Objective-C runtime bằng đúng tên Objective-C trong tài liệu Apple (`+[UISceneAccessory externalNonInteractiveSceneAccessoryWithConfiguration:]`, `-[UIViewController registerSceneAccessory:]`), chỉ chạy khi `#available(iOS 27)`. Đổi sang API Swift khi CI có Xcode 27. Cảnh tivi có thể nối trước khi `AppModel` được tạo (đang phản chiếu sẵn lúc mở app): kích thước tivi được giữ lại và `AppModel.init` nhận tiếp.
- Tivi hiện: hình máy tính nhận qua RDP (RDPKit `RDPFrameDecodeQueue` → `AVSampleBufferDisplayLayer.sampleBufferRenderer`), kích thước desktop xin bằng đúng độ phân giải tivi; giao diện TVTouch vẽ bằng toạ độ chuẩn hoá theo chiều cao tivi nên tự co giãn; nút nổi (navi ball) mở menu: cài đặt, đổi máy, bàn phím ảo, hiệu chuẩn lại, tạm dừng, ngắt.
- Hiệu chuẩn không cần Host: iPhone tự vẽ mẫu QR/chấm/dấu cộng lên tivi (`PatternLayout`, chép đúng hình học của Host). AirPlay có trễ không đo được nên chờ `tvSettleMs` = 450 ms sau mỗi mẫu trước khi chụp.
- Cảm ứng thật: [MS-RDPEI] qua kênh động `Microsoft::Windows::RDS::Input` (RDPKit `customDynamicChannels`), mã hoá đối chiếu FreeRDP `channels/rdpei`. Máy chủ không mở kênh hoặc tạm ngưng chạm thì tự chuyển sang giả lập chuột (D1).
- Định tuyến: một ngón thuộc về thứ nó chạm đầu tiên (giao diện tivi hoặc máy tính) cho tới khi nhấc lên.
- Riêng tư: hình máy tính chỉ được giải mã khi có tivi, không lưu, không ghi log. Mật khẩu nhập trên tivi bị xoá khỏi trạng thái giao diện ngay khi bấm Kết nối.
- Hệ quả: tivi không còn hiện màn khoá như D1, vì tivi xem phiên RDP chứ không xem màn console. Máy Windows phải là bản có RDP server (Pro/Enterprise/Server). AirPlay thêm trễ hiển thị (thường vài chục tới vài trăm ms, chưa đo) nhưng không làm chậm sự kiện chạm gửi sang máy tính.
- Hướng dẫn lắp đặt trên tivi (`TVSetup`): AirPlay vào là tivi hiện khung 4 QR + "Đặt iPhone dưới mép tivi" + số góc thấy được; đủ 4 góc trong 3 lần đọc liên tiếp (hoặc 3 góc trong 3 giây) thì tự hiệu chuẩn. Trước khi hiệu chuẩn tivi chưa chạm được, nên mọi lỗi đều tự thử lại sau 5 giây thay vì chờ bấm nút. Hồ sơ cũ được dùng lại nếu kiểm tra nhanh 4 QR thấy lệch ≤ `driftThresholdPx`. Khung hướng dẫn nằm ở dải y 0,15–0,33, nơi không mẫu hiệu chuẩn nào dùng (có test), nền đặc (không dùng hiệu ứng mờ) để không lọt vào ảnh hiệu của bước dò chấm.
