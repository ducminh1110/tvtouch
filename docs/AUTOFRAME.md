# Tính năng bổ sung: Tự khung hình, tự lấy nét, tự hiệu chỉnh

Yêu cầu thêm (18/12/2026): dùng camera góc rộng/siêu rộng **tự zoom in/out** cho tivi vừa khung, **tự lấy nét** cho khớp, và **tự động hiệu chỉnh**. Tính năng này chạy trước bước 4.1 (hiệu chuẩn) và trong lúc chạy (giám sát).

## Vì sao cần

- Càng nhiều điểm ảnh phủ lên màn tivi thì sai số mm càng nhỏ. Tivi 55" (1218 mm ngang) chiếm 40% khung 1920 px → 1,6 mm/px; nếu zoom cho tivi chiếm 85% khung → 0,75 mm/px.
- Người dùng đặt iPhone mỗi lần một khác; tự chọn ống kính + zoom giúp lắp đặt < 2 phút.
- Lấy nét sai làm nhoè mép ngón tay và chấm hiệu chuẩn (lý do "nhoè" ở 4.1.6).

## Ràng buộc (từ tài liệu Apple, xem `docs/RESEARCH.md`)

1. Zoom số cắt quanh **tâm** ảnh. Không dịch được vùng cắt → tivi lệch tâm thì zoom bị giới hạn; giao diện hướng dẫn xoay iPhone cho tivi vào giữa.
2. Chỉ zoom tới `activeFormat.videoZoomFactorUpscaleThreshold` (không phóng to mất chất lượng), trần mềm `TouchConfig.autoframeMaxZoom` (mặc định 2,0).
3. Camera ảo (dual-wide/triple) tự đổi ống kính và không khoá được `lensPosition` → **không dùng**. Dùng camera vật lý.
4. Đổi zoom/ống kính/tiêu cự sau hiệu chuẩn làm homography sai → khoá cả ba sau khi căn; mọi thay đổi sau đó đều kéo theo hiệu chuẩn lại.
5. Camera siêu rộng của nhiều đời iPhone (12, 13 thường) là **lấy nét cố định**: `isFocusModeSupported(.autoFocus) == false` → bỏ qua bước lấy nét, chỉ đo độ nét để cảnh báo.

## Thuật toán `AutoFramer` (CalibrationKit, thuần Swift, test được trên Linux)

Đầu vào: tứ giác màn hình `Q` trong ảnh (toạ độ chuẩn hoá 0..1, gốc trên-trái của khung đang xuất), zoom hiện tại `z0`, ống kính hiện tại, giới hạn zoom của từng ống kính, tỉ lệ tiêu cự giữa ống rộng và siêu rộng (`fovRatio`, mặc định 2,0 — lấy từ `videoFieldOfView` hai thiết bị).

1. **Đổi sang toạ độ zoom 1×**: điểm `p` ở zoom `z0` → `c + (p − c)/z0` với `c = (0,5; 0,5)`.
2. **Biên cần vừa**: nới `Q` thêm `roiExpandFrac` (8%) quanh trọng tâm → `Q'`.
3. **Zoom lớn nhất giữ `Q'` trong khung** (cắt quanh tâm, chừa lề an toàn `autoframeSafeMargin` = 3%):
   `zFit = min over p∈Q' of min( (0,5 − m) / |p.x − 0,5| , (0,5 − m) / |p.y − 0,5| )`.
4. **Chọn ống kính**: nếu đang ở siêu rộng và `zFit ≥ fovRatio × 1,05` thì chuyển sang camera rộng (độ phân giải góc tốt hơn, thường có AF) với `zWide = zFit / fovRatio`. Nếu đang ở camera rộng mà `zFit < 1` thì chuyển về siêu rộng. Nếu siêu rộng mà `zFit < 1` → báo "Đặt iPhone xa hơn" (`tooClose`).
5. **Kẹp**: `z = clamp(zFit × 0,98, 1, min(upscaleThreshold, autoframeMaxZoom))`.
6. **Độ lệch tâm**: `offset = trọng tâm(Q) − c`. Nếu `|offset| > 0,12` thì gợi ý hướng xoay ("Xoay iPhone sang trái/phải/lên/xuống") vì zoom sẽ bị giới hạn bởi một mép.
7. **Độ phủ**: `coverage = diện tích(Q zoom z) / diện tích khung`. Đèn xanh ≥ 0,45, vàng ≥ 0,25, đỏ < 0,25.
8. Áp dụng bằng `ramp(toVideoZoomFactor:withRate: 4)`, chờ xong, phát hiện lại `Q`, lặp tối đa 3 lần hoặc tới khi |Δz| < 2%.

## Tự lấy nét `FocusSweeper`

1. Host hiện mẫu tương phản cao (`calib_show pattern=frame`: 4 QR + viền caro trắng-đen dày 2% quanh mép màn).
2. Nếu thiết bị hỗ trợ: `focusPointOfInterest` = trọng tâm `Q` (toạ độ thiết bị), `focusMode = .autoFocus`, chờ `isAdjustingFocus == false` (tối đa 1,5 s).
3. Đo độ nét bằng **phương sai Laplacian** trên kênh Y trong vùng `Q` (thuần Swift, `SharpnessMetric`).
4. Nếu `isLockingFocusWithCustomLensPositionSupported`: quét tinh quanh vị trí AF (±0,06, bước 0,02 = 7 mẫu), giữ vị trí có độ nét cao nhất (nội suy parabol 3 điểm quanh đỉnh), `setFocusModeLocked(lensPosition:)`.
5. Ngược lại: `setFocusModeLocked(lensPosition: AVCaptureDevice.currentLensPosition)`.
6. Độ nét < `autoframeMinSharpness` → lý do `blurry` + gợi ý "Lau camera / tăng khoảng cách".

## Tự phơi sáng

`exposurePointOfInterest` = trọng tâm `Q`, `.continuousAutoExposure` trong lúc hiện mẫu, rồi khoá tuỳ chỉnh: `duration = min(hiện tại, 1/120 s)`, `ISO = clamp(ISO × hiện_tại/duration, minISO, maxISO)`. Khoá WB `setWhiteBalanceModeLocked(with: currentWhiteBalanceGains)`.

## Tự động hiệu chỉnh trong lúc chạy

| Điều kiện | Hành động |
|---|---|
| Mở app, đã có hồ sơ cho đúng Host + màn | Khôi phục ống kính, zoom, `lensPosition`, phơi sáng đã lưu → hiệu chuẩn nhanh bằng 4 QR (< 2 s) để xác nhận; lệch > 4 px → tự khung hình lại + hiệu chuẩn đầy đủ |
| Phát hiện xê dịch (4.2) > 4 px | Nhả mọi điểm, hiệu chuẩn nhanh; thất bại → tự khung hình lại + hiệu chuẩn đầy đủ |
| Tứ giác màn (từ hiệu chuẩn nhanh) có độ phủ giảm > 20% hoặc chạm mép khung | Tự khung hình lại (zoom out) rồi hiệu chuẩn đầy đủ |
| Ánh sáng phòng đổi mạnh (độ sáng trung bình vùng viền lệch > 35% so với tham chiếu trong 5 s) | Đo lại phơi sáng khi không có điểm chạm nào trong 3 s (không đổi hình học nên giữ homography) |
| Host báo `display_changed` cần hiệu chuẩn lại | Hiệu chuẩn đầy đủ (giữ khung hình) |

Mọi lần tự hiệu chuẩn gửi `state=recalibrating` kèm lý do để Host hiện thông báo trên tivi.

## Tham số (thêm vào `TouchConfig`)

| Khoá | Mặc định | Ý nghĩa |
|---|---|---|
| `autoframeEnabled` | true | Bật tự khung hình |
| `autoframeMaxZoom` | 2.0 | Trần zoom số |
| `autoframeSafeMargin` | 0.03 | Lề an toàn quanh tứ giác đã nới |
| `autoframeMinCoverage` | 0.25 | Dưới mức này báo đỏ |
| `autoframeMinSharpness` | 40.0 | Phương sai Laplacian tối thiểu (Y 8 bit) |
| `autoRecalibrateEnabled` | true | Tự hiệu chuẩn lại khi xê dịch |
| `driftThresholdPx` | 4.0 | Ngưỡng xê dịch |
| `driftCheckIntervalSec` | 2.0 | Chu kỳ kiểm tra |

## Giao thức

- `calib_show` thêm `pattern: "frame"` (4 QR + viền caro) dùng cho tự khung hình và lấy nét.
- `state` thêm giá trị `framing`.
- Hồ sơ hiệu chuẩn lưu thêm: `lens` (`ultraWide`/`wide`/`lidarWide`), `zoomFactor`, `lensPosition`, `exposureDurationS`, `iso`, `wbGains`.
