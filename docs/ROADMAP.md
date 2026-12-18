# Lộ trình 5 giai đoạn và cổng nghiệm thu (spec mục 9)

Mỗi giai đoạn chỉ bắt đầu khi cổng của giai đoạn trước đạt. Cổng đo bằng bài kiểm tra ở spec 9.2 (xem `docs/TESTING.md`).

| GĐ | Nội dung | Cổng (đo trên thiết bị thật) |
|---|---|---|
| 1 | Giao thức + test vectors; Host nhận gói, ánh xạ toạ độ, chế độ Chuột + con trỏ theo ngón; Sensor: camera, **tự khung hình**, hiệu chuẩn QR + chấm, Vision hand pose, chế độ **giữ yên để bấm**. Cố ý chưa làm chạm thật | Bài kiểm tra độ chính xác 5×5: sai số TB ≤ 15 mm, p95 ≤ 30 mm; hiệu chuẩn ≤ 10 s |
| 2 | Chạm thật: bộ dò phản chiếu (A), laser (B), bộ kết hợp, máy trạng thái, gán ID Hungarian, One Euro; Windows cảm ứng đa điểm thật | Nhận đúng ≥ 95%; chạm ảo ≤ 1 lần / 10 phút; 2 điểm cùng lúc |
| 3 | Độ trễ & độ bền: chế độ nhanh 120 fps, dự đoán trước, xử lý nhiệt, tự nối lại, phát hiện xê dịch + tự hiệu chuẩn lại, LiDAR | Trễ p50 ≤ 80 ms, p95 ≤ 120 ms; chạy 2 giờ không `.critical`; nối lại ≤ 3 s |
| 4 | Tính năng Host: cử chỉ tuỳ biến, bàn phím ảo, chẩn đoán, macOS/Linux injector, lớp phủ, khay hệ thống | Thao tác thật spec 9.2.5 đạt trên Windows 11, macOS 14, Ubuntu 24.04 |
| 5 | Phát hành 1.0: gói cài, CI, thư viện ≥ 20 phiên ghi cho test phát lại, báo cáo nghiệm thu | Đạt đủ bảng chỉ số mục 1 trên ma trận thiết bị 9.2 |

Trạng thái hiện tại của từng giai đoạn: xem `docs/ACCEPTANCE.md`.
