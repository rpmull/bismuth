#!/usr/bin/env python3
"""Turns gfxbench/bgfxbench output (tab-separated lines: lib backend bench
case metric value unit) into Markdown tables, one per backend: each metric
for std.gfx and bgfx side by side, with std.gfx's value as a share of
bgfx's (below 1.00 is faster for times, above 1.00 is faster for rates).
std.gfx's sorted submit cases are set against bgfx's case of the same
name without ", sorted", since bgfx sorts every view.

    python3 bench/gfx/results.py out/windows.tsv [more.tsv ...]
"""
import sys
from collections import OrderedDict

RATES = ("gb_per_s",)


def num(v):
    """Three significant digits, without exponents."""
    if v >= 100:
        return f"{v:,.0f}"
    return f"{v:.3g}"


def main(paths):
    rows = OrderedDict()   # (backend, bench, case, metric) -> {lib: (value, unit)}
    for path in paths:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                parts = line.rstrip("\r\n").split("\t")
                if len(parts) != 7 or parts[0] not in ("bismuth", "bgfx"):
                    continue
                lib, backend, bench, case, metric, value, unit = parts
                rows.setdefault((backend, bench, case, metric), {})[lib] = (float(value), unit)
    backends = OrderedDict((k[0], None) for k in rows)
    for backend in backends:
        print(f"\n### {backend}\n")
        print("| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |")
        print("|---|---|---|---:|---:|---:|")
        for (be, bench, case, metric), libs in rows.items():
            if be != backend:
                continue
            ours = libs.get("bismuth")
            theirs = libs.get("bgfx")
            if theirs is None and case.endswith(", sorted"):
                # bgfx always sorts: its in-order case is the one to compare with
                theirs = rows.get((be, bench, case[: -len(", sorted")], metric), {}).get("bgfx")
            unit = (ours or theirs)[1]
            fmt = lambda v: "—" if v is None else f"{num(v[0])} {unit}"
            ratio = "—"
            if ours and theirs and theirs[0] > 0:
                r = ours[0] / theirs[0]
                ratio = f"{r:.2f}" if r >= 0.1 else f"{r:.3f}"
                if metric.endswith(RATES):
                    ratio += " (rate)"
            print(f"| {bench} | {case} | {metric} | {fmt(ours)} | {fmt(theirs)} | {ratio} |")


if __name__ == "__main__":
    main(sys.argv[1:])
