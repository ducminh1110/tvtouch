"""TVTouch Protocol v1 — cài đặt tham chiếu Python dùng chung cho các công cụ trong tools/.

Khớp byte với protocol/protocol.md và protocol/test-vectors (xem tools/tests/test_proto.py).
Phụ thuộc: thư viện `cryptography` (pip install cryptography).
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import socket
import struct
import time
import urllib.parse
from dataclasses import dataclass, field

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

MAGIC = 0x5454
VERSION = 1
FLAG_PAUSED, FLAG_CALIBRATING, FLAG_HEARTBEAT = 1, 2, 4
HOVER, DOWN, MOVE, UP = 0, 1, 2, 3
TCP_PORT, UDP_PORT = 47800, 47801
MAX_FRAME = 1 << 20


def b64u(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def unb64u(s: str) -> bytes:
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def hkdf(ikm: bytes, salt: bytes, info: bytes, length: int) -> bytes:
    return HKDF(algorithm=hashes.SHA256(), length=length, salt=salt, info=info).derive(ikm)


def now_us() -> int:
    return time.monotonic_ns() // 1000


def to_u16(v: float) -> int:
    v = min(max(v, 0.0), 1.0)
    return int(v * 65535 + 0.5)


# --------------------------------------------------------------------------- keys
@dataclass
class SessionKeys:
    tcp_key: bytes
    udp_key: bytes
    confirm_key: bytes
    udp_salt: bytes

    @staticmethod
    def derive(secret: bytes, nonce_s: bytes, nonce_h: bytes) -> "SessionKeys":
        okm = hkdf(secret, nonce_s + nonce_h, b"tvtouch v1 session", 100)
        return SessionKeys(okm[0:32], okm[32:64], okm[64:96], okm[96:100])


def transcript(role: bytes, nonce_s: bytes, nonce_h: bytes, host_id: str, device_id: str) -> bytes:
    return b"tvtouch v1 confirm" + role + nonce_s + nonce_h + host_id.encode() + b"\x00" + device_id.encode()


def confirm_mac(keys: SessionKeys, role: bytes, nonce_s, nonce_h, host_id, device_id) -> str:
    return b64u(hmac.new(keys.confirm_key, transcript(role, nonce_s, nonce_h, host_id, device_id), hashlib.sha256).digest())


def code_pairing_secret(code: str, host_id: str) -> bytes:
    return hkdf(code.encode(), host_id.encode(), b"tvtouch v1 code pairing", 32)


@dataclass
class PairingUri:
    host: str
    port: int
    host_id: str
    secret: bytes
    name: str | None = None

    @staticmethod
    def parse(uri: str) -> "PairingUri":
        u = urllib.parse.urlparse(uri)
        if u.scheme != "tvtouch" or u.netloc != "pair":
            raise ValueError("not a tvtouch pairing uri")
        q = urllib.parse.parse_qs(u.query)
        host, _, port = q["h"][0].rpartition(":")
        secret = unb64u(q["k"][0])
        if len(secret) != 32:
            raise ValueError("secret must be 32 bytes")
        return PairingUri(host, int(port), q["id"][0], secret, q.get("n", [None])[0])


# --------------------------------------------------------------------------- UDP
@dataclass
class TouchPoint:
    id: int
    state: int
    x: int
    y: int
    confidence: int = 220
    hover_mm: int = 255
    size_mm10: int = 120


@dataclass
class TouchPacket:
    flags: int
    seq: int
    capture_us: int
    points: list[TouchPoint] = field(default_factory=list)

    def encode(self) -> bytes:
        b = struct.pack("<HBBIQB", MAGIC, VERSION, self.flags, self.seq, self.capture_us, len(self.points))
        for p in self.points:
            b += struct.pack("<BBHHBBH", p.id, p.state, p.x, p.y, p.confidence, p.hover_mm, p.size_mm10)
        return b

    @staticmethod
    def decode(b: bytes) -> "TouchPacket":
        if len(b) < 17 or (len(b) - 17) % 10:
            raise ValueError("length")
        magic, ver, flags, seq, cap, count = struct.unpack_from("<HBBIQB", b, 0)
        if magic != MAGIC:
            raise ValueError("magic")
        if ver != VERSION:
            raise ValueError("version")
        if count > 10 or len(b) != 17 + 10 * count:
            raise ValueError("count")
        pts, seen = [], set()
        for i in range(count):
            pid, st, x, y, c, h, s = struct.unpack_from("<BBHHBBH", b, 17 + 10 * i)
            if pid > 9:
                raise ValueError("id")
            if st > 3:
                raise ValueError("state")
            if pid in seen:
                raise ValueError("duplicate")
            seen.add(pid)
            pts.append(TouchPoint(pid, st, x, y, c, h, s))
        return TouchPacket(flags, seq, cap, pts)


def seal_udp(keys: SessionKeys, plain: bytes) -> bytes:
    seq = struct.unpack_from("<I", plain, 4)[0]
    nonce = keys.udp_salt + struct.pack("<Q", seq)
    return plain[:8] + ChaCha20Poly1305(keys.udp_key).encrypt(nonce, plain[8:], plain[:8])


def open_udp(keys: SessionKeys, dgram: bytes) -> bytes:
    if len(dgram) < 33 or len(dgram) > 133:
        raise ValueError("length")
    seq = struct.unpack_from("<I", dgram, 4)[0]
    nonce = keys.udp_salt + struct.pack("<Q", seq)
    return dgram[:8] + ChaCha20Poly1305(keys.udp_key).decrypt(nonce, dgram[8:], dgram[:8])


# --------------------------------------------------------------------------- TCP
def frame_plain(obj: dict) -> bytes:
    js = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()
    return struct.pack(">I", len(js)) + js


def frame_seal(key: bytes, obj: dict, nonce: bytes | None = None) -> bytes:
    js = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode()
    nonce = nonce or os.urandom(12)
    body = nonce + ChaCha20Poly1305(key).encrypt(nonce, js, None)
    return struct.pack(">I", len(body)) + body


def _read_exact(sock: socket.socket, n: int) -> bytes:
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("connection closed")
        buf += chunk
    return buf


def read_frame(sock: socket.socket, key: bytes | None) -> dict:
    (n,) = struct.unpack(">I", _read_exact(sock, 4))
    if n > MAX_FRAME:
        raise ValueError("frame too large")
    body = _read_exact(sock, n)
    if key is None:
        return json.loads(body)
    if n < 28:
        raise ValueError("frame too short")
    return json.loads(ChaCha20Poly1305(key).decrypt(body[:12], body[12:], None))


# --------------------------------------------------------------------------- client session
class SensorClient:
    """Một Sensor tối giản: bắt tay, hello, gửi gói chạm UDP. Dùng cho sensor-sim, replay, fuzzer."""

    def __init__(self, host: str, port: int, host_id: str, secret: bytes, device_id: str,
                 device_name: str = "TVTouch Simulator", pairing: str = "known", log=print):
        self.host, self.port, self.host_id = host, port, host_id
        self.secret, self.device_id, self.device_name, self.pairing = secret, device_id, device_name, pairing
        self.log = log
        self.sock: socket.socket | None = None
        self.udp: socket.socket | None = None
        self.keys: SessionKeys | None = None
        self.udp_port = UDP_PORT
        self.seq = 0
        self.msg_id = 0
        self.hello_ack: dict | None = None
        self.new_secret: bytes | None = None

    def _next_id(self) -> int:
        self.msg_id += 1
        return self.msg_id

    def send(self, obj: dict):
        obj.setdefault("id", self._next_id())
        obj.setdefault("ts", now_us())
        self.sock.sendall(frame_seal(self.keys.tcp_key, obj))

    def recv(self) -> dict:
        return read_frame(self.sock, self.keys.tcp_key)

    def connect(self, timeout: float = 30.0) -> dict:
        self.sock = socket.create_connection((self.host, self.port), timeout=timeout)
        nonce_s = os.urandom(16)
        self.sock.sendall(frame_plain({"type": "session_init", "v": 1, "deviceId": self.device_id,
                                       "deviceName": self.device_name, "nonce": b64u(nonce_s),
                                       "pairing": self.pairing}))
        ack = read_frame(self.sock, None)
        if ack.get("type") != "session_init_ack":
            raise ConnectionError(f"host refused: {ack}")
        nonce_h = unb64u(ack["nonce"])
        if self.host_id and ack["hostId"] != self.host_id:
            raise ConnectionError("hostId mismatch")
        self.host_id = ack["hostId"]
        self.keys = SessionKeys.derive(self.secret, nonce_s, nonce_h)
        self.send({"type": "key_confirm", "mac": confirm_mac(self.keys, b"S", nonce_s, nonce_h, self.host_id, self.device_id)})
        while True:
            m = self.recv()
            t = m.get("type")
            if t == "key_confirm":
                expect = confirm_mac(self.keys, b"H", nonce_s, nonce_h, self.host_id, self.device_id)
                if not hmac.compare_digest(expect, m.get("mac", "")):
                    raise ConnectionError("host key_confirm mismatch")
                if self.pairing == "known":
                    break
            elif t == "pair_pending":
                self.log("waiting for approval on host: " + m.get("message", ""))
            elif t == "pair_complete":
                self.new_secret = unb64u(m["secret"])
                break
            elif t in ("bye", "error"):
                raise ConnectionError(f"host ended session: {m}")
        self.send({"type": "hello", "protocol": 1, "model": "Simulator", "appVersion": "sim-1.0",
                   "deviceName": self.device_name, "capabilities": {"lidar": False, "maxFps": 120, "maxTouches": 10}})
        while True:
            m = self.recv()
            if m.get("type") == "hello_ack":
                self.hello_ack = m
                self.udp_port = int(m.get("udpPort", UDP_PORT))
                break
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            self.udp.setsockopt(socket.IPPROTO_IP, socket.IP_TOS, 0xB8)
        except OSError:
            pass
        return self.hello_ack

    def send_points(self, points: list[TouchPoint], flags: int = 0, capture_us: int | None = None):
        self.seq += 1
        pkt = TouchPacket(flags, self.seq, capture_us if capture_us is not None else now_us(), points)
        self.udp.sendto(seal_udp(self.keys, pkt.encode()), (self.host, self.udp_port))

    def send_raw_udp(self, data: bytes):
        self.udp.sendto(data, (self.host, self.udp_port))

    def close(self, reason: str = "done"):
        try:
            if self.sock and self.keys:
                self.send({"type": "bye", "reason": reason})
        except OSError:
            pass
        for s in (self.sock, self.udp):
            if s:
                s.close()
