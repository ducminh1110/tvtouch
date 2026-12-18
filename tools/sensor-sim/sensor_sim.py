#!/usr/bin/env python3
"""TVTouch Sensor Simulator — giả lập iPhone để kiểm thử Host mà không cần camera.

Ví dụ:
  # Ghép đôi bằng URI trong mã QR (Host → trang chủ → "Sao chép liên kết ghép đôi")
  python3 tools/sensor-sim/sensor_sim.py pair --uri "tvtouch://pair?h=192.168.1.20:47800&id=...&k=..."
  # Ghép đôi bằng mã 6 số (Host sẽ hỏi "Cho phép ...?")
  python3 tools/sensor-sim/sensor_sim.py pair-code --host 192.168.1.20 --host-id 0123456789abcdef --code 482913
  # Chạy kịch bản thao tác
  python3 tools/sensor-sim/sensor_sim.py run tap:0.5,0.5 drag:0.2,0.5,0.8,0.5,800 swipe3:up pinch:0.5,0.5,out --record /tmp/s.jsonl
  # Hiện thử mẫu hiệu chuẩn trên tivi
  python3 tools/sensor-sim/sensor_sim.py calib-demo

Kịch bản (mỗi bước cách nhau 400 ms):
  tap:x,y               chạm và nhả
  hold:x,y,ms           giữ yên
  drag:x1,y1,x2,y2,ms   kéo một ngón
  swipe3:up|down|left|right   vuốt 3 ngón
  swipe4:up             vuốt 4 ngón
  tap2:x,y              chạm 2 ngón
  pinch:x,y,in|out      chụm/mở 2 ngón
  hover:x1,y1,x2,y2,ms  lơ lửng (state 0)
  stall:x,y,ms          chạm xuống rồi NGỪNG gửi gói (kiểm tra Host tự nhả sau 250 ms)
  wait:ms
"""
from __future__ import annotations

import argparse
import json
import math
import os
import sys
import threading
import time
import uuid

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import tvtouch_proto as p  # noqa: E402

STORE = os.path.join(os.path.expanduser("~"), ".config", "tvtouch-sim", "hosts.json")
FPS = 60


def load_store() -> dict:
    try:
        with open(STORE, encoding="utf-8") as f:
            return json.load(f)
    except FileNotFoundError:
        return {"deviceId": str(uuid.uuid4()), "hosts": {}}


def save_store(s: dict):
    os.makedirs(os.path.dirname(STORE), exist_ok=True)
    tmp = STORE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(s, f, indent=2)
    os.chmod(tmp, 0o600)
    os.replace(tmp, STORE)


class Player:
    """Phát chuỗi trạng thái đầy đủ ở 60 Hz, nhịp tim 10 Hz khi rảnh, lặp 'up' 3 gói."""

    def __init__(self, client: p.SensorClient | None, record_path: str | None = None):
        self.c = client
        self.rec = open(record_path, "w", encoding="utf-8") if record_path else None
        self.t0 = p.now_us()
        self.pending_up: dict[int, list] = {}

    def emit(self, pts: list[p.TouchPoint], flags: int = 0):
        cap = p.now_us()
        all_pts = list(pts)
        for pid, (pt, left) in list(self.pending_up.items()):
            if any(q.id == pid for q in pts):
                del self.pending_up[pid]
                continue
            all_pts.append(pt)
            if left <= 1:
                del self.pending_up[pid]
            else:
                self.pending_up[pid] = (pt, left - 1)
        if not all_pts and not flags:
            flags = p.FLAG_HEARTBEAT
        if self.c:
            self.c.send_points(all_pts, flags, cap)
        if self.rec:
            self.rec.write(json.dumps({"tUs": cap - self.t0, "flags": flags,
                                       "points": [[q.id, q.state, q.x, q.y, q.confidence, q.hover_mm, q.size_mm10] for q in all_pts]}) + "\n")

    def release(self, pts: list[p.TouchPoint]):
        ups = [p.TouchPoint(q.id, p.UP, q.x, q.y) for q in pts]
        for u in ups:
            self.pending_up[u.id] = (u, 2)  # 1 gói ngay + 2 gói sau = 3 (protocol.md §5)
        self.emit(ups)

    def frames(self, ms: float):
        n = max(1, int(ms / 1000 * FPS))
        for i in range(n):
            yield i / max(1, n - 1)
            time.sleep(1 / FPS)

    def idle(self, ms: float):
        end = time.monotonic() + ms / 1000
        while time.monotonic() < end:
            if self.pending_up:
                self.emit([])
                time.sleep(1 / FPS)
            else:
                self.emit([], p.FLAG_HEARTBEAT)
                time.sleep(0.1)

    # ----- thao tác
    def stroke(self, paths, ms):
        """paths: list hàm t∈[0,1] → (x,y) chuẩn hoá; mọi ngón chạm xuống cùng lúc."""
        ids = list(range(len(paths)))
        first = True
        last = []
        for t in self.frames(ms):
            last = [p.TouchPoint(i, p.DOWN if first else p.MOVE, p.to_u16(f(t)[0]), p.to_u16(f(t)[1])) for i, f in zip(ids, paths)]
            self.emit(last)
            first = False
        self.release(last)

    def tap(self, x, y, fingers=1):
        offs = [(-0.02 * k, 0) for k in range(fingers)]
        self.stroke([lambda t, o=o: (x + o[0], y + o[1]) for o in offs], 80)

    def run_step(self, step: str):
        kind, _, arg = step.partition(":")
        a = arg.split(",") if arg else []
        f = [float(v) for v in a if v.replace(".", "", 1).replace("-", "", 1).isdigit()]
        if kind == "tap":
            self.tap(f[0], f[1])
        elif kind == "tap2":
            self.tap(f[0], f[1], 2)
        elif kind == "hold":
            self.stroke([lambda t: (f[0], f[1])], f[2])
        elif kind == "drag":
            self.stroke([lambda t: (f[0] + (f[2] - f[0]) * t, f[1] + (f[3] - f[1]) * t)], f[4])
        elif kind in ("swipe3", "swipe4"):
            n = 3 if kind == "swipe3" else 4
            d = {"up": (0, -0.3), "down": (0, 0.3), "left": (-0.3, 0), "right": (0.3, 0)}[a[0]]
            self.stroke([lambda t, k=k: (0.42 + 0.06 * k + d[0] * t, 0.6 + d[1] * t - (0.3 if d[1] > 0 else 0)) for k in range(n)], 350)
        elif kind == "pinch":
            cx, cy = f[0], f[1]
            r0, r1 = (0.05, 0.2) if a[2] == "out" else (0.2, 0.05)
            self.stroke([lambda t, s=s: (cx + s * (r0 + (r1 - r0) * t), cy) for s in (-1, 1)], 600)
        elif kind == "hover":
            for t in self.frames(f[4]):
                self.emit([p.TouchPoint(0, p.HOVER, p.to_u16(f[0] + (f[2] - f[0]) * t), p.to_u16(f[1] + (f[3] - f[1]) * t), hover_mm=20)])
        elif kind == "stall":
            pt = p.TouchPoint(0, p.DOWN, p.to_u16(f[0]), p.to_u16(f[1]))
            self.emit([pt])
            time.sleep(f[2] / 1000)  # không gửi gì: Host phải tự nhả sau 250 ms
        elif kind == "wait":
            self.idle(f[0])
        else:
            raise SystemExit(f"bước không hợp lệ: {step}")


def pong_loop(c: p.SensorClient, stop: threading.Event):
    c.sock.settimeout(0.5)
    while not stop.is_set():
        try:
            m = c.recv()
        except TimeoutError:
            continue
        except (OSError, ValueError, ConnectionError):
            return
        t = m.get("type")
        if t == "ping":
            t2 = p.now_us()
            c.send({"type": "pong", "t1": m["t1"], "t2": t2, "t3": p.now_us()})
        elif t in ("bye", "error"):
            print("host:", m)
            stop.set()
        elif t not in ("pong",):
            print("host ->", json.dumps(m, ensure_ascii=False)[:200])


def connect_known(args) -> p.SensorClient:
    s = load_store()
    hosts = s["hosts"]
    if not hosts:
        raise SystemExit("chưa ghép đôi; chạy lệnh pair trước")
    hid = args.host_id or next(iter(hosts))
    h = hosts[hid]
    c = p.SensorClient(args.host or h["host"], h["port"], hid, bytes.fromhex(h["secret"]), s["deviceId"], args.name)
    ack = c.connect()
    print("đã kết nối:", ack.get("os"), "màn hình:", [d.get("name") for d in ack.get("displays", [])])
    return c


def finish_pair(c: p.SensorClient, host: str, port: int):
    if not c.new_secret:
        raise SystemExit("Host không gửi pair_complete")
    s = load_store()
    s["hosts"][c.host_id] = {"host": host, "port": port, "secret": c.new_secret.hex()}
    save_store(s)
    print("ghép đôi thành công với", c.host_id)
    c.close("paired")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--name", default="TVTouch Simulator")
    ap.add_argument("--host", help="ghi đè IP Host đã lưu")
    ap.add_argument("--host-id")
    sub = ap.add_subparsers(dest="cmd", required=True)
    sp = sub.add_parser("pair"); sp.add_argument("--uri", required=True)
    sc = sub.add_parser("pair-code"); sc.add_argument("--host", dest="chost", required=True)
    sc.add_argument("--port", type=int, default=p.TCP_PORT); sc.add_argument("--host-id", dest="chid", required=True)
    sc.add_argument("--code", required=True)
    sr = sub.add_parser("run"); sr.add_argument("steps", nargs="+"); sr.add_argument("--record")
    sr.add_argument("--offline", action="store_true", help="chỉ ghi tệp, không kết nối")
    sub.add_parser("calib-demo")
    args = ap.parse_args()
    s = load_store()

    if args.cmd == "pair":
        u = p.PairingUri.parse(args.uri)
        c = p.SensorClient(u.host, u.port, u.host_id, u.secret, s["deviceId"], args.name, pairing="qr")
        save_store(s)
        c.connect()
        finish_pair(c, u.host, u.port)
    elif args.cmd == "pair-code":
        c = p.SensorClient(args.chost, args.port, args.chid, p.code_pairing_secret(args.code, args.chid),
                           s["deviceId"], args.name, pairing="code")
        save_store(s)
        c.connect(timeout=120)
        finish_pair(c, args.chost, args.port)
    elif args.cmd == "run":
        c = None if args.offline else connect_known(args)
        stop = threading.Event()
        if c:
            c.send({"type": "state", "state": "running", "reason": None})
            threading.Thread(target=pong_loop, args=(c, stop), daemon=True).start()
        pl = Player(c, args.record)
        try:
            for st in args.steps:
                print("→", st)
                pl.run_step(st)
                pl.idle(400)
        finally:
            stop.set()
            if c:
                c.close()
            if pl.rec:
                pl.rec.close()
    elif args.cmd == "calib-demo":
        c = connect_known(args)
        nonce = os.urandom(4).hex()
        c.send({"type": "calib_start", "mode": "full"})
        dots = [{"x": (i + 0.5) / 6, "y": (j + 0.5) / 4} for j in range(4) for i in range(6)]
        crosses = [{"x": x, "y": y} for x, y in ((0.1, 0.1), (0.9, 0.1), (0.9, 0.9), (0.1, 0.9), (0.5, 0.5))]
        seq = [("frame", True, []), ("qr", True, []), ("dots", True, dots), ("dots", False, dots), ("crosses", True, crosses)]
        for i, (pat, on, pts) in enumerate(seq, 1):
            c.send({"type": "calib_show", "pattern": pat, "round": i, "on": on, "nonce": nonce, "points": pts,
                    "dotDiameter": 0.02, "qrSize": 0.12})
            while True:
                m = c.recv()
                if m.get("type") == "calib_shown":
                    print(pat, "on" if on else "off", "→ shown", m.get("widthPx"), "x", m.get("heightPx"))
                    break
            time.sleep(2)
        c.send({"type": "calib_result", "ok": True, "rmsPx": 0.8, "dotsFound": 24, "dotsTotal": 24, "reason": None, "message": "demo"})
        c.send({"type": "calib_hide"})
        c.close()


if __name__ == "__main__":
    main()
