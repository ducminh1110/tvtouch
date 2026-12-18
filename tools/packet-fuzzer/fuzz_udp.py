#!/usr/bin/env python3
"""Bắn gói UDP hỏng vào Host để kiểm tra Host không sập (spec 7.2, 9.1).

Chế độ:
  random     byte ngẫu nhiên độ dài 0..200
  header     gói đúng đầu (magic/version) nhưng thân ngẫu nhiên → hỏng xác thực
  mutate     lấy datagram mã hoá HỢP LỆ rồi lật bit / cắt / nối thêm (cần đã ghép đôi)
  replay     gửi lại datagram hợp lệ cũ (seq cũ) — Host phải bỏ
  oversize   1..1400 byte
Sau khi fuzz, công cụ gửi 1 thao tác chạm hợp lệ và kiểm tra Host vẫn trả lời ping (TCP còn sống).

  python3 tools/packet-fuzzer/fuzz_udp.py --host 127.0.0.1 --count 50000 --mode all
"""
import argparse
import os
import random
import socket
import struct
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "sensor-sim"))
import tvtouch_proto as p  # noqa: E402


def gen(mode, rnd, valid):
    if mode == "random":
        return rnd.randbytes(rnd.randint(0, 200))
    if mode == "header":
        n = rnd.choice([0, 1, 2, 5, 10])
        return struct.pack("<HBBI", p.MAGIC, 1, rnd.randint(0, 255), rnd.getrandbits(32)) + rnd.randbytes(9 + 10 * n + 16)
    if mode == "oversize":
        return rnd.randbytes(rnd.randint(1, 1400))
    if mode in ("mutate", "replay") and valid:
        d = bytearray(rnd.choice(valid))
        if mode == "replay":
            return bytes(d)
        op = rnd.randint(0, 3)
        if op == 0:
            for _ in range(rnd.randint(1, 4)):
                d[rnd.randrange(len(d))] ^= 1 << rnd.randrange(8)
        elif op == 1:
            d = d[: rnd.randrange(len(d))]
        elif op == 2:
            d += rnd.randbytes(rnd.randint(1, 20))
        else:
            d[4:8] = struct.pack("<I", rnd.getrandbits(32))
        return bytes(d)
    return rnd.randbytes(rnd.randint(0, 200))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=p.UDP_PORT)
    ap.add_argument("--count", type=int, default=20000)
    ap.add_argument("--mode", default="all", choices=["all", "random", "header", "mutate", "replay", "oversize"])
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--rate", type=float, default=5000, help="gói/giây")
    ap.add_argument("--no-session", action="store_true", help="không kết nối (chỉ random/header/oversize)")
    args = ap.parse_args()
    rnd = random.Random(args.seed)
    valid, c = [], None
    if not args.no_session:
        import sensor_sim
        ns = argparse.Namespace(host=args.host, host_id=None, name="TVTouch Fuzzer")
        c = sensor_sim.connect_known(ns)
        for i in range(50):
            c.seq += 1
            pkt = p.TouchPacket(0, c.seq, p.now_us(), [p.TouchPoint(0, p.DOWN if i == 0 else p.MOVE, 1000 + i * 100, 2000)])
            valid.append(p.seal_udp(c.keys, pkt.encode()))
    modes = ["random", "header", "oversize"] + (["mutate", "replay"] if valid else [])
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    t0 = time.monotonic()
    for i in range(args.count):
        m = rnd.choice(modes) if args.mode == "all" else args.mode
        s.sendto(gen(m, rnd, valid), (args.host, c.udp_port if c else args.port))
        if args.rate and i % 100 == 0:
            ahead = t0 + i / args.rate - time.monotonic()
            if ahead > 0:
                time.sleep(ahead)
    print(f"đã gửi {args.count} gói hỏng trong {time.monotonic() - t0:.1f}s")
    if c:
        c.send_points([p.TouchPoint(1, p.DOWN, 30000, 30000)])
        c.send_points([p.TouchPoint(1, p.UP, 30000, 30000)])
        c.sock.settimeout(5)
        c.send({"type": "ping", "t1": p.now_us()})
        while True:
            m = c.recv()
            if m.get("type") == "pong":
                print("Host vẫn sống (pong nhận được) ✔")
                break
        c.close("fuzz done")


if __name__ == "__main__":
    main()
