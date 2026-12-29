#!/usr/bin/env python3
"""Summary of join probe CSVs (game/tests/join_probe.gd, JOIN_OUT): per run the worst frame, the
99th percentile and the frames over 33 / 50 / 100 ms; over all runs where the slow frames spend
their time (frame split columns) and which streaming steps ran in them.

    tools/join_report.py run1.csv [run2.csv …] [--slow 33] [--by-step]
"""
import argparse
import collections
import re
import statistics

SPLIT = ["nodes_ms", "flush_ms", "draw_ms", "phys_nodes_ms", "rest_ms"]
# Steps that contain others (tile_world.gd _process): left out of the per-step sums.
OUTER = {"stream build step", "stream check"}


def read(path):
    rows = []
    with open(path) as f:
        head = f.readline().strip().split(";")
        for line in f:
            v = line.rstrip("\n").split(";")
            r = dict(zip(head, v))
            for k in head[:-1]:
                r[k] = float(r[k])
            r["steps"] = [(m.group(1), float(m.group(2))) for m in re.finditer(r"(.+?)=([\d.]+)(?: |$)", r["steps"])]
            rows.append(r)
    return rows


def pct(sorted_v, p):
    return sorted_v[min(len(sorted_v) - 1, int(len(sorted_v) * p))]


def step_kind(name):
    # "join job 'Objekte' 14/8842/5671" -> "join job 'Objekte'"
    return re.sub(r" \d+/\d+/\d+$", "", name)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("csv", nargs="+")
    ap.add_argument("--slow", type=float, default=33.0)
    a = ap.parse_args()
    split = collections.Counter()
    steps = collections.Counter()
    slow_n = 0
    print("%-28s %7s %6s %6s %7s %5s %5s %5s" % ("run", "frames", "p50", "p99", "worst", ">33", ">50", ">100"))
    for path in a.csv:
        rows = read(path)
        ft = sorted(r["frame_ms"] for r in rows)
        print("%-28s %7d %6.1f %6.1f %7.1f %5d %5d %5d" % (path.rsplit("/", 1)[-1], len(ft), statistics.median(ft), pct(ft, 0.99),
              ft[-1], sum(f > 33 for f in ft), sum(f > 50 for f in ft), sum(f > 100 for f in ft)))
        for r in rows:
            if r["frame_ms"] <= a.slow:
                continue
            slow_n += 1
            for k in SPLIT:
                split[k] += r.get(k, r.get("phys_rest_ms", 0.0) if k == "rest_ms" else 0.0)
            for name, ms in r["steps"]:
                if name not in OUTER:
                    steps[step_kind(name)] += ms
    if slow_n:
        print("\n%d frames over %.0f ms; mean split (ms): %s" % (slow_n, a.slow,
              ", ".join("%s %.1f" % (k[:-3], split[k] / slow_n) for k in SPLIT)))
        print("streaming steps in them (total ms):")
        for name, ms in steps.most_common(15):
            print("  %8.0f  %s" % (ms, name))


if __name__ == "__main__":
    main()
