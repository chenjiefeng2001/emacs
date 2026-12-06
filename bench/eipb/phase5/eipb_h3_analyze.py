#!/usr/bin/env python3
"""H3 decision verdict -- applies the FROZEN rules of
phase5/report/H3_PREREGISTRATION.md section 5 to a Control/Treatment
pair of soak logs, on top of the section 3.3 pair-validity gate
(eipb_h3_pair.py, whose thresholds are imported, not duplicated).

Section 5 requires ALL THREE for SUPPORTED:
  1. Mechanism observed: Treatment undo_len growth flat while Control
     grows.
  2. Improvement magnitude: Treatment typing-class p50 growth factor
     (w40/w1) at least 25% lower than Control's AND Treatment absolute
     w40 typing p50 at least 25% lower.
  3. Not explained away: pair VALID under 3.3, ops within 10%, and the
     improvement not attributable to load / ops / gcs_delta /
     memlimit_kb / duty differences.

Typing class is `type-c`, the canonical drift class of T4.1/T4.2 and
the T4 audit (phase4/report/PHASE4_2.md, T4_AUDIT.md).

Operationalizations declared HERE, before any H3 run exists, where
section 5 states a principle without a number (the 25% magnitude and
the 10% ops numbers are the contract's, unchanged):

  mechanism_suppressed =
      control undo_len grows (final > first, non-decreasing), AND
      treatment final undo_len <= 10% of control final undo_len, AND
      treatment undo_len growth (final - first) <= 10% of control's.
  drift_reproduced = control type-c p50 growth (w40/w1) >= 2.0.
      Section 6: a Control arm that does not drift cannot test a
      drift hypothesis; T4 growth was 19-92x, so 2x is far below the
      phenomenon being tested.
  confound bands (rule 3, beyond the 3.3 gates):
      gcs_delta totals ratio (treatment/control) within [0.5, 2.0]
      final memlimit_kb ratio within [0.67, 1.5]
      load1 and duty are REPORTED (with the contract's LOAD1_FLAG),
      not gating: load1 was deliberately demoted in section 3.2, and
      the binding load gate is foreign_cpu_frac under 3.3.

Integrity checks (a failed check => UNRESOLVED, data reported intact):
  - emitted per-window type-c p50 recomputed from the per-op rows
    (same percentile definition as eipb4--pct) within 0.001 ms;
  - both arms reach win40 with a type-c p50 (the decision's w40);
  - clean teardown row present (exit-clean, no FATAL).

Usage:
    eipb_h3_analyze.py CONTROL.log TREATMENT.log [--json]

Exit code: 0 for SUPPORTED / DISCONFIRMED (a verdict was reached),
1 for UNRESOLVED (invalid pair, incomplete, no suppression, drift not
reproduced, confound band exceeded, or integrity failure).
"""

from __future__ import annotations

import argparse
import json
import math
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import eipb_h3_pair  # noqa: E402  (thresholds imported, section 3.3)

# FROZEN by H3_PREREGISTRATION.md section 5.
IMPROVEMENT_MIN = 0.25          # >=25% lower on BOTH legs
# Declared here, before any H3 data (see module docstring).
SUPPRESSION_FRAC = 0.10         # treatment <=10% of control, final & growth
DRIFT_REPRODUCED_MIN = 2.0      # control type-c p50 w40/w1
GCS_RATIO_BAND = (0.5, 2.0)
MEMLIMIT_RATIO_BAND = (0.67, 1.5)
TYPING_CLASS = "type-c"
DECISION_WINDOW = 40


def pct(sorted_vals, p):
    """Replicates eipb4--pct: index = clamp(ceil(p/100 * n) - 1)."""
    n = len(sorted_vals)
    if n == 0:
        return None
    idx = max(0, min(n - 1, math.ceil(p / 100.0 * n) - 1))
    return sorted_vals[idx]


def read_arm(path):
    """Parse one soak log into per-window series plus integrity data."""
    win = {}          # wid -> {metric: float-or-str}
    cls_p50 = {}      # (wid, class) -> emitted p50
    per_op = {}       # (wid, class) -> [d_ms, ...]
    meta = {}
    teardown_clean = False
    fatal = False
    with open(path, encoding="utf-8", errors="replace") as fh:
        for raw in fh:
            parts = raw.rstrip("\n").split("|")
            if len(parts) != 5 or parts[0] != "EIPB4":
                continue
            _, build, cell, metric, value = parts
            if cell == "teardown" and metric == "msg" and value == "exit-clean":
                teardown_clean = True
            if cell == "FATAL" or metric == "FATAL":
                fatal = True
            if cell == "meta":
                try:
                    meta[metric] = float(value)
                except ValueError:
                    meta[metric] = value
                continue
            if "/op/" in cell:  # winNN/<class>/op/NNNNNN
                base, _, _seq = cell.partition("/op/")
                wid, _, cls = base.partition("/")
                if metric == "d_ms":
                    try:
                        per_op.setdefault((wid, cls), []).append(float(value))
                    except ValueError:
                        pass
                continue
            if "/" in cell:     # winNN/<class>
                wid, _, cls = cell.partition("/")
                if metric == "p50":
                    try:
                        cls_p50[(wid, cls)] = float(value)
                    except ValueError:
                        pass
                continue
            # plain winNN cell only (teardown etc. are not windows:
            # counting them would inflate the window list and fail
            # the emitted-p50 cross-check on a non-window)
            if not re.fullmatch(r"win\d+", cell):
                continue
            slot = win.setdefault(cell, {})
            try:
                slot[metric] = float(value)
            except ValueError:
                slot[metric] = value
    windows = sorted(win.keys())
    return {"windows": windows, "win": win, "cls_p50": cls_p50,
            "per_op": per_op, "meta": meta,
            "teardown_clean": teardown_clean, "fatal": fatal}


def series(arm, metric, cls=None):
    """[(wid, value)] in window order for a winNN metric or class p50."""
    out = []
    for wid in arm["windows"]:
        if cls is not None:
            v = arm["cls_p50"].get((wid, cls))
        else:
            v = arm["win"].get(wid, {}).get(metric)
        if isinstance(v, (int, float)):
            out.append((wid, v))
    return out


def wid_of(n):
    return f"win{n:02d}"


def check_integrity(arm):
    """Recompute type-c p50 per window from per-op rows; compare emitted."""
    diffs, checked, missing = [], 0, []
    for wid in arm["windows"]:
        emitted = arm["cls_p50"].get((wid, TYPING_CLASS))
        rows = arm["per_op"].get((wid, TYPING_CLASS), [])
        if emitted is None:
            missing.append(wid)
            continue
        if rows:
            got = pct(sorted(rows), 50)
            diffs.append(abs(got - emitted))
            checked += 1
    maxdiff = max(diffs) if diffs else None
    ok = (maxdiff is not None and maxdiff <= 0.001
          and not missing and arm["teardown_clean"] and not arm["fatal"])
    return {"ok": ok, "windows_checked": checked,
            "max_abs_p50_diff_ms": maxdiff,
            "windows_missing_emitted_p50": missing,
            "teardown_clean": arm["teardown_clean"], "fatal": arm["fatal"]}


def arm_summary(arm):
    undo = series(arm, "undo_len")
    typ = series(arm, TYPING_CLASS, cls=TYPING_CLASS)
    gcs = [v for _w, v in series(arm, "gcs_delta")]
    load1 = [v for _w, v in series(arm, "load1")]
    mem = series(arm, "memlimit_kb")
    duty = [arm["win"][w].get("duty") for w in arm["windows"]]
    pacing = sum(1 for d in duty if d == "PACING_LIMITED")
    first_w, last_w = wid_of(1), wid_of(DECISION_WINDOW)

    def at(s, wid):
        d = dict(s)
        return d.get(wid)

    u_first = undo[0][1] if undo else None
    u_final = at(undo, last_w) if undo else None
    u_monotonic = all(b >= a for (_w1, a), (_w2, b) in zip(undo, undo[1:]))

    t_first, t_final = at(typ, first_w), at(typ, last_w)
    growth = (t_final / t_first) if (t_first and t_final) else None

    return {
        "windows": len(arm["windows"]),
        "ops": arm["meta"].get("ops"),
        "undo_len_first": u_first,
        "undo_len_final": u_final,
        "undo_len_last_window": undo[-1][1] if undo else None,
        "undo_len_growth": (u_final - u_first
                            if None not in (u_first, u_final) else None),
        "undo_len_monotonic_nondecreasing": u_monotonic if undo else None,
        "typing_p50_w1": t_first,
        "typing_p50_w40": t_final,
        "typing_growth_w40_w1": growth,
        "gcs_delta_total": sum(gcs) if gcs else None,
        "memlimit_kb_final": mem[-1][1] if mem else None,
        "load1_mean": (sum(load1) / len(load1)) if load1 else None,
        "duty_pacing_limited_frac": (pacing / len(duty)) if duty else None,
        "undo_len_measure_ms_max":
            max([v for _w, v in series(arm, "undo_len_measure_ms")],
                default=None),
    }


def ratio(a, b):
    if a is None or b is None or b == 0:
        return None
    return a / b


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("control")
    ap.add_argument("treatment")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)

    ctl_arm, trt_arm = read_arm(args.control), read_arm(args.treatment)
    ctl, trt = arm_summary(ctl_arm), arm_summary(trt_arm)
    integ_ctl, integ_trt = check_integrity(ctl_arm), check_integrity(trt_arm)

    # Section 3.3 validity, via the pair tool's own logic.
    pair_ctl = eipb_h3_pair.read_log(args.control)
    pair_trt = eipb_h3_pair.read_log(args.treatment)
    pair_reasons = []
    if pair_ctl["foreign_run"] is None or pair_trt["foreign_run"] is None:
        pair_reasons.append("foreign_cpu_frac missing in one arm")
    elif abs(pair_ctl["foreign_run"] - pair_trt["foreign_run"]) \
            > eipb_h3_pair.FOREIGN_DIFF_MAX:
        pair_reasons.append("rule1: foreign_run diff exceeds 0.15")
    for name, a in (("control", pair_ctl), ("treatment", pair_trt)):
        if a["foreign_max"] is not None \
                and a["foreign_max"] > eipb_h3_pair.FOREIGN_ABS_MAX:
            pair_reasons.append(f"rule2: {name} foreign window peak > 0.30")
    if pair_ctl["ops"] is None or pair_trt["ops"] is None:
        pair_reasons.append("ops missing in one arm")
    else:
        rel = (max(pair_ctl["ops"], pair_trt["ops"])
               - min(pair_ctl["ops"], pair_trt["ops"])) \
            / min(pair_ctl["ops"], pair_trt["ops"])
        if rel > eipb_h3_pair.OPS_DIFF_MAX:
            pair_reasons.append(f"rule3: ops differ by {rel*100:.1f}%")

    checks = {}
    # Rule 1 -- mechanism.
    cu, tu = ctl["undo_len_growth"], trt["undo_len_growth"]
    checks["control_undo_grows_monotonically"] = bool(
        ctl["undo_len_final"] is not None
        and ctl["undo_len_first"] is not None
        and ctl["undo_len_final"] > ctl["undo_len_first"]
        and ctl["undo_len_monotonic_nondecreasing"])
    checks["treatment_final_le_10pct_of_control"] = bool(
        None not in (trt["undo_len_final"], ctl["undo_len_final"])
        and trt["undo_len_final"] <= SUPPRESSION_FRAC * ctl["undo_len_final"])
    checks["treatment_growth_le_10pct_of_control"] = bool(
        cu is not None and tu is not None and cu > 0
        and tu <= SUPPRESSION_FRAC * cu)
    mechanism = all(checks[k] for k in (
        "control_undo_grows_monotonically",
        "treatment_final_le_10pct_of_control",
        "treatment_growth_le_10pct_of_control"))

    # Rule 2 -- magnitude, both legs.
    growth_leg = bool(
        ctl["typing_growth_w40_w1"] is not None
        and trt["typing_growth_w40_w1"] is not None
        and trt["typing_growth_w40_w1"]
        <= (1 - IMPROVEMENT_MIN) * ctl["typing_growth_w40_w1"])
    abs_leg = bool(
        ctl["typing_p50_w40"] is not None and trt["typing_p50_w40"] is not None
        and trt["typing_p50_w40"] <= (1 - IMPROVEMENT_MIN) * ctl["typing_p50_w40"])
    checks["growth_at_least_25pct_lower"] = growth_leg
    checks["w40_abs_at_least_25pct_lower"] = abs_leg
    magnitude = growth_leg and abs_leg

    # Rule 3 -- confound bands beyond the 3.3 gates.
    gcs_ratio = ratio(trt["gcs_delta_total"], ctl["gcs_delta_total"])
    mem_ratio = ratio(trt["memlimit_kb_final"], ctl["memlimit_kb_final"])
    confounds = {}
    confounds["gcs_total_ratio"] = gcs_ratio
    confounds["gcs_within_band"] = bool(
        gcs_ratio is not None and GCS_RATIO_BAND[0] <= gcs_ratio <= GCS_RATIO_BAND[1])
    confounds["memlimit_final_ratio"] = mem_ratio
    confounds["memlimit_within_band"] = bool(
        mem_ratio is not None
        and MEMLIMIT_RATIO_BAND[0] <= mem_ratio <= MEMLIMIT_RATIO_BAND[1])

    drift_reproduced = bool(
        ctl["typing_growth_w40_w1"] is not None
        and ctl["typing_growth_w40_w1"] >= DRIFT_REPRODUCED_MIN)
    complete = bool(
        ctl["typing_p50_w40"] is not None and trt["typing_p50_w40"] is not None
        and ctl["typing_p50_w1"] is not None and trt["typing_p50_w1"] is not None)

    reasons = []
    if pair_reasons:
        reasons.append("pair INVALID under 3.3: " + "; ".join(pair_reasons))
    if not (integ_ctl["ok"] and integ_trt["ok"]):
        reasons.append("integrity check failed in one arm (see integrity)")
    if not complete:
        reasons.append("incomplete for the w40/w1 decision: win01 or win40 "
                       "type-c p50 missing in one arm")
    if not mechanism:
        reasons.append("mechanism not observed (rule 1 fails)")
    if complete and not drift_reproduced:
        reasons.append("control typing drift did not reproduce "
                       "(growth < 2x); section 6 stops the test")
    if not (confounds["gcs_within_band"] and confounds["memlimit_within_band"]):
        reasons.append("confound band exceeded (gcs_delta/memlimit_kb)")

    if reasons:
        verdict = "UNRESOLVED"
    elif magnitude:
        verdict = "SUPPORTED"
    else:
        verdict = "DISCONFIRMED"

    result = {
        "verdict": verdict,
        "unresolved_reasons": reasons,
        "pair_valid": not pair_reasons,
        "integrity": {"control": integ_ctl, "treatment": integ_trt},
        "mechanism_suppressed": mechanism,
        "drift_reproduced_in_control": drift_reproduced,
        "magnitude_both_legs_at_least_25pct": magnitude,
        "checks": checks,
        "confounds": confounds,
        "control": ctl,
        "treatment": trt,
        "thresholds": {
            "improvement_min": IMPROVEMENT_MIN,
            "suppression_frac": SUPPRESSION_FRAC,
            "drift_reproduced_min": DRIFT_REPRODUCED_MIN,
            "gcs_ratio_band": GCS_RATIO_BAND,
            "memlimit_ratio_band": MEMLIMIT_RATIO_BAND,
            "typing_class": TYPING_CLASS,
            "decision_window": DECISION_WINDOW,
        },
    }

    if args.json:
        print(json.dumps(result, indent=2))
    else:
        print(f"H3_VERDICT|{verdict}")
        print(f"  typing class {TYPING_CLASS} p50: "
              f"control w1={ctl['typing_p50_w1']} w40={ctl['typing_p50_w40']} "
              f"growth={ctl['typing_growth_w40_w1']} | "
              f"treatment w1={trt['typing_p50_w1']} w40={trt['typing_p50_w40']} "
              f"growth={trt['typing_growth_w40_w1']}")
        print(f"  undo_len: control first={ctl['undo_len_first']} "
              f"final={ctl['undo_len_final']} | treatment "
              f"first={trt['undo_len_first']} final={trt['undo_len_final']} "
              f"(suppressed={mechanism})")
        print(f"  magnitude >=25% both legs: growth={growth_leg} "
              f"absolute_w40={abs_leg} | pair_valid={not pair_reasons} | "
              f"drift_reproduced={drift_reproduced}")
        print(f"  confounds: gcs_total_ratio={gcs_ratio} "
              f"memlimit_final_ratio={mem_ratio} "
              f"load1_mean ctl={ctl['load1_mean']} trt={trt['load1_mean']} "
              f"duty_pacing_frac ctl={ctl['duty_pacing_limited_frac']} "
              f"trt={trt['duty_pacing_limited_frac']}")
        for r in reasons:
            print(f"  UNRESOLVED: {r}")
        if verdict == "SUPPORTED":
            print("  H3 SUPPORTED under contract section 5. The Treatment")
            print("  arm destroys undo history: attribution manipulation")
            print("  only, NEVER a recommended configuration (section 2).")
    return 1 if verdict == "UNRESOLVED" else 0


if __name__ == "__main__":
    sys.exit(main())
