# TVTouch

Biến tivi thành màn hình cảm ứng bằng iPhone. Spec: `docs/SPEC.md`.

| Thư mục | Nội dung |
|---|---|
| `protocol/` | Giao thức v1 (`protocol.md`) + test vectors dùng chung Swift/C#/Python |
| `ios/` | TVTouch Sensor (Swift/SwiftUI). Xem `ios/README.md` |
| `host/` | TVTouch Host (.NET 8 + Avalonia; Windows/macOS/Linux). Xem `host/README.md` |
| `tools/` | `sensor-sim` (giả lập iPhone), `replay`, `packet-fuzzer`, `latency-analyzer` |
| `docs/` | Spec, tra cứu API, tự khung hình (AUTOFRAME), lộ trình |

Kiểm thử nhanh:
```bash
python3 -m unittest discover -s tools/tests
(cd host && dotnet test TVTouch.Host.sln -c Release)
(cd ios/Packages/TVTouchKit && swift test)
```
Quyết định thiết kế: `DECISIONS.md`.
