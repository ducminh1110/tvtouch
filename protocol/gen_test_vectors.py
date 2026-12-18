#!/usr/bin/env python3
"""Sinh protocol/test-vectors/*.json cho TVTouch Protocol v1.

Bản cài đặt tham chiếu thứ ba (Python + thư viện `cryptography`), độc lập với Swift và C#.
Chạy: python3 protocol/gen_test_vectors.py   (ghi đè thư mục test-vectors, kết quả tất định)
"""
import base64
import hashlib
import hmac
import itertools
import json
import math
import os
import struct

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "test-vectors")

MAGIC = 0x5454
VERSION = 1
FLAG_PAUSED, FLAG_CALIBRATING, FLAG_HEARTBEAT = 1, 2, 4
STATE_NAMES = ["hover", "down", "move", "up"]

TOUCH_CONFIG_DEFAULTS = {
    "sensitivity": 0.5,
    "detectMode": "auto",
    "laserEnabled": False,
    "lidarEnabled": False,
    "fastMode": False,
    "touchDownScore": 0.6,
    "touchUpScore": 0.4,
    "confirmFrames": 2,
    "weightReflection": 0.7,
    "weightLaser": 1.0,
    "weightStereo": 1.0,
    "reflectionTouchGapPx": 4.0,
    "reflectionReleaseGapPx": 8.0,
    "reflectionAutoDisableSec": 10.0,
    "laserSaturationLevel": 240,
    "dwellRadiusMm": 8.0,
    "dwellClickMs": 600,
    "dwellDragMs": 600,
    "fingertipMinConfidence": 0.3,
    "roiExpandFrac": 0.08,
    "lostTrackExtrapolateMs": 100,
    "matchGateMm": 80.0,
    "matchGateRefDtMs": 16.7,
    "touchSlopMm": 4.0,
    "palmMaxFingertips": 3,
    "outsideMarginFrac": 0.02,
    "oneEuroMinCutoff": 1.0,
    "oneEuroBeta": 0.007,
    "oneEuroDCutoff": 1.0,
    "predictionEnabled": True,
    "predictionMs": 8.0,
    "lidarMaxDistanceMm": 250.0,
    "upRepeatPackets": 3,
    "heartbeatHz": 10.0,
    "hostReleaseTimeoutMs": 250,
    "hostReupdateMs": 16,
    "hoverMovesCursor": False,
    "macRightClickHoldMs": 600,
    "macPinchThreshold": 0.15,
    "autoframeEnabled": True,
    "autoframeMaxZoom": 2.0,
    "autoframeSafeMargin": 0.03,
    "autoframeMinCoverage": 0.25,
    "autoframeMinSharpness": 40.0,
    "autoRecalibrateEnabled": True,
    "driftThresholdPx": 4.0,
    "driftCheckIntervalSec": 2.0,
    "calibMaxRmsPx": 2.0,
    "calibMinDots": 20,
    "calibRansacThresholdPx": 3.0,
}


def b64u(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def det_bytes(label: str, n: int) -> bytes:
    """Byte tất định cho test (không phải ngẫu nhiên thật)."""
    out = b""
    i = 0
    while len(out) < n:
        out += hashlib.sha256(f"{label}/{i}".encode()).digest()
        i += 1
    return out[:n]


def hkdf(ikm: bytes, salt: bytes, info: bytes, length: int) -> bytes:
    return HKDF(algorithm=hashes.SHA256(), length=length, salt=salt, info=info).derive(ikm)


def encode_plain(flags, seq, capture_us, points):
    b = struct.pack("<HBBIQB", MAGIC, VERSION, flags, seq, capture_us, len(points))
    for p in points:
        b += struct.pack("<BBHHBBH", p["id"], p["state"], p["x"], p["y"], p["confidence"], p["hoverMm"], p["sizeMm10"])
    return b


def pt(id_, state, x, y, conf=200, hover=255, size10=120):
    return {"id": id_, "state": state, "x": x, "y": y, "confidence": conf, "hoverMm": hover, "sizeMm10": size10}


def write(name, obj):
    with open(os.path.join(OUT, name), "w", encoding="utf-8") as f:
        json.dump(obj, f, indent=2, ensure_ascii=False)
        f.write("\n")


def main():
    os.makedirs(OUT, exist_ok=True)
    write("touch_config_defaults.json", TOUCH_CONFIG_DEFAULTS)

    # ---- UDP plaintext packets -------------------------------------------------
    cases = [
        ("heartbeat_empty", FLAG_HEARTBEAT, 1, 1_000_000, []),
        ("single_down", 0, 2, 1_016_667, [pt(0, 1, 32768, 16384)]),
        ("two_points_move", 0, 3, 1_033_333, [pt(0, 2, 32900, 16500, 250, 0, 95), pt(1, 1, 1000, 64000, 180, 3, 140)]),
        ("hover_and_up", 0, 4, 1_050_000, [pt(2, 0, 0, 65535, 90, 25, 0), pt(0, 3, 32900, 16500)]),
        ("paused", FLAG_PAUSED, 5, 1_066_667, []),
        ("calibrating_flag", FLAG_CALIBRATING | FLAG_HEARTBEAT, 6, 1_083_333, []),
        ("max_ten_points", 0, 0xFFFFFFFE, 0x0123456789ABCDEF,
         [pt(i, i % 4, i * 6553, 65535 - i * 6553, 25 * i, i * 20, 100 + i) for i in range(10)]),
    ]
    valid = []
    for name, flags, seq, cap, points in cases:
        raw = encode_plain(flags, seq, cap, points)
        valid.append({
            "name": name,
            "hex": raw.hex(),
            "decoded": {
                "flags": flags, "paused": bool(flags & 1), "calibrating": bool(flags & 2), "heartbeat": bool(flags & 4),
                "seq": seq, "captureTimeUs": cap,
                "points": [dict(p, stateName=STATE_NAMES[p["state"]]) for p in points],
            },
        })
    good = bytes.fromhex(valid[1]["hex"])
    invalid = [
        {"name": "too_short", "hex": good[:16].hex(), "reason": "length"},
        {"name": "bad_magic", "hex": (b"\x55\x54" + good[2:]).hex(), "reason": "magic"},
        {"name": "bad_version", "hex": (good[:2] + b"\x02" + good[3:]).hex(), "reason": "version"},
        {"name": "count_mismatch", "hex": (good[:16] + b"\x02" + good[17:]).hex(), "reason": "count"},
        {"name": "count_over_10", "hex": (encode_plain(0, 9, 1, [pt(i % 10, 1, 1, 1) for i in range(11)])).hex(), "reason": "count"},
        {"name": "bad_state", "hex": (good[:18] + b"\x04" + good[19:]).hex(), "reason": "state"},
        {"name": "bad_id", "hex": (good[:17] + b"\x0a" + good[18:]).hex(), "reason": "id"},
        {"name": "duplicate_id", "hex": encode_plain(0, 10, 1, [pt(3, 1, 1, 1), pt(3, 2, 2, 2)]).hex(), "reason": "duplicate"},
        {"name": "trailing_byte", "hex": (good + b"\x00").hex(), "reason": "length"},
    ]
    write("udp_packets.json", {
        "description": "Gói UDP bản rõ (trước mã hoá). Bố cục: protocol.md §5.",
        "valid": valid, "invalid": invalid,
    })

    # ---- Session key derivation -------------------------------------------------
    sessions = []
    for i in range(3):
        secret = det_bytes(f"secret{i}", 32)
        ns, nh = det_bytes(f"nonceS{i}", 16), det_bytes(f"nonceH{i}", 16)
        host_id = det_bytes(f"host{i}", 8).hex()
        device_id = ["5f0c6a2e-8b1d-4c3e-9a77-0123456789ab", "00000000-0000-4000-8000-000000000000", "a1b2c3d4-e5f6-4789-8abc-def012345678"][i]
        okm = hkdf(secret, ns + nh, b"tvtouch v1 session", 100)
        tcp_key, udp_key, confirm_key, udp_salt = okm[0:32], okm[32:64], okm[64:96], okm[96:100]

        def transcript(role):
            return b"tvtouch v1 confirm" + role + ns + nh + host_id.encode() + b"\x00" + device_id.encode()

        sessions.append({
            "pairingSecretHex": secret.hex(), "pairingSecretB64u": b64u(secret),
            "nonceSensorHex": ns.hex(), "nonceSensorB64u": b64u(ns),
            "nonceHostHex": nh.hex(), "nonceHostB64u": b64u(nh),
            "hostId": host_id, "deviceId": device_id,
            "okmHex": okm.hex(),
            "tcpKeyHex": tcp_key.hex(), "udpKeyHex": udp_key.hex(),
            "confirmKeyHex": confirm_key.hex(), "udpSaltHex": udp_salt.hex(),
            "transcriptSensorHex": transcript(b"S").hex(),
            "transcriptHostHex": transcript(b"H").hex(),
            "macSensorB64u": b64u(hmac.new(confirm_key, transcript(b"S"), hashlib.sha256).digest()),
            "macHostB64u": b64u(hmac.new(confirm_key, transcript(b"H"), hashlib.sha256).digest()),
        })
    code_cases = []
    for code, host_id in [("000000", "0123456789abcdef"), ("482913", "fedcba9876543210"), ("999999", "a0b1c2d3e4f50617")]:
        code_cases.append({"code": code, "hostId": host_id,
                           "pairingSecretHex": hkdf(code.encode(), host_id.encode(), b"tvtouch v1 code pairing", 32).hex()})
    write("crypto_session.json", {
        "description": "HKDF/HMAC theo protocol.md §2.2 và §3.3.",
        "sessions": sessions, "codePairing": code_cases,
        "pairingUri": {
            "uri": f"tvtouch://pair?h=192.168.1.20:47800&id={sessions[0]['hostId']}&k={sessions[0]['pairingSecretB64u']}&n=Ph%C3%B2ng%20kh%C3%A1ch",
            "host": "192.168.1.20", "port": 47800, "hostId": sessions[0]["hostId"],
            "secretHex": sessions[0]["pairingSecretHex"], "name": "Phòng khách",
        },
    })

    # ---- Encrypted UDP datagrams ------------------------------------------------
    s0 = sessions[0]
    udp_key, salt = bytes.fromhex(s0["udpKeyHex"]), bytes.fromhex(s0["udpSaltHex"])
    aead = ChaCha20Poly1305(udp_key)
    enc = []
    for v in valid:
        raw = bytes.fromhex(v["hex"])
        seq = struct.unpack_from("<I", raw, 4)[0]
        nonce = salt + struct.pack("<Q", seq)
        dgram = raw[:8] + aead.encrypt(nonce, raw[8:], raw[:8])
        assert len(dgram) == 8 + 9 + 10 * len(v["decoded"]["points"]) + 16
        enc.append({"name": v["name"], "plainHex": v["hex"], "nonceHex": nonce.hex(), "datagramHex": dgram.hex()})
    d = bytearray.fromhex(enc[1]["datagramHex"])
    tampered = []
    t = bytearray(d); t[10] ^= 1; tampered.append({"name": "ciphertext_bitflip", "datagramHex": t.hex()})
    t = bytearray(d); t[4] ^= 1; tampered.append({"name": "aad_seq_changed", "datagramHex": t.hex()})
    t = bytearray(d); t[-1] ^= 0x80; tampered.append({"name": "tag_bitflip", "datagramHex": t.hex()})
    t = bytearray(d); t[3] ^= 1; tampered.append({"name": "aad_flags_changed", "datagramHex": t.hex()})
    write("udp_encrypted.json", {
        "description": "Datagram mã hoá bằng udpKey/udpSalt của crypto_session.sessions[0]. protocol.md §5.",
        "udpKeyHex": s0["udpKeyHex"], "udpSaltHex": s0["udpSaltHex"],
        "datagrams": enc, "tampered": tampered,
    })

    # ---- TCP frames -------------------------------------------------------------
    tcp_key = bytes.fromhex(s0["tcpKeyHex"])
    taead = ChaCha20Poly1305(tcp_key)
    msgs = [
        {"type": "hello", "id": 1, "ts": 123456789, "protocol": 1, "model": "iPhone14,5", "appVersion": "1.0.0 (42)",
         "deviceName": "iPhone của An", "capabilities": {"lidar": False, "maxFps": 60, "maxTouches": 2}},
        {"type": "ping", "id": 7, "ts": 2000000, "t1": 2000000},
        {"type": "calib_show", "id": 3, "ts": 5, "pattern": "dots", "round": 1, "on": True, "nonce": "a1b2c3d4",
         "points": [{"x": 0.1, "y": 0.125}, {"x": 0.9, "y": 0.875}], "dotDiameter": 0.02, "qrSize": 0.12},
    ]
    frames = []
    for i, m in enumerate(msgs):
        js = json.dumps(m, ensure_ascii=False, separators=(",", ":")).encode()
        nonce = det_bytes(f"tcpnonce{i}", 12)
        body = nonce + taead.encrypt(nonce, js, None)
        frames.append({"json": js.decode(), "nonceHex": nonce.hex(), "frameHex": (struct.pack(">I", len(body)) + body).hex()})
    init = json.dumps({"type": "session_init", "v": 1, "deviceId": s0["deviceId"], "deviceName": "iPhone",
                       "nonce": s0["nonceSensorB64u"], "pairing": "known"}, separators=(",", ":")).encode()
    write("tcp_frames.json", {
        "description": "Khung TCP mã hoá bằng tcpKey của crypto_session.sessions[0]. protocol.md §3.1.",
        "tcpKeyHex": s0["tcpKeyHex"], "encrypted": frames,
        "plaintext": [{"json": init.decode(), "frameHex": (struct.pack(">I", len(init)) + init).hex()}],
    })

    # ---- Coordinates & mapping --------------------------------------------------
    def to_u16(v):
        v = min(max(v, 0.0), 1.0)
        return int(math.floor(v * 65535 + 0.5))

    norm = [{"value": v, "u16": to_u16(v)} for v in [0.0, 1.0, 0.5, 0.25, 0.999, 1e-6, -0.2, 1.7, 0.123456]]
    mapping = []
    for (bx, by, bw, bh) in [(0, 0, 1920, 1080), (1920, 0, 3840, 2160), (-1280, 200, 1280, 720)]:
        for (ux, uy) in [(0, 0), (65535, 65535), (32768, 16384), (12345, 54321)]:
            mapping.append({"bounds": [bx, by, bw, bh], "u16": [ux, uy],
                            "px": [bx + ux / 65535 * bw, by + uy / 65535 * bh]})
    write("coords.json", {"description": "protocol.md §5 (toạ độ) và spec 6.3.", "normalize": norm, "mapping": mapping,
                          "calibQrPayload": {"corner": "TR", "widthPx": 3840, "heightPx": 2160, "nonce": "a1b2c3d4",
                                             "payload": "TVT1:TR:3840x2160:a1b2c3d4"}})

    # ---- Clock sync -------------------------------------------------------------
    samples = [  # t1,t2,t3,t4 (A=host clock, B=sensor clock), offset B-A ~ +5_000_000
        (1_000_000, 6_004_000, 6_004_100, 1_008_000),
        (3_000_000, 8_001_200, 8_001_300, 3_002_600),
        (5_000_000, 10_010_000, 10_010_100, 5_020_000),
        (7_000_000, 12_000_900, 12_001_000, 7_001_900),
    ]
    out_s = []
    for t1, t2, t3, t4 in samples:
        out_s.append({"t1": t1, "t2": t2, "t3": t3, "t4": t4,
                      "offsetUs": ((t2 - t1) + (t3 - t4)) / 2, "rttUs": (t4 - t1) - (t3 - t2)})
    best = min(out_s, key=lambda s: s["rttUs"])
    write("clock_sync.json", {"description": "protocol.md §4 đồng hồ; chọn mẫu rtt nhỏ nhất.", "samples": out_s,
                              "bestOffsetUs": best["offsetUs"]})

    # ---- One Euro filter --------------------------------------------------------
    def one_euro(seq, min_cutoff, beta, d_cutoff):
        def alpha(cutoff, dt):
            tau = 1.0 / (2 * math.pi * cutoff)
            return 1.0 / (1.0 + tau / dt)
        out, x_prev, dx_prev, t_prev = [], None, 0.0, None
        for t, x in seq:
            if x_prev is None:
                x_hat, dx_hat = x, 0.0
            else:
                dt = t - t_prev
                dx = (x - x_prev) / dt
                dx_hat = dx_prev + alpha(d_cutoff, dt) * (dx - dx_prev)
                cutoff = min_cutoff + beta * abs(dx_hat)
                x_hat = x_prev + alpha(cutoff, dt) * (x - x_prev)
            out.append(x_hat)
            x_prev, dx_prev, t_prev = x_hat, dx_hat, t
        return out

    seq = []
    for i in range(60):
        t = i / 60.0
        x = 300.0 + 200.0 * math.sin(2 * math.pi * 0.8 * t) + (3.0 if i % 2 else -3.0) * (1 if i % 7 else 0)
        seq.append((t, x))
    write("one_euro.json", {
        "description": "One Euro filter (Casiez 2012). Mẫu đầu đi thẳng. alpha=1/(1+tau/dt), tau=1/(2*pi*fc). x_prev là giá trị ĐÃ lọc.",
        "params": {"minCutoff": 1.0, "beta": 0.007, "dCutoff": 1.0},
        "input": [{"t": t, "x": x} for t, x in seq],
        "output": one_euro(seq, 1.0, 0.007, 1.0),
    })

    # ---- Homography -------------------------------------------------------------
    import numpy as np
    H = np.array([[0.62, -0.05, 140.0], [0.03, 0.58, 95.0], [0.00004, -0.00002, 1.0]])
    hcases = []
    src = [(x, y) for x in (0, 384, 768, 1152, 1536, 1920) for y in (0, 360, 720, 1080)]
    dst = []
    for (x, y) in src:
        v = H @ np.array([x, y, 1.0])
        dst.append((v[0] / v[2], v[1] / v[2]))
    hcases.append({"name": "screen_to_camera_grid24", "H": H.flatten().tolist(),
                   "src": [list(p) for p in src], "dst": [list(p) for p in dst]})
    Hinv = np.linalg.inv(H); Hinv = Hinv / Hinv[2, 2]
    hcases.append({"name": "camera_to_screen_4pts", "H": Hinv.flatten().tolist(),
                   "src": [list(dst[i]) for i in (0, 3, 20, 23)], "dst": [list(src[i]) for i in (0, 3, 20, 23)]})
    write("homography.json", {"description": "H chuẩn hoá h33=1, hàng trước. dst ~ H·src. Sai số DLT kỳ vọng < 1e-6 (tương đối).",
                              "cases": hcases})

    # ---- Hungarian assignment ---------------------------------------------------
    def brute(cost):
        n, m = len(cost), len(cost[0])
        best_c, best_a = None, None
        if n <= m:
            for perm in itertools.permutations(range(m), n):
                c = sum(cost[i][perm[i]] for i in range(n))
                if best_c is None or c < best_c - 1e-12:
                    best_c, best_a = c, list(perm)
            return best_c, best_a
        # nhiều hàng hơn cột: mỗi cột gán đúng một hàng, hàng thừa = -1
        for perm in itertools.permutations(range(n), m):
            c = sum(cost[perm[j]][j] for j in range(m))
            if best_c is None or c < best_c - 1e-12:
                best_c, best_a = c, perm
        a = [-1] * n
        for j, i in enumerate(best_a):
            a[i] = j
        return best_c, a

    hung = []
    mats = [
        [[4, 1, 3], [2, 0, 5], [3, 2, 2]],
        [[10, 19, 8, 15], [10, 18, 7, 17], [13, 16, 9, 14], [12, 19, 8, 18]],
        [[1.5, 9.0], [9.0, 1.0], [0.5, 0.6]],
        [[7.0, 2.0, 9.0, 4.0]],
        [[3.0, 8.0, 1.0, 5.0, 2.0], [6.0, 2.0, 7.0, 1.0, 9.0], [4.0, 4.0, 4.0, 4.0, 4.0]],
    ]
    for m in mats:
        c, a = brute(m)
        hung.append({"cost": m, "minCost": c, "assignment": a})
    write("hungarian.json", {"description": "assignment[i] = cột gán cho hàng i, -1 nếu không gán. Test so sánh minCost (assignment chỉ là một nghiệm tối ưu); số cặp được gán = min(hàng, cột).",
                             "cases": hung})
    print("wrote", sorted(os.listdir(OUT)))


if __name__ == "__main__":
    main()
