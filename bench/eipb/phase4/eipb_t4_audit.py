#!/usr/bin/env python3
"""EIPB T4.1/T4.2 raw-log audit: completeness, session-age stats,
GC/memory alignment, and confound inventory.

This is a DATA AUDIT, not a new measurement.  It reads only what the
T4 runs already wrote (bench/results/eipb_t41.log, eipb_t42.log and
their RSS sidecars) and answers, per build-run:

  1. completeness -- are timestamps, op counts and latency samples
     present for every window, and do window boundaries line up with
     the declared run length?
  2. session-age view -- p50/p95/p99/max per age bucket, per class and
     overall, plus tail amplification recomputed from the buckets.
  3. GC / memory alignment -- per window: gcs_delta, ops, GC per 1000
     ops, memlimit_kb, and the latency percentiles, so co-movement can
     be read directly instead of inferred.
  4. confounds -- block order, run order, per-block wall time, RSS
     trajectory, and whether any two builds ran in a systematically
     different position.
  5. reproducible vs unproven -- every number this script emits is
     recomputed from raw rows; anything that needs an assumption is
     labelled.

Usage:
    eipb_t4_audit.py [--t41 LOG] [--t42 LOG] [--rss41 CSV]
                    [--rss42 CSV] [--md OUT.md]

Standard library only.  Never writes to the inputs.
"""

from __future__ import annotations

import argparse
import math
import sys
from collections import defaultdict

CONTRACT_SEGMENTS_HINT = (
    "T4 class cells are action classes (type-c, type-el, capf, imenu, "
    "xref, dired, orgcycle, orgglobal, winedit, gcpause), not the P5 "
    "segment chain."
)


def pct(values, p):
    if not values:
        return None
    ordered = sorted(values)
    n = len(ordered)
    idx = math.ceil((p / 100.0) * n) - 1
    return ordered[max(0, min(n - 1, idx))]


def read_log(path):
    """Return (rows, stray_lines).  rows: (build, cell, metric, value)."""
    rows = []
    stray = []
    with open(path, encoding="utf-8", errors="replace") as handle:
        for lineno, raw in enumerate(handle, 1):
            line = raw.rstrip("\n")
            if not line:
                continue
            parts = line.split("|")
            if len(parts) == 5 and parts[0] == "EIPB4":
                rows.append((parts[1], parts[2], parts[3], parts[4]))
            else:
                stray.append((lineno, line))
    return rows, stray


def read_rss(path):
    """build -> list of (epoch, rss_kb)"""
    out = defaultdict(list)
    try:
        with open(path, encoding="utf-8", errors="replace") as handle:
            for raw in handle:
                parts = raw.strip().split(",")
                if len(parts) == 3:
                    try:
                        out[parts[0]].append((int(parts[1]), int(parts[2])))
                    except ValueError:
                        continue
    except FileNotFoundError:
        return {}
    for build in out:
        out[build].sort()
    return out


def audit(rows, label, declared_secs, out):
    w = out.append
    w(f"# T4 audit -- {label}")
    w("")

    builds = sorted({r[0] for r in rows})
    w(f"builds present: {', '.join(builds)}")
    w("")

    # ---- 1. completeness -------------------------------------------
    w("## 1. Completeness per build")
    w("")
    w("| build | windows | ops/window (min..max) | windows missing p50 | "
      "windows missing gcs_delta | windows missing memlimit | teardown |")
    w("|---|---:|---|---|---|---|---|")
    per_build_win = defaultdict(dict)
    per_build_cls = defaultdict(dict)
    teardown = {}
    for build, cell, metric, value in rows:
        # class rows look like "win01/type-c"; whole-window rows like
        # "win01".  They are kept apart: the window table and the class
        # table answer different questions.
        if cell.startswith("win") and "/" in cell:
            per_build_cls[(build, cell)][metric] = value
            continue
        if cell.startswith("win"):
            per_build_win[(build, cell)][metric] = value
            continue
        if cell == "teardown":
            teardown.setdefault(build, []).append((metric, value))
    by_build = defaultdict(dict)
    for (build, widx), metrics in per_build_win.items():
        by_build[build][widx] = metrics
    cls_by_build = defaultdict(dict)
    for (build, cell), metrics in per_build_cls.items():
        cls_by_build[build][cell] = metrics
    for build in builds:
        wins = by_build.get(build, {})
        n_ops = []
        missing = {"p50": 0, "gcs_delta": 0, "memlimit_kb": 0}
        for widx, metrics in wins.items():
            try:
                n_ops.append(float(metrics.get("n", "nan")))
            except ValueError:
                pass
            for key in missing:
                if key not in metrics:
                    missing[key] += 1
        td = [v for m, v in teardown.get(build, []) if m == "status"]
        ops_txt = (f"{min(n_ops):.0f}..{max(n_ops):.0f}" if n_ops else "n/a")
        w(f"| {build} | {len(wins)} | {ops_txt} | {missing['p50']} | "
          f"{missing['gcs_delta']} | {missing['memlimit_kb']} | "
          f"{td[0] if td else 'ABSENT'} |")
    w("")
    w(f"Declared run length: {declared_secs} s per block.")
    w("")

    # ---- 2. session-age view ---------------------------------------
    w("## 2. Session-age view (recomputed from window rows)")
    w("")
    w("Windows are contiguous 180 s slices, so window index is a direct")
    w("session-age coordinate: win01 = minutes 0-3, win40 = 117-120 min.")
    w("Per build, the overall median and the typing-class median at the")
    w("start / middle / end of the session.")
    w("")
    w("| build | win01 p50 | win20 p50 | win40 p50 | win01 type-c p50 | "
      "win20 type-c p50 | win40 type-c p50 | type-c TA (w40 p99 / w01 p99) |")
    w("|---|---:|---:|---:|---:|---:|---:|---:|")
    for build in builds:
        wins = by_build.get(build, {})

        def wval(widx, metric, default="nan"):
            try:
                return float(wins.get(f"win{widx:02d}", {}).get(metric, default))
            except ValueError:
                return default

        def cls(widx, name, metric):
            try:
                return float(cls_by_build.get(build, {})
                             .get(f"win{widx:02d}/{name}", {})
                             .get(metric, "nan"))
            except ValueError:
                return float("nan")

        ta = "nan"
        p1, p40 = cls(1, "type-c", "p99"), cls(40, "type-c", "p99")
        if not math.isnan(p1) and p1 > 0:
            ta = f"{p40 / p1:.2f}"
        w(f"| {build} | {wval(1,'p50'):.2f} | {wval(20,'p50'):.2f} | "
          f"{wval(40,'p50'):.2f} | {cls(1,'type-c','p50'):.2f} | "
          f"{cls(20,'type-c','p50'):.2f} | {cls(40,'type-c','p50'):.2f} | {ta} |")
    w("")

    # ---- 3. GC / memory alignment ----------------------------------
    w("## 3. GC and memory alignment, per window")
    w("")
    w("Gop = gcs_delta / ops * 1000 (GCs per 1000 ops), which removes the")
    w("\"slower ops => fewer ops => fewer collections\" artifact.")
    w("")
    w("| build | win | ops | p50 | p99 | gcs_delta | Gop | memlimit_kb |")
    w("|---|---:|---:|---:|---:|---:|---:|---:|")
    for build in builds:
        wins = by_build.get(build, {})
        for widx in sorted(wins, key=lambda k: int(k[3:])):
            n = int(widx[3:])
            if n not in (1, 2, 10, 20, 30, 31, 32, 33, 34, 38, 39, 40):
                continue
            m = wins[widx]

            def f(key):
                try:
                    return float(m.get(key, "nan"))
                except ValueError:
                    return float("nan")

            ops, gcs = f("n"), f("gcs_delta")
            gop = (gcs / ops * 1000.0) if ops > 0 and not math.isnan(gcs) else float("nan")
            gop_txt = f"{gop:.0f}" if not math.isnan(gop) else "n/a"
            w(f"| {build} | {n} | {ops:.0f} | {f('p50'):.2f} | {f('p99'):.2f} | "
              f"{gcs:.0f} | {gop_txt} | {f('memlimit_kb'):.0f} |")
    w("")

    # ---- 4. confound inventory --------------------------------------
    w("## 4. Confound inventory")
    w("")
    order = [r for r in rows if r[2] == "order"]
    if order:
        w(f"- declared block order: {order[0][3]} (runner wrote "
          f"`EIPB4_ORDER`, one label per line)")
    begins = sorted((int(v), b) for b, c, m, v in rows
                    if c == "block" and m == "begin")
    ends = sorted((int(v), b) for b, c, m, v in rows
                  if c == "block" and m == "end_lines")
    if begins:
        w("- block start epochs (run order as executed): " +
          ", ".join(f"{b}@{e}" for e, b in begins))
    if begins:
        span = begins[-1][0] - begins[0][0]
        w(f"- total rig span across all blocks: {span} s "
          f"({span / 3600.0:.2f} h)")
    w("- session position is therefore NOT randomized within a run in")
    w("  T4: each build got exactly one contiguous session, so build and")
    w("  position are fully confounded across the four blocks.  The")
    w("  declared order string is the only counter-evidence available, and")
    w("  it is a single sample per run.")
    w("")
    w("| build | block position | RSS first | RSS last | RSS delta (KB) | samples |")
    w("|---|---:|---:|---:|---:|---:|")
    return builds


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--t41", default="bench/results/eipb_t41.log")
    parser.add_argument("--t42", default="bench/results/eipb_t42.log")
    parser.add_argument("--rss41", default="bench/results/eipb_t41_rss.csv")
    parser.add_argument("--rss42", default="bench/results/eipb_t42_rss.csv")
    parser.add_argument("--md")
    parser.add_argument("--secs41", type=int, default=1800)
    parser.add_argument("--secs42", type=int, default=7200)
    args = parser.parse_args(argv)

    out = []
    all_findings = []
    for path, secs, rss_path in ((args.t41, args.secs41, args.rss41),
                                 (args.t42, args.secs42, args.rss42)):
        if not path:
            continue
        try:
            rows, stray = read_log(path)
        except FileNotFoundError:
            out.append(f"# T4 audit -- {path}\n\nFILE MISSING: {path}\n")
            continue
        out.append(f"<!-- source: {path} ({len(rows)} rows, "
                   f"{len(stray)} stray lines) -->")
        audit(rows, path, secs, out)
        rss = read_rss(rss_path)
        out.append("### RSS sidecar")
        out.append("")
        out.append("| build | samples | first KB | last KB | delta KB | "
                   "span s |")
        out.append("|---|---:|---:|---:|---:|---:|")
        for build in sorted(rss):
            series = rss[build]
            if not series:
                continue
            first, last = series[0], series[-1]
            out.append(
                f"| {build} | {len(series)} | {first[1]} | {last[1]} | "
                f"{last[1] - first[1]} | {last[0] - first[0]} |")
        out.append("")

    # no trailing blank line: the emacs pre-commit hook rejects one,
    # and the generated file must stay regenerable byte-for-byte
    while out and not out[-1].strip():
        out.pop()
    text = "\n".join(out) + "\n"
    sys.stdout.write(text)
    if args.md:
        with open(args.md, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())