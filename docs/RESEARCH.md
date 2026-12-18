# Ghi chú tra cứu API (nguồn chính thức)

Tổng hợp các API đã kiểm tra trong tài liệu chính thức trước khi viết code (quy tắc 10.3.3). Mỗi chỗ dùng trong code có comment `// Source:` trỏ về đây hoặc về trang gốc.

## Apple: camera, zoom, lấy nét

| API | Điểm đã xác minh | Nguồn |
|---|---|---|
| `AVCaptureDevice.ramp(toVideoZoomFactor:withRate:)` | Phải `lockForConfiguration()` trước. `rate` tính bằng "luỹ thừa 2 mỗi giây" (rate 1 = gấp đôi/giây). Huỷ bằng `cancelVideoZoomRamp()`. iOS 7+ | https://developer.apple.com/documentation/avfoundation/avcapturedevice/ramp(tovideozoomfactor:withrate:) |
| `AVCaptureDevice.Format.videoZoomFactorUpscaleThreshold` | Zoom = cắt quanh **tâm** ảnh cảm biến; vượt ngưỡng này thì bị phóng to (mất chất lượng). Xem thêm `systemRecommendedVideoZoomRange`, `videoMaxZoomFactor` | https://developer.apple.com/documentation/avfoundation/avcapturedevice/format/videozoomfactorupscalethreshold |
| `setFocusModeLocked(lensPosition:completionHandler:)` | Cần `lockForConfiguration()`. Truyền `AVCaptureDevice.currentLensPosition` để giữ nguyên. Kiểm tra `isLockingFocusWithCustomLensPositionSupported` trước. Completion trả `CMTime` của buffer đầu tiên đã áp dụng | https://developer.apple.com/documentation/avfoundation/avcapturedevice/setfocusmodelocked(lensposition:completionhandler:) |
| `.builtInDualWideCamera` (camera ảo) | Gồm 1 siêu rộng + 1 rộng, **tự đổi camera** theo zoom/ánh sáng/khoảng lấy nét; **không** hỗ trợ khoá focus ở vị trí tuỳ ý, **không** hỗ trợ phơi sáng tuỳ chỉnh có bracketing, không khoá WB bằng gain tuỳ ý | https://developer.apple.com/documentation/avfoundation/avcapturedevice/devicetype-swift.struct/builtindualwidecamera |
| `PrimaryConstituentDeviceSwitchingBehavior` | `.auto`, `.restricted`, `.locked` (iOS 15+). Có thể khoá camera ảo vào camera thành phần hiện tại | https://developer.apple.com/documentation/avfoundation/avcapturedevice/primaryconstituentdeviceswitchingbehavior-swift.enum |

**Kết luận thiết kế:** homography chỉ đúng khi ống kính, zoom và tiêu cự không đổi. Vì camera ảo vừa tự đổi ống kính vừa không cho khoá `lensPosition`, TVTouch dùng **camera vật lý** (`builtInUltraWideCamera` hoặc `builtInWideAngleCamera`) do bộ tự khung hình chọn, rồi zoom số trong giới hạn `videoZoomFactorUpscaleThreshold`, và khoá lấy nét/phơi sáng/WB sau khi đã căn. Xem `docs/AUTOFRAME.md`.

## Apple: LiDAR

| API | Điểm đã xác minh | Nguồn |
|---|---|---|
| `AVCaptureDevice.default(.builtInLiDARDepthCamera, for: .video, position: .back)` | iOS 15.4+. "Hai camera, một LiDAR và một YUV" (camera rộng). Máy: iPhone 12 Pro trở lên | https://developer.apple.com/documentation/avfoundation/capturing-depth-using-the-lidar-camera |
| Chọn format | `device.formats` lọc: đúng chiều rộng, `mediaSubType == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange`, `!isVideoBinned`, `!supportedDepthDataFormats.isEmpty`; depth format `kCVPixelFormatType_DepthFloat16`; gán `activeFormat` và `activeDepthDataFormat` trong `lockForConfiguration` | như trên |
| Đầu ra | `AVCaptureVideoDataOutput` + `AVCaptureDepthDataOutput` (`isFilteringEnabled`), đồng bộ bằng `AVCaptureDataOutputSynchronizer(dataOutputs:)`, nhận `AVCaptureSynchronizedDepthData` và `AVCaptureSynchronizedSampleBufferData` | như trên |
| Nội tham số | `depthData.cameraCalibrationData?.intrinsicMatrix`, `intrinsicMatrixReferenceDimensions` | như trên |
| Lưu ý | Diễn đàn Apple báo đôi khi synchronizer không phát dữ liệu khi có preview layer; TVTouch tự vẽ preview từ buffer thay vì dùng `AVCaptureVideoPreviewLayer` khi bật LiDAR | https://developer.apple.com/forums/thread/742501 |

## Apple: Vision

| API | Điểm đã xác minh | Nguồn |
|---|---|---|
| `VNHomographicImageRegistrationRequest` | iOS 11+; kết quả `VNImageHomographicAlignmentObservation` (`warpTransform: simd_float3x3`); có biến thể theo dõi `VNTrackHomographicImageRegistrationRequest` | https://developer.apple.com/documentation/vision/vnhomographicimageregistrationrequest |
| `VNDetectHumanHandPoseRequest` | `maximumHandCount`; điểm `.indexTip`, `.middleTip`, ... toạ độ chuẩn hoá gốc dưới-trái | https://developer.apple.com/documentation/vision/vndetecthumanhandposerequest |
| `VNDetectBarcodesRequest` | `symbologies = [.qr]`; `VNBarcodeObservation` có `topLeft/topRight/bottomLeft/bottomRight`, `payloadStringValue` | https://developer.apple.com/documentation/vision/vndetectbarcodesrequest |

## Windows: tiêm cảm ứng

| API | Điểm đã xác minh | Nguồn |
|---|---|---|
| `InitializeTouchInjection(maxCount, dwMode)` | `0 < maxCount ≤ 256`; `dwMode` ∈ `TOUCH_FEEDBACK_DEFAULT/INDIRECT/NONE`. Phải gọi trước `InjectTouchInput` | https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-initializetouchinjection |
| `InjectTouchInput(count, contacts)` | Trả 0 khi lỗi → `GetLastError`. Khi có `WM_DISPLAYCHANGE` desktop xoá mọi điểm chạm đang hoạt động | https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-injecttouchinput |
| `POINTER_TOUCH_INFO` | `{POINTER_INFO pointerInfo; TOUCH_FLAGS touchFlags; TOUCH_MASK touchMask; RECT rcContact; RECT rcContactRaw; UINT32 orientation; UINT32 pressure;}`; pressure 0–1024, mặc định 512 | https://learn.microsoft.com/en-us/windows/win32/api/winuser/ns-winuser-pointer_touch_info |
| Ví dụ tham khảo | Chromium remoting `touch_injector_win.cc`; Microsoft Edge `pan-tool/TouchInjector.cpp` | https://chromium.googlesource.com/chromium/src/+/refs/heads/main/remoting/host/touch_injector_win.cc |

## Mật mã

- HKDF-SHA256: RFC 5869. .NET: `System.Security.Cryptography.HKDF.DeriveKey` (.NET 5+). iOS: `CryptoKit.HKDF<SHA256>.deriveKey`.
- ChaCha20-Poly1305: RFC 8439. .NET: `System.Security.Cryptography.ChaCha20Poly1305` (kiểm tra `IsSupported`, macOS không hỗ trợ trên .NET 8 → BouncyCastle). iOS: `CryptoKit.ChaChaPoly`.
- Test vectors trong `protocol/test-vectors` được sinh bằng thư viện Python `cryptography` (cài đặt thứ ba, độc lập với cả Swift lẫn C#).

## Linux uinput

- Giao thức đa điểm loại B: `Documentation/input/multi-touch-protocol.rst` trong mã nguồn kernel (ABS_MT_SLOT, ABS_MT_TRACKING_ID = -1 để nhả).
- API `/dev/uinput`: `UI_SET_EVBIT`, `UI_SET_ABSBIT`, `UI_SET_PROPBIT`, `UI_DEV_SETUP`, `UI_ABS_SETUP`, `UI_DEV_CREATE` (`Documentation/input/uinput.rst`).
