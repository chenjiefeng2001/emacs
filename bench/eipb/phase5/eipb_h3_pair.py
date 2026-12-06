#!/usr/bin/env python3
"""H3 pair verdict -- applies the FROZEN rules of
phase5/report/H3_PREREGISTRATION.md section 3.3 to two arm logs.

Inert until an H3 pair exists.  Nothing here decides whether H3 is
supported; it only decides whether the pair may be compared at all.

GATING (any one => INVALID_PAIR):
  1. |foreign_cpu_frac(control) - foreign_cpu_frac(treatment)| > 0.15
  2. foreign_cpu_frac > 0.30 in either arm
  3. total ops differ by more than 10%
REPORTED, NOT GATING:
  4. symmetric load1 ratio > 1.5  -> LOAD1_FLAG

Usage:
    eipb_h3_pair.py CONTROL.log TREATMENT.log [--json]

Thresholds are duplicated from the contract ON PURPOSE: this file is
the executable statement of those numbers, and if the two ever
disagree the contract governs and the disagreement is a bug.
"""

from __future__ import annotations

import argparse
import json
import sys

# FROZEN -- keep in sync with H3_PREREGISTRATION.md section 3.3
FOREIGN_DIFF_MAX = 0.15
FOREIGN_ABS_MAX = 0.30
OPS_DIFF_MAX = 0.10
LOAD1_RATIO_FLAG = 1.5


def read_log(path):
    """Return dict with ops, foreign (per window), load1 samples.

    `windows` counts DISTINCT window ids: a window emits ~20 metrics,
    so counting rows would report ~20x too many.
    """
    foreign, load1, ops = [], [], None
    foreign_run = None
    win_ids = set()
    with open(path, encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            parts = raw.rstrip("\n").split("|")
            if len(parts) != 5 or parts[0] != "EIPB4":
                continue
            cell, metric, value = parts[2], parts[3], parts[4]
            if cell == "meta" and metric == "ops":
                ops = float(value)
            if cell == "meta" and metric == "foreign_cpu_frac_run":
                # Run-level value, kept SEPARATE from the window list.
                # (Bug found 2026-12-06: both went into one list and
                # foreign[0] -- the win02 window value, since the meta
                # row is emitted last -- was reported as the run value.
                # Thresholds unchanged; see H3_ABORTED_PAIR1.md sec. 4.)
                foreign_run = float(value)
            if cell.startswith("win") and "/" not in cell:
                win_ids.add(cell)
                if metric == "foreign_cpu_frac":
                    foreign.append(float(value))
                elif metric == "load1":
                    load1.append(float(value))
    return {"ops": ops, "foreign": foreign, "load1": load1,
            "windows": len(win_ids),
            "foreign_max": max(foreign) if foreign else None,
            "foreign_run": foreign_run}


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("control")
    parser.add_argument("treatment")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    ctl = read_log(args.control)
    trt = read_log(args.treatment)

    reasons = []
    # rule 1
    if ctl["foreign_run"] is None or trt["foreign_run"] is None:
        reasons.append("foreign_cpu_frac missing in one arm; pair not comparable")
    else:
        diff = abs(ctl["foreign_run"] - trt["foreign_run"])
        if diff > FOREIGN_DIFF_MAX:
            reasons.append(f"rule1: foreign_cpu_frac differs by {diff:.4f} "
                           f"(max {FOREIGN_DIFF_MAX})")
    # rule 2
    for name, arm in (("control", ctl), ("treatment", trt)):
        if arm["foreign_max"] is not None and arm["foreign_max"] > FOREIGN_ABS_MAX:
            reasons.append(f"rule2: {name} foreign_cpu_frac window peak "
                           f"{arm['foreign_max']:.4f} > {FOREIGN_ABS_MAX}")
    # rule 3
    if ctl["ops"] is None or trt["ops"] is None:
        reasons.append("ops missing in one arm; workload equivalence unknown")
    else:
        hi, lo = max(ctl["ops"], trt["ops"]), min(ctl["ops"], trt["ops"])
        rel = (hi - lo) / lo if lo else float("inf")
        if rel > OPS_DIFF_MAX:
            reasons.append(f"rule3: ops differ by {rel * 100:.1f}% "
                           f"(max {OPS_DIFF_MAX * 100:.0f}%)")
    # reported flag
    flags = []
    if ctl["load1"] and trt["load1"]:
        c = sum(ctl["load1"]) / len(ctl["load1"])
        t = sum(trt["load1"]) / len(trt["load1"])
        ratio = max(c, t) / min(c, t) if min(c, t) > 0 else float("inf")
        if ratio > LOAD1_RATIO_FLAG:
            flags.append(f"LOAD1_FLAG: mean load1 ratio {ratio:.2f} "
                         f"> {LOAD1_RATIO_FLAG} (reported, not gating)")

    verdict = "INVALID_PAIR" if reasons else "PAIR_VALID"
    result = {
        "verdict": verdict,
        "gating_reasons": reasons,
        "reported_flags": flags,
        "control": {k: ctl[k] for k in ("ops", "foreign_run", "foreign_max",
                                        "windows")},
        "treatment": {k: trt[k] for k in ("ops", "foreign_run", "foreign_max",
                                          "windows")},
        "thresholds": {
            "foreign_diff_max": FOREIGN_DIFF_MAX,
            "foreign_abs_max": FOREIGN_ABS_MAX,
            "ops_diff_max": OPS_DIFF_MAX,
            "load1_ratio_flag": LOAD1_RATIO_FLAG,
        },
    }
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(f"H3_PAIR_VERDICT|{verdict}")
        print(f"  control : ops={ctl['ops']} windows={ctl['windows']} "
              f"foreign_run={ctl['foreign_run']} "
              f"foreign_window_peak={ctl['foreign_max']}")
        print(f"  treatment: ops={trt['ops']} windows={trt['windows']} "
              f"foreign_run={trt['foreign_run']} "
              f"foreign_window_peak={trt['foreign_max']}")
        for r in reasons:
            print(f"  GATING  {r}")
        for f in flags:
            print(f"  FLAG    {f}")
        if not reasons:
            print("  pair may be compared; H3's decision rules (contract "
                  "section 5) then apply")
    return 1 if reasons else 0


if __name__ == "__main__":
    sys.exit(main())