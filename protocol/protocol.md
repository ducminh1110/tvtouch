# TVTouch Protocol v1

Nguồn chuẩn cho mọi bên (Swift `TVTouchProtocol`/`Transport`, C# `Host.Core`, công cụ Python). Mọi chi tiết spec (mục 5) chưa nói rõ được chốt ở đây và ghi lý do trong `DECISIONS.md`. Test vectors: `protocol/test-vectors/*.json`, sinh bằng `protocol/gen_test_vectors.py`.

Quy ước: `‖` là nối byte. `b64u` = base64url **không** padding (RFC 4648 §5). `u16le` = số nguyên không dấu 16 bit little-endian. Thời gian `…Us` = micro-giây (int64).

## 1. Khám phá

- Bonjour/mDNS: dịch vụ `_tvtouch._tcp`, cổng TCP **47800**, bản ghi TXT: `v=1`, `name=<tên máy>`, `os=windows|macos|linux`, `id=<hostId>`.
- `hostId`: 16 ký tự hex thường (8 byte ngẫu nhiên), tạo một lần, lưu trên Host.
- `deviceId` (Sensor): UUID dạng chuỗi chữ thường, tạo một lần, lưu trong Keychain.
- UDP mặc định cổng **47801** (Host gửi cổng thật trong `hello_ack.udpPort`).

## 2. Ghép đôi

### 2.1 QR (mặc định)
```
tvtouch://pair?h=<ipv4>:47800&id=<hostId>&k=<b64u(32 byte bí mật)>&n=<tên Host, percent-encoded>
```
`n` là tuỳ chọn. Bí mật trong QR là **dùng một lần**: sau khi ghép thành công Host sinh bí mật QR mới.

### 2.2 Mã 6 số (yếu hơn, ghi rõ trên giao diện)
```
pairingSecret = HKDF-SHA256(ikm = UTF8(code 6 chữ số), salt = UTF8(hostId), info = UTF8("tvtouch v1 code pairing"), L = 32)
```
Mã 6 số chỉ có 10⁶ giá trị, kẻ nghe lén có thể dò ngoại tuyến; vì vậy sau khi xác nhận khoá **và** người dùng bấm "Cho phép" trên Host, Host gửi `pair_complete` chứa bí mật ngẫu nhiên 32 byte mới, dùng cho mọi phiên sau. Host đổi mã 6 số mới sau mỗi lần dùng và sau 5 phút. Giới hạn: tối đa **3 lần sai mỗi phút** (tính theo toàn Host); lần thứ 4 trong cửa sổ 60 s bị từ chối ngay bằng `error{code:"rate_limited"}`.

### 2.3 Sau khi ghép
Cả hai mode kết thúc bằng `pair_complete { secret: b64u(32 byte mới), hostId, hostName }` từ Host. Sensor lưu `(hostId → secret)` trong Keychain; Host lưu `(deviceId → secret, deviceName, pairedAt)` (DPAPI / Keychain / tệp 600). Các phiên sau dùng `pairing:"known"`.

## 3. Thiết lập phiên (TCP 47800)

### 3.1 Khung tin
- **Khung bản rõ** (chỉ 2 tin đầu tiên của kết nối): `u32be length ‖ JSON UTF-8`.
- **Khung mã hoá** (mọi tin sau đó): `u32be length ‖ nonce(12) ‖ ciphertext ‖ tag(16)`, với `length = 12 + len(ciphertext) + 16`. Mã hoá ChaCha20-Poly1305 bằng `tcpKey`, AAD rỗng, nonce 12 byte ngẫu nhiên mỗi khung. Plaintext là JSON UTF-8.
- `length` tối đa 1 048 576. Vượt quá → đóng kết nối.

### 3.2 Bắt tay
1. S→H bản rõ:
   ```json
   {"type":"session_init","v":1,"deviceId":"…","deviceName":"iPhone của An","nonce":"<b64u 16 byte>","pairing":"known|qr|code"}
   ```
2. H→S bản rõ, một trong hai:
   ```json
   {"type":"session_init_ack","v":1,"hostId":"…","hostName":"…","nonce":"<b64u 16 byte>"}
   {"type":"error","code":"unknown_device|rate_limited|no_pairing_offer|version","message":"…"}
   ```
   Sau `error` Host đóng kết nối.
3. Hai bên dẫn xuất khoá (mục 3.3).
4. S→H mã hoá: `{"type":"key_confirm","id":1,"ts":…,"mac":"<b64u>"}` với `mac = HMAC-SHA256(confirmKey, transcript('S'))`.
5. Host kiểm tra (so sánh hằng thời gian). Sai → đóng kết nối (mode `code` thì tính 1 lần sai). Đúng → H→S `key_confirm` với `transcript('H')`.
6. Mode `qr`/`code`: Host có thể gửi `pair_pending` (đang chờ người dùng bấm Cho phép, chỉ mode `code`), rồi `pair_complete` hoặc `bye{reason:"denied"}`. Sau `pair_complete` phiên **tiếp tục** với khoá hiện tại.
7. S→H `hello`, H→S `hello_ack`. Phiên bắt đầu.

### 3.3 Dẫn xuất khoá
```
okm = HKDF-SHA256(ikm = pairingSecret(32), salt = nonceSensor(16) ‖ nonceHost(16), info = UTF8("tvtouch v1 session"), L = 100)
tcpKey     = okm[0..32)
udpKey     = okm[32..64)
confirmKey = okm[64..96)
udpSalt    = okm[96..100)
transcript(role) = UTF8("tvtouch v1 confirm") ‖ role(1 byte ASCII 'S' hoặc 'H') ‖ nonceSensor ‖ nonceHost ‖ UTF8(hostId) ‖ 0x00 ‖ UTF8(deviceId)
```

## 4. Tin TCP (JSON)

Mọi tin có `type` (string), `id` (int, tăng dần theo từng bên, bắt đầu 1), `ts` (int64 µs theo đồng hồ đơn điệu của bên gửi; ở Sensor đó là cùng đồng hồ với `captureTimeUs`). Khoá JSON viết camelCase. Bên nhận **bỏ qua** khoá lạ và tin có `type` lạ (ghi log), để mở rộng tương thích ngược.

| type | Chiều | Trường |
|---|---|---|
| `key_confirm` | 2 chiều | `mac` |
| `pair_pending` | H→S | `message` |
| `pair_complete` | H→S | `secret`, `hostId`, `hostName` |
| `hello` | S→H | `protocol`(=1), `model`, `appVersion`, `deviceName`, `capabilities{lidar:bool, maxFps:int, maxTouches:int}` |
| `hello_ack` | H→S | `hostVersion`, `os`, `osVersion`, `displays[]`, `features{multiTouch:bool, gestures:bool, inputMode:"touch"\|"mouse"}`, `udpPort`, `selectedDisplayId` (string hoặc null), `diagonalInch` (số hoặc null) |
| `select_display` | 2 chiều | `displayId`, `diagonalInch` (tuỳ chọn) |
| `calib_start` | S→H | `mode:"full"\|"quick"\|"frame"` — Host chuẩn bị lớp phủ đen trên màn đã chọn |
| `calib_show` | S→H | `pattern`, `round`, `on`, `nonce`, `points[]`, `dotDiameter`, `qrSize` |
| `calib_shown` | H→S | `requestId`, `shownAt`, `pattern`, `widthPx`, `heightPx` |
| `calib_result` | S→H | `ok`, `rmsPx`, `dotsFound`, `dotsTotal`, `reason` (null hoặc `low_light`\|`occluded`\|`out_of_frame`\|`blurry`\|`too_close`\|`other`), `message` |
| `calib_hide` | S→H | — |
| `config` | 2 chiều | `touch`: đối tượng `TouchConfig` (một phần hoặc đủ; khoá vắng = giữ nguyên) |
| `state` | S→H | `state`: `running`\|`paused`\|`calibrating`\|`framing`\|`recalibrating`\|`stopped`, `reason` (string hoặc null) |
| `display_changed` | H→S | `displayId`, `widthPx`, `heightPx`, `needsRecalibration` |
| `ping` | 2 chiều | `t1` |
| `pong` | 2 chiều | `t1`, `t2`, `t3` |
| `stats` | S→H | `fps`, `procMs`, `thermal` (`nominal`\|`fair`\|`serious`\|`critical`), `battery` (0..1), `charging`, `packetsSent`, `droppedFrames` |
| `bye` | 2 chiều | `reason` |
| `error` | H→S | `code`, `message` |

`displays[]` phần tử: `{id, name, widthPx, heightPx, widthMm, heightMm, scale, isPrimary, x, y}` — `x,y,widthPx,heightPx` là biên **pixel vật lý** trên desktop ảo. `widthMm/heightMm` = 0 nếu không biết (EDID không có).

`calib_show`:
- `pattern`: `black` (nền đen), `qr` (4 QR góc), `frame` (4 QR + viền caro, cho tự khung hình/lấy nét), `dots` (lưới chấm), `crosses` (dấu cộng chạm thử), `target` (một mục tiêu cho bài kiểm tra độ chính xác).
- `points[]`: `{x,y}` chuẩn hoá 0..1 trên màn đã chọn (tâm chấm/dấu cộng).
- `on`: với `dots`, `true` = hiện chấm, `false` = nền đen (để lấy ảnh hiệu).
- `dotDiameter`: tỉ lệ chiều rộng màn (mặc định 0.02). `qrSize`: tỉ lệ chiều cao màn (mặc định 0.12).
- Host trả `calib_shown` sau khi khung đã lên màn (sau vsync + 50 ms).

Nội dung mã QR hiệu chuẩn: `TVT1:<corner>:<widthPx>x<heightPx>:<nonce>` với `corner` ∈ `TL|TR|BR|BL`, `nonce` = 8 ký tự hex của phiên hiệu chuẩn. QR đặt cách mép màn `0.02 × heightPx`, nền quanh có quiet zone 4 module trắng. Góc ngoài của QR khớp với điểm màn hình:
`TL: (m, m)`, `TR: (W−m−s, m)`, `BR: (W−m−s, H−m−s)`, `BL: (m, H−m−s)` là góc trên-trái của mã cạnh `s = qrSize × H`, `m = 0.02 × H` (pixel vật lý).

Đồng hồ (spec 5.4): bên A gửi `ping{t1}` theo đồng hồ A; bên B ghi `t2` khi nhận, `t3` khi gửi `pong{t1,t2,t3}` theo đồng hồ B; A ghi `t4` khi nhận. `offset(B−A) = ((t2−t1)+(t3−t4))/2`, `rtt = (t4−t1)−(t3−t2)`. Lấy offset của mẫu có `rtt` nhỏ nhất trong 8 mẫu gần nhất. Host ping mỗi 2 s. Host tính `latencyUs = injectTimeHost − (captureTimeUs − offset(S−H))`.

## 5. Gói UDP chạm (S→H)

Little-endian. Bố cục bản rõ:

| Off | Trường | Kiểu |
|---|---|---|
| 0 | magic | u16 = 0x5454 |
| 2 | version | u8 = 1 |
| 3 | flags | u8: bit0 `paused`, bit1 `calibrating`, bit2 `heartbeat` |
| 4 | seq | u32 |
| 8 | captureTimeUs | u64 |
| 16 | count | u8 (0..10) |
| 17 + 10·i | id | u8 (0..9) |
| +1 | state | u8: 0 hover, 1 down, 2 move, 3 up |
| +2 | x | u16 (0..65535) |
| +4 | y | u16 |
| +6 | confidence | u8 |
| +7 | hoverMm | u8 (255 = không biết) |
| +8 | sizeMm10 | u16 (đường kính × 10) |

Mã hoá:
```
aad       = bytes[0..8)                  (magic, version, flags, seq)
plaintext = bytes[8..17+10·count)        (captureTimeUs, count, các điểm)
nonce     = udpSalt(4) ‖ u64le(seq)      (12 byte)
datagram  = aad ‖ ChaCha20-Poly1305(udpKey, nonce, plaintext, aad) ‖ tag(16)
```
Độ dài datagram = `8 + 9 + 10·count + 16`, tối đa 133.

Quy tắc bên nhận (Host):
1. Độ dài < 33 hoặc > 133, magic/version sai, `(len − 33) % 10 ≠ 0` → bỏ.
2. Giải mã thất bại → bỏ (đếm `authFailures`).
3. `count` không khớp độ dài, `count > 10`, `id > 9`, `state > 3`, id trùng → bỏ.
4. `seq ≤ lastSeq` → bỏ (đếm `outOfOrder`). Seq bắt đầu từ 1 mỗi phiên.
5. Gói mang trạng thái đầy đủ: điểm đang giữ ở Host mà không có trong gói → coi như **up** tại vị trí cuối.
6. Không nhận gói hợp lệ trong 250 ms (`hostReleaseTimeoutMs`) → nhả mọi điểm.
7. `flags.paused` → nhả mọi điểm, bỏ qua danh sách điểm.

Quy tắc bên gửi (Sensor): điểm `up` gửi lặp 3 gói liên tiếp (`upRepeatPackets`) rồi bỏ; không có điểm nào → gói nhịp tim (`flags.heartbeat`, `count=0`) 10 Hz; ID 0..9 dùng lại khi rảnh.

Toạ độ: `u16 = round(clamp(v, 0, 1) × 65535)`; `v = u16 / 65535`. Host: `px = bounds.x + u16 / 65535 × bounds.width` (spec 6.3).

## 6. TouchConfig

`detectMode` ∈ `auto` | `touch` (bộ dò chạm thật) | `dwell` (giữ yên để bấm); giá trị lạ coi như `auto`. Host chỉ chuyển tiếp, không diễn giải.

Một đối tượng JSON; mặc định chuẩn nằm ở `test-vectors/touch_config_defaults.json` và phải khớp với giá trị mặc định trong code Swift và C# (có test).
