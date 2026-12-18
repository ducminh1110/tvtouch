#!/usr/bin/env python3
"""Phân tích độ trễ TVTouch và so với chỉ số nghiệm thu (spec mục 1, 7.1).

Nguồn dữ liệu:
  log    log JSON của Host (Serilog compact, mỗi dòng 1 đối tượng). Lấy mọi số trong trường --field
         (mặc định tự dò: LatencyMs, latencyMs, LatencyUs/1000).
  video  CSV từ phép đo quay video 240 fps (spec 9.2.2): cột touch_frame,ring_frame[,tv_lag_ms]
  csv    một cột số ms

  python3 tools/latency-analyzer/analyze_latency.py log ~/.local/share/TVTouch/logs/host-*.json
  python3 tools/latency-analyzer/analyze_latency.py video measure.csv --fps 240
Thoát mã 1 nếu không đạt p50 ≤ 80 ms hoặc p95 ≤ 120 ms.
"""
import argparse
import csv
import glob
import json
import math
import sys

TARGET_P50, TARGET_P95 = 80.0, 120.0


def pct(sorted_vals, q):
    if not sorted_vals:
        return float("nan")
    k = (len(sorted_vals) - 1) * q
    lo, hi = math.floor(k), math.ceil(k)
    return sorted_vals[lo] + (sorted_vals[hi] - sorted_vals[lo]) * (k - lo)


def from_log(paths, field):
    out = []
    for pat in paths:
        for path in glob.glob(pat) or [pat]:
            with open(path, encoding="utf-8", errors="replace") as f:
                for line in f:
                    try:
                        o = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if field:
                        v = o.get(field)
                    else:
                        v = o.get("LatencyMs", o.get("latencyMs"))
                        if v is None and o.get("LatencyUs") is not None:
                            v = o["LatencyUs"] / 1000
                    if isinstance(v, (int, float)) and 0 <= v < 10000:
                        out.append(float(v))
    return out


def from_video(path, fps):
    out = []
    with open(path, newline="") as f:
        for row in csv.DictReader(f):
            ms = (int(row["ring_frame"]) - int(row["touch_frame"])) * 1000.0 / fps
            ms -= float(row.get("tv_lag_ms") or 0)
            out.append(ms)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("source", choices=["log", "video", "csv"])
    ap.add_argument("paths", nargs="+")
    ap.add_argument("--field")
    ap.add_argument("--fps", type=float, default=240.0)
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    if a.source == "log":
        vals = from_log(a.paths, a.field)
    elif a.source == "video":
        vals = from_video(a.paths[0], a.fps)
    else:
        vals = [float(r[0]) for p_ in a.paths for r in csv.reader(open(p_)) if r and r[0].replace(".", "", 1).isdigit()]
    vals.sort()
    if not vals:
        print("không có mẫu độ trễ nào", file=sys.stderr)
        sys.exit(2)
    res = {"n": len(vals), "min": vals[0], "p50": pct(vals, .5), "p90": pct(vals, .9), "p95": pct(vals, .95),
           "p99": pct(vals, .99), "max": vals[-1], "mean": sum(vals) / len(vals)}
    res["pass"] = res["p50"] <= TARGET_P50 and res["p95"] <= TARGET_P95
    if a.json:
        print(json.dumps(res, indent=2))
    else:
        print(f"mẫu: {res['n']}")
        for k in ("min", "p50", "p90", "p95", "p99", "max", "mean"):
            print(f"  {k:>4}: {res[k]:7.1f} ms")
        print(f"  mục tiêu p50 ≤ {TARGET_P50:.0f} ms: {'ĐẠT' if res['p50'] <= TARGET_P50 else 'KHÔNG ĐẠT'}")
        print(f"  mục tiêu p95 ≤ {TARGET_P95:.0f} ms: {'ĐẠT' if res['p95'] <= TARGET_P95 else 'KHÔNG ĐẠT'}")
        # biểu đồ cột chữ
        buckets = [0] * 10
        for v in vals:
            buckets[min(9, int(v // 20))] += 1
        for i, b in enumerate(buckets):
            label = f"{i*20:>3}-{i*20+19:<3}" if i < 9 else "180+   "
            print(f"  {label} ms |{'█' * round(40 * b / max(buckets))} {b}")
    sys.exit(0 if res["pass"] else 1)


if __name__ == "__main__":
    main()
