# Quyết định riêng cho iOS (TVTouch Sensor)

- **I1 – Package nội bộ TVTouchKit**: mỗi module spec §3 là một target + test target; không module nào import SwiftUI. Phần thuần (toán, giao thức, máy trạng thái) build/test trên Linux; mã Apple nằm sau `#if canImport(...)` (+ `os(iOS)` cho API chỉ có trên iOS).
- **I2 – Crypto**: CryptoKit trên Apple. Chỉ trên Linux, `Package.swift` thêm `apple/swift-crypto` (module `Crypto`, cùng API) trong `#if os(Linux)` để chạy test vector mã hoá; Xcode/iOS không thấy phụ thuộc bên thứ ba.
- **I3 – Chế độ ngôn ngữ**: target kiểm chứng được trên Linux dùng Swift 6; target chứa API Apple (Transport, HandTracking, CaptureKit, DepthKit) và app dùng Swift 5 + strict concurrency `complete` (cảnh báo) để khác biệt annotation SDK không làm vỡ bản build IPA.
- **I4 – Đồng hồ**: `captureTimeUs` và `ts` dùng host clock (mach_absolute_time = `CLOCK_UPTIME_RAW`), cùng gốc với `CMClockGetHostTimeClock` của AVCaptureSession (DECISIONS P10).
- **I5 – `detectMode`**: protocol không liệt kê giá trị; dùng `auto | touch | dwell` (giá trị lạ → `auto`). `auto`: bộ A (phản chiếu) tự tắt nếu 10 s đầu có đầu ngón mà không thấy phản chiếu → chuyển "giữ yên để bấm" (trừ khi bật laser). `touch`: không bao giờ tự tắt A. `dwell`: chỉ bộ E. Cần Host/C# thống nhất bộ giá trị này.
- **I6 – Quét QR ghép đôi**: `AVCaptureMetadataOutput` (.qr) thay vì `DataScannerViewController` vì chạy trên mọi iPhone iOS 17 (DataScanner cần A12+/Neural Engine và kiểm tra `isSupported`), ít phụ thuộc hơn.
- **I7 – Hover**: chỉ gửi `hover` cho đầu ngón trỏ (con trỏ); ngón khác chỉ xuất hiện khi chạm. `hoverMm` = khoảng cách LiDAR nếu bật, ngược lại 255; điểm down/move/up có `hoverMm = 0`; `sizeMm10 = 120` (camera không đo được).
- **I8 – Lưới hiệu chỉnh 6×4**: chỉ dùng khi phần dư có hệ thống (RMS ≥ 0,35 px và tỉ lệ phần dư không giải thích được < 0,7).
- **I9 – Gán ID**: ID dây (0–9, nhỏ nhất còn rảnh) chỉ cấp khi điểm cần gửi; giữ nguyên suốt đời track; sau 3 gói `up` thì giải phóng nếu ngón không còn được gửi. Trong khi đang gửi `up` không cho chạm lại (tránh up bị cắt ngắn).
- **I10 – Touch slop**: trước khi đi quá 4 mm, gói vẫn mang `move` nhưng toạ độ giữ ở điểm down.
- **I11 – Điểm tiếp xúc**: dịch đầu ngón dọc DIP→TIP một đoạn −0,15 chiều dài đốt ngón, rồi homography + lưới + bảng bù 3×3.
- **I12 – Mất track**: ngoại suy theo vận tốc One Euro (giới hạn 4 m/s) tối đa 100 ms rồi gửi `up` tại vị trí đã gửi cuối cùng.
- **I13 – LiDAR**: v1 có phần thuần (fit mặt phẳng, lấy mẫu độ sâu, cổng 250 mm). Phần nối `AVCaptureDepthDataOutput` vào app chưa làm; app chạy đầy đủ không cần LiDAR (spec: tuỳ chọn, mặc định tắt).
- **I14 – Ghi phiên**: định dạng replay `frames/NNNNNN.pgm`, `hands.jsonl`, `calibration.json`, `labels.jsonl`; bộ ghi trên máy chưa nối vào UI (cờ "gói gỡ lỗi" chỉ là công tắc có cảnh báo).
