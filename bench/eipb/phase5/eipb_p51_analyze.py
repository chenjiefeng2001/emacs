#!/usr/bin/env python3
"""EIPB Phase 5 P5-1 analyzer -- same-trace segment matrix.

Reads one or more EIPB5 logs (EIPB5|<build>|<cell>|<metric>|<value>) and
produces the P5-1 tables.  Standard library only, no network, no writes
to the input.

Design rules inherited from PHASE5.md:

  * percentiles are mandatory, composites are banned: every cell reports
    n / p50 / p95 / p99 / max, never a single score;
  * the percentile convention is NEAREST RANK, index
    ceil(p/100 * n) - 1, clamped -- identical to the in-harness
    eipb5--pct, so harness aggregates and analyzer output are directly
    comparable;
  * an N/A segment is reported as a MISSING FIELD with its reason, never
    as a zero and never silently merged;
  * a HIT or a MISS is claimed only from recorded evidence (candidate
    signature / count), never from repetition of the same prefix;
  * this analyzer recomputes every statistic from the per-op rows and
    CROSS-CHECKS the harness's own aggregate rows.  A mismatch is
    reported, not smoothed over.

Usage:
    eipb_p51_analyze.py LOG [LOG ...] [--md OUT.md] [--csv OUT.csv]
"""

from __future__ import annotations

import argparse
import math
import sys
from collections import defaultdict

SEGMENTS = (
    "input_commit_ms",
    "request_emit_ms",
    "backend_turnaround_ms",
    "result_integrate_ms",
    "display_commit_ms",
)
PERCENTILES = (50, 95, 99)


def nearest_rank(values, p):
    """Nearest-rank percentile; matches the harness convention exactly."""
    if not values:
        return None
    ordered = sorted(values)
    n = len(ordered)
    idx = math.ceil((p / 100.0) * n) - 1
    idx = max(0, min(n - 1, idx))
    return ordered[idx]


class Log:
    def __init__(self):
        self.rows = []            # (build, cell, metric, value)
        self.run = []             # runner lines (not EIPB5|...5 arity)
        self.bad = []             # lines that do not parse


def parse(paths):
    log = Log()
    for path in paths:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            for lineno, raw in enumerate(handle, 1):
                line = raw.rstrip("\n")
                if not line:
                    continue
                parts = line.split("|")
                if len(parts) == 5 and parts[0] == "EIPB5":
                    _, build, cell, metric, value = parts
                    log.rows.append((build, cell, metric, value, path, lineno))
                elif line.startswith("EIPB5") or line.startswith("EIPB4"):
                    log.run.append(line)
                else:
                    log.bad.append((path, lineno, line[:120]))
    return log


def is_op(cell):
    return "/op/" in cell


def parent_cell(cell):
    head, _, _ = cell.partition("/op/")
    return head


def pass_label(cell):
    """'W1/typing@t0' -> 't0'; X cells use the same @pass convention."""
    head = parent_cell(cell)
    if "@" in head:
        return head.rsplit("@", 1)[1]
    return "?"


def base_cell(cell):
    head = parent_cell(cell)
    if "@" in head:
        return head.rsplit("@", 1)[0]
    return head


def as_float(value):
    try:
        return float(value)
    except (TypeError, ValueError):
        return None


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("logs", nargs="+")
    parser.add_argument("--md", help="write a markdown report here")
    parser.add_argument("--csv", help="write the long-form cell table here")
    args = parser.parse_args(argv)

    log = parse(args.logs)
    builds = sorted({r[0] for r in log.rows})

    # ---- per-op segment samples -------------------------------------
    samples = defaultdict(list)          # (build, cell, segment) -> [ms]
    na_rows = defaultdict(int)           # (build, cell, segment, reason)
    declared = defaultdict(dict)         # (build, cell) -> metric -> value
    evidence = defaultdict(dict)         # (build, op-cell) -> metric -> value
    for build, cell, metric, value, _p, _l in log.rows:
        if is_op(cell):
            num = as_float(value)
            if num is not None and metric in SEGMENTS:
                samples[(build, parent_cell(cell), metric)].append(num)
            elif value == "N/A":
                reason = "UNSPECIFIED"
                evidence[(build, cell)][metric + "_reason_pending"] = reason
            else:
                evidence[(build, cell)][metric] = value
        else:
            declared[(build, cell)][metric] = value

    # second pass for reasons (kept separate so the first stays simple)
    for build, cell, metric, value, _p, _l in log.rows:
        if is_op(cell) and metric.endswith("_reason"):
            na_rows[(build, parent_cell(cell), metric[: -len("_reason")], value)] += 1

    out = []
    w = out.append

    w("# EIPB P5-1 segment matrix (analyzer output)")
    w("")
    w(f"logs analyzed: {', '.join(args.logs)}")
    w(f"rows: {len(log.rows)}   unparsed lines: {len(log.bad)}")
    w(f"builds: {', '.join(builds)}")
    w("")
    w("Percentiles are nearest rank (index ceil(p/100*n)-1), identical to the")
    w("in-harness convention.  A segment shown as N/A is a MISSING FIELD with a")
    w("reason, never a zero.")
    w("")

    # ---- runner / rig state -----------------------------------------
    w("## 1. Rig state and run order")
    w("")
    for line in log.run:
        if any(tag in line for tag in
               ("EIPB5_RUN_", "EIPB5_ORDER", "block|", "teardown|status")):
            w(f"- `{line}`")
    w("")
    for (build, cell), metrics in sorted(declared.items()):
        if not cell.startswith("meta"):
            continue
        w(f"- **{build}** `{cell}`: " +
          ", ".join(f"{k}={v}" for k, v in sorted(metrics.items())))
    w("")

    # ---- per-cell segment table --------------------------------------
    w("## 2. Per-cell segment distributions")
    w("")
    w("| build | cell | pass | segment | n | p50 | p95 | p99 | max |")
    w("|---|---|---|---|---:|---:|---:|---:|---:|")
    rows_for_csv = []
    for (build, cell, segment), values in sorted(samples.items()):
        n = len(values)
        p50 = nearest_rank(values, 50)
        p95 = nearest_rank(values, 95)
        p99 = nearest_rank(values, 99)
        vmax = max(values)
        w(f"| {build} | `{cell}` | {pass_label(cell)} | {segment} | {n} | "
          f"{p50:.4f} | {p95:.4f} | {p99:.4f} | {vmax:.4f} |")
        rows_for_csv.append((build, cell, pass_label(cell), segment, n,
                             p50, p95, p99, vmax))
    w("")

    # ---- missing-field ledger ----------------------------------------
    w("## 3. Missing-field ledger (N/A with reason)")
    w("")
    if not na_rows:
        w("No N/A segment rows found.")
    else:
        w("| build | cell | segment | reason | ops |")
        w("|---|---|---|---|---:|")
        for (build, cell, segment, reason), count in sorted(na_rows.items()):
            w(f"| {build} | `{cell}` | {segment} | `{reason}` | {count} |")
    w("")

    # ---- 3b. valid-sample counts and missing rate per segment --------
    # H1 requires, per build and age point, the number of VALID samples
    # per segment and the missing rate.  A segment is "missing" for an
    # op when that op emitted N/A for it with a reason.
    w("## 3b. Valid samples and missing rate per segment")
    w("")
    w("missing rate = N/A rows for that segment / ops in that cell.")
    w("A cell with a 100% missing rate is NOT a zero and must never be")
    w("read as one; it is an unobserved boundary.")
    w("")
    w("| build | cell | segment | ops | valid | missing | missing rate |")
    w("|---|---|---|---:|---:|---:|---:|")
    for (build, cell), metrics in sorted(declared.items()):
        ops_declared = as_float(metrics.get("ops"))
        segments = sorted(
            {s for (b, c, s) in samples if b == build and c == cell}
            | {s for (b, c, s, _r) in na_rows if b == build and c == cell})
        for segment in segments:
            valid = len(samples.get((build, cell, segment), []))
            missing = sum(count for (b, c, s, _r), count in na_rows.items()
                          if b == build and c == cell and s == segment)
            denom = int(ops_declared) if ops_declared else (valid + missing)
            rate = f"{(100.0 * missing / denom):.1f}%" if denom else "n/a"
            w(f"| {build} | `{cell}` | {segment} | {denom} | {valid} | "
              f"{missing} | {rate} |")
    w("")

    # ---- harness vs analyzer cross-check ------------------------------
    w("## 4. Integrity: harness aggregate vs analyzer recomputation")
    w("")
    mismatches = []
    checked = 0
    for (build, cell), metrics in declared.items():
        for key, value in metrics.items():
            if not key.endswith(("_p50", "_p95", "_p99", "_max")):
                continue
            segment = key.rsplit("_p", 1)[0] if key.endswith(("_p50", "_p95", "_p99")) \
                else key[: -len("_max")]
            pct = {"_p50": 50, "_p95": 95, "_p99": 99, "_max": None}[key[-4:]]
            values = samples.get((build, cell, segment))
            if not values:
                continue
            mine = max(values) if pct is None else nearest_rank(values, pct)
            theirs = as_float(value)
            if theirs is None or mine is None:
                continue
            checked += 1
            if abs(mine - theirs) > 1e-6:
                mismatches.append((build, cell, key, theirs, mine))
    if checked == 0:
        w("No aggregate rows to cross-check (scaled or per-op-only log).")
    elif mismatches:
        w(f"{len(mismatches)} MISMATCHES out of {checked} checked aggregates:")
        w("")
        w("| build | cell | metric | harness | analyzer |")
        w("|---|---|---|---:|---:|")
        for build, cell, key, theirs, mine in mismatches[:40]:
            w(f"| {build} | `{cell}` | {key} | {theirs:.4f} | {mine:.4f} |")
    else:
        w(f"OK: {checked} aggregate rows recomputed from the per-op rows, "
          f"all within 1e-6.")
    w("")

    # ---- completion evidence / HIT-MISS licensing ---------------------
    w("## 5. Completion evidence (HIT/MISS licensing)")
    w("")
    per_build_cells = defaultdict(lambda: defaultdict(list))
    for (build, opcell), metrics in evidence.items():
        if "cand_sig" in metrics or "n_cand" in metrics:
            cell = parent_cell(opcell)
            per_build_cells[build][cell].append(metrics)
    if not per_build_cells:
        w("No completion evidence rows found.")
        w("")
    for build in builds:
        for cell, ops in sorted(per_build_cells.get(build, {}).items()):
            sigs = {m.get("cand_sig") for m in ops}
            counts = sorted({m.get("n_cand") for m in ops if "n_cand" in m})
            reasons = sorted({m.get("n_cand_reason") for m in ops
                              if m.get("n_cand_reason")})
            integrations = sorted({m.get("integration") for m in ops})
            all_zero = counts == ["0"]
            if all_zero:
                verdict = "NO-SET"
            elif len(sigs) == 1:
                verdict = "SAME-SET-EVERY-OP"
            else:
                verdict = "SET-CHANGES-ACROSS-OPS"
            w(f"- **{build}** `{cell}`: ops={len(ops)} "
              f"distinct_cand_sig={len(sigs)} n_cand={counts} "
              f"integration={integrations} reason={reasons or 'none'} "
              f"-> **{verdict}**")
    w("")
    w("HIT/MISS verdict rules applied:")
    w("")
    w("- HIT requires every op but the first to offer the SAME candidate set")
    w("  (identical cand_sig) with a non-empty candidate count.")
    w("- MISS requires a candidate set that differs from the HIT cell's, with")
    w("  a non-empty candidate count.")
    w("- If the candidate count is 0 with reason NO_CANDIDATE_SET_OFFERED, the")
    w("  cell is reported NO-SET and NO HIT/MISS CLAIM IS LICENSED, regardless")
    w("  of how the prefixes differ.  NO-SET is a MISSING FIELD, not a result.")
    w("")

    # ---- age pair (W6) -------------------------------------------------
    w("## 6. Session-age pair (contract row W6)")
    w("")
    t0 = {}
    aged = {}
    for (build, cell, segment), values in samples.items():
        if pass_label(cell) == "t0":
            t0[(build, base_cell(cell), segment)] = values
        else:
            aged[(build, base_cell(cell), segment)] = (pass_label(cell), values)
    if not aged:
        w("No age pair in this log (suite mode).  Row W6 requires")
        w("`eipb_p5_run.sh <blocks> agepair <age>`.")
    else:
        w("| build | cell | segment | p50 t0 | p50 aged | ratio | p99 t0 | p99 aged | ratio |")
        w("|---|---|---|---:|---:|---:|---:|---:|---:|")
        for key, (label, values) in sorted(aged.items()):
            build, cell, segment = key
            base = t0.get(key)
            if not base:
                continue
            b50 = nearest_rank(base, 50)
            a50 = nearest_rank(values, 50)
            b99 = nearest_rank(base, 99)
            a99 = nearest_rank(values, 99)
            r50 = a50 / b50 if b50 else float("nan")
            r99 = a99 / b99 if b99 else float("nan")
            w(f"| {build} | `{cell}` | {segment} | {b50:.4f} | {a50:.4f} | "
              f"{r50:.3f} | {b99:.4f} | {a99:.4f} | {r99:.3f} |")
    w("")

    text = "\n".join(out)
    # no trailing blank line: the emacs pre-commit hook rejects one, and
    # the generated file must stay regenerable byte-for-byte
    while text.endswith("\n") or text.endswith(" "):
        text = text[:-1]
    text += "\n"
    sys.stdout.write(text)
    if args.md:
        with open(args.md, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(text)
    if args.csv:
        import csv
        with open(args.csv, "w", encoding="utf-8", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(["build", "cell", "pass", "segment", "n",
                             "p50", "p95", "p99", "max"])
            writer.writerows(rows_for_csv)

    if log.bad:
        sys.stderr.write(
            f"note: {len(log.bad)} unparsed lines (first: {log.bad[0]})\n")
    return 1 if mismatches else 0


if __name__ == "__main__":
    sys.exit(main())