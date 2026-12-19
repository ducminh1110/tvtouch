# Biểu tượng app TVTouch

Theo Apple HIG "App icons" (Liquid Glass, iOS 26+): hình khối đặc, đơn giản, chồng lên nhau; không chữ, không nét mảnh; không tự vẽ bóng đổ, ánh sáng, độ mờ hay viền vát (hệ thống tự thêm hiệu ứng Liquid Glass); lớp vuông không bo góc, nội dung chính ở giữa; không vẽ lại phần cứng Apple.

Ý tưởng: màn tivi (khối trắng) được một ngón tay chạm vào (vòng gợn tại đầu ngón), bên dưới là cảm biến đặt dưới mép tivi cùng vùng nhìn của nó.

- `AppIcon.png`, `AppIcon-dark.png` (nền trong suốt, hệ thống tự thêm nền tối), `AppIcon-tinted.png` (xám trên nền đen, hệ thống tự phủ màu): đang dùng trong `ios/SensorApp/Assets.xcassets/AppIcon.appiconset`. Nếu chỉ có ảnh phẳng, iOS tự tách lớp và áp Liquid Glass cho các khối lớn.
- `layers/*.svg`: các lớp trước (vùng nhìn, màn, gợn, ngón tay, cảm biến) để kéo vào Icon Composer (đi kèm Xcode 26) trên máy Mac. Nền đặt trong Icon Composer là gradient #FF8C52 → #EC4E2C. Xuất ra `AppIcon.icon`, thêm vào target và xoá appiconset này nếu muốn tự chỉnh độ trong suốt và hiệu ứng kính cho từng lớp.
- `make_icon.py`: script Pillow sinh lại toàn bộ.
