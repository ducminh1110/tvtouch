#!/usr/bin/env python3
"""Phát lại một phiên gói chạm đã ghi (JSONL) tới Host thật, giữ đúng nhịp thời gian.

Định dạng mỗi dòng: {"tUs": <µs từ đầu phiên>, "flags": <u8>, "points": [[id,state,x,y,conf,hoverMm,sizeMm10], ...]}
Tệp được tạo bởi `sensor_sim.py run ... --record` hoặc bởi bộ ghi phiên của Host (Diagnostics → Ghi phiên).

Phát lại phiên ở mức HÌNH ẢNH (khung hình camera → TouchEngine) dùng công cụ Swift:
  cd ios/Packages/TVTouchKit && swift run tvtouch-replay run <thư-mục-phiên>

Ví dụ:
  python3 tools/replay/replay_packets.py /tmp/s.jsonl --speed 1.0
  python3 tools/replay/replay_packets.py /tmp/s.jsonl --drop 0.1   # mô phỏng mất 10% gói
"""
import argparse
import json
import os
import random
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "sensor-sim"))
import tvtouch_proto as p  # noqa: E402
import sensor_sim  # noqa: E402


def load(path):
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line:
                yield json.loads(line)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("session")
    ap.add_argument("--speed", type=float, default=1.0)
    ap.add_argument("--drop", type=float, default=0.0, help="tỉ lệ bỏ gói ngẫu nhiên (0..1)")
    ap.add_argument("--jitter-ms", type=float, default=0.0, help="trễ ngẫu nhiên thêm cho mỗi gói")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--host"); ap.add_argument("--host-id"); ap.add_argument("--name", default="TVTouch Replay")
    args = ap.parse_args()
    rnd = random.Random(args.seed)
    c = sensor_sim.connect_known(args)
    start = time.monotonic()
    sent = dropped = 0
    try:
        for rec in load(args.session):
            due = start + rec["tUs"] / 1e6 / args.speed + rnd.uniform(0, args.jitter_ms) / 1000
            delay = due - time.monotonic()
            if delay > 0:
                time.sleep(delay)
            if rnd.random() < args.drop:
                dropped += 1
                continue
            pts = [p.TouchPoint(*q) for q in rec["points"]]
            c.send_points(pts, rec.get("flags", 0))
            sent += 1
    finally:
        c.close("replay done")
    print(json.dumps({"sent": sent, "dropped": dropped, "seconds": round(time.monotonic() - start, 3)}))


if __name__ == "__main__":
    main()
