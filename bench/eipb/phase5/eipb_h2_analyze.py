#!/usr/bin/env python3
"""EIPB H2 buffer-position sweep analyzer.

Answers one question: does insert-typing latency depend on where the
point sits in the buffer, and if so, repeatably and by how much?

Reads an EIPB5 H2 log (EIPB5|<build>|<cell>|<metric>|<value>) and emits:

  1. integrity -- per-op rows vs aggregated n per block, consistency
     verdicts, the realized (randomized) position order per session,
     and the fixture invariance check (buffer size and point offsets);
  2. per-position distributions pooled over sessions, per build;
  3. the same per SESSION, so repeatability is visible rather than
     averaged away;
  4. the within-session repeatability test: position ranking per session
     plus a NOISE FLOOR taken from round-to-round spread of the SAME
     position inside one session;
  5. pacing/load status per condition, so an apparent position effect
     cannot be a pacing artefact;
  6. the effect size next to the T4 drift magnitude, i.e. can position
     explain the observed 2 h drift at all.

Standard library only.  Never writes to the input.
"""

from __future__ import annotations

import argparse
import math
import sys
from collections import defaultdict


def pct(values, p):
    if not values:
        return None
    ordered = sorted(values)
    n = len(ordered)
    idx = math.ceil((p / 100.0) * n) - 1
    return ordered[max(0, min(n - 1, idx))]


def median(values):
    return pct(values, 50)


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("log")
    parser.add_argument("--md")
    parser.add_argument("--drift-ratio", type=float, default=None,
                        help="T4 w1->w40 typing median ratio to compare against")
    args = parser.parse_args(argv)

    rows = []
    stray = []
    with open(args.log, encoding="utf-8", errors="replace") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.rstrip("\n")
            if not line:
                continue
            parts = line.split("|")
            if len(parts) == 5 and parts[0] == "EIPB5":
                rows.append(tuple(parts[1:]))
            else:
                stray.append((lineno, line))

    builds = sorted({r[0] for r in rows})

    # ---- parse -------------------------------------------------------
    # per-op samples keyed by (build, session, round, pos)
    ops = defaultdict(list)
    # block aggregates and metadata
    block = defaultdict(dict)       # (build, cell) -> dict of metrics
    orders = {}                     # (build, session) -> realized order
    session_meta = defaultdict(dict)
    frac_of = {}                    # (build, cell) -> fraction
    status = defaultdict(list)

    for build, cell, metric, value in rows:
        if "/op/" in cell:
            head = cell.split("/op/")[0]
            try:
                ops[(build, head)].append(float(value))
            except ValueError:
                pass
            continue
        if metric == "consistency":
            block[(build, cell)]["consistency"] = value
            continue
        if metric == "duty":
            block[(build, cell)]["duty"] = value
            continue
        if metric == "order_realized":
            orders[(build, cell)] = value
            continue
        if cell == "session":
            if metric == "status":
                status[build].append(value)
            continue
        if cell == "meta":
            session_meta[build][metric] = value
            continue
        if cell.startswith("s") and "/order" in cell:
            orders[(build, cell)] = value
            continue
        if cell.startswith("r") and "/order" in cell:
            orders[(build, cell)] = value
            continue
        try:
            block[(build, cell)][metric] = float(value)
        except ValueError:
            block[(build, cell)][metric] = value

    for build, cell, metric, value in rows:
        if cell == "session" and metric == "status":
            status[build].append(value)

    def parse_cell(cell):
        # s<session>/r<round>/pos<PP>
        try:
            sess = cell.split("/")[0][1:]
            rnd = cell.split("/")[1][1:]
            pos = cell.split("/")[2][3:]
            return sess, rnd, pos
        except (IndexError, ValueError):
            return None, None, None

    out = []
    w = out.append

    w("# H2 buffer-position sweep -- analyzer output")
    w("")
    w(f"log: {args.log}")
    w(f"rows: {len(rows)}  unparsed: {len(stray)}  builds: {', '.join(builds)}")
    w("")
    w("Every number is recomputed from the per-op rows; the harness' own")
    w("block aggregates are cross-checked in section 1.")
    w("")

    # ---- 1. integrity ------------------------------------------------
    w("## 1. Integrity")
    w("")
    w("| build | blocks | per-op rows | consistency | session status |")
    w("|---|---:|---:|---|---|")
    for build in builds:
        keys = [k for k in block if k[0] == build]
        n_ops = sum(len(ops[(build, k[1])]) for k in keys)
        cons = {block[k].get("consistency") for k in keys}
        stat = ", ".join(sorted(set(status.get(build, [])))) or "-"
        w(f"| {build} | {len(keys)} | {n_ops} | "
          f"{'/'.join(sorted(x for x in cons if x))} | {stat} |")
    w("")

    # cross-check per-op counts against block n
    mismatches = []
    for (build, cell), metrics in sorted(block.items()):
        declared = metrics.get("n", metrics.get("ops"))
        actual = len(ops.get((build, cell), []))
        if declared is None:
            continue
        if abs(float(declared) - actual) > 0.5:
            mismatches.append((build, cell, float(declared), actual))
    if mismatches:
        w(f"**{len(mismatches)} block(s) where the block `n` disagrees with the")
        w("per-op row count:**")
        w("")
        w("| build | block | declared n | per-op rows |")
        w("|---|---|---:|---:|")
        for build, cell, declared, actual in mismatches[:20]:
            w(f"| {build} | `{cell}` | {declared:.0f} | {actual} |")
    else:
        total = sum(len(v) for v in ops.values())
        w(f"OK: every block's declared `n` equals its per-op row count "
          f"({total} rows total).")
    w("")

    # fixture invariance: buffer size and point offsets
    w("### Fixture invariance (contents and size held constant)")
    w("")
    w("| build | buffer sizes seen | distinct | point_offset/frac check |")
    w("|---|---|---:|---|")
    for build in builds:
        sizes = {block[(b, c)].get("buffer_size")
                 for (b, c) in block if b == build
                 and block[(b, c)].get("buffer_size") is not None}
        bad = []
        for (b, c), metrics in block.items():
            if b != build:
                continue
            frac = metrics.get("frac")
            off = metrics.get("point_offset")
            size = metrics.get("buffer_size")
            if frac is None or off is None or not size:
                continue
            expect = frac * size
            if abs(expect - off) > size * 0.01:
                bad.append((c, frac, off, expect))
        chk = "OK" if not bad else f"{len(bad)} MISMATCH"
        w(f"| {build} | {', '.join(str(int(s)) for s in sorted(sizes))} | "
          f"{len(sizes)} | {chk} |")
    w("")

    # realized randomized order
    w("### Randomized order actually executed")
    w("")
    w("| build | realized order |")
    w("|---|---|")
    for (build, cell), value in sorted(orders.items()):
        # meta/order_realized carries the whole session; rN/order one round
        if cell == "meta" or cell.endswith("/order"):
            w(f"| {build} | `{value}` |")
    w("")

    # ---- 2. per-position distributions, pooled per build --------------
    # `n` is the soak-harness spelling of the op count; the H2 harness
    # emits it as `ops`.  Accept either so the analyzer works against
    # both without a harness change.
    w("## 2. Per-position latency distribution, POOLED over all sessions")
    w("")
    w("Pooling is per (build, position) across every session and round, so")
    w("n here is 4 sessions x 2 rounds x 50 ops = 400 samples per cell.")
    w("")
    w("| build | position | frac | n | p50 | p95 | p99 | max |")
    w("|---|---:|---:|---:|---:|---:|---:|---:|")
    pooled = defaultdict(list)
    frac_seen = {}
    for (build, cell), metrics in sorted(block.items()):
        samples = ops.get((build, cell), [])
        if not samples:
            continue
        sess, rnd, pos = parse_cell(cell)
        pooled[(build, pos)].extend(samples)
        frac_seen[(build, pos)] = metrics.get("frac")
    for (build, pos) in sorted(pooled):
        samples = pooled[(build, pos)]
        frac = frac_seen.get((build, pos), float("nan"))
        w(f"| {build} | {pos} | {frac:.2f} | {len(samples)} | "
          f"{pct(samples,50):.4f} | {pct(samples,95):.4f} | "
          f"{pct(samples,99):.4f} | {max(samples):.4f} |")
    w("")

    # ---- 3. per-session results ---------------------------------------
    w("## 3. Per-session results (repeatability is the point)")
    w("")
    w("Aggregated over the session's rounds: n = 2 rounds x 50 ops = 100.")
    w("")
    w("| build | session | position | frac | n | p50 | p95 | p99 | max |")
    w("|---|---:|---:|---:|---:|---:|---:|---:|---:|")
    per_session = defaultdict(lambda: defaultdict(list))
    frac_by = {}
    for (build, cell), metrics in sorted(block.items()):
        samples = ops.get((build, cell), [])
        sess, rnd, pos = parse_cell(cell)
        if not samples:
            continue
        per_session[(build, sess)][pos].extend(samples)
        frac_by[(build, sess, pos)] = metrics.get("frac")
    for (build, sess), bypos in sorted(per_session.items()):
        for pos in sorted(bypos):
            samples = bypos[pos]
            w(f"| {build} | {sess} | {pos} | "
              f"{frac_by.get((build, sess, pos), 0):.2f} | {len(samples)} | "
              f"{pct(samples,50):.4f} | {pct(samples,95):.4f} | "
              f"{pct(samples,99):.4f} | {max(samples):.4f} |")
    w("")

    # ---- 4. the repeatability test ------------------------------------
    w("## 4. Repeatability test and noise floor")
    w("")
    w("For each session: the ratio of the slowest to the fastest position")
    w("median.  The NOISE FLOOR is the largest round-to-round difference")
    w("for the SAME position inside that session -- same position, later")
    w("in the session -- so it measures how much a position's number can")
    w("move for reasons that have nothing to do with position.")
    w("")
    w("| build | session | ratio slow/fast (p50) | noise floor (max same-position round delta) | effect > noise? |")
    w("|---|---:|---:|---:|---|")
    verdicts = []
    for (build, sess), bypos in sorted(per_session.items()):
        meds = {pos: pct(v, 50) for pos, v in bypos.items()}
        vals = [m for m in meds.values() if m]
        if not vals:
            continue
        ratio = max(vals) / min(vals) if min(vals) > 0 else float("inf")
        # noise floor from rounds: same pos, different round, same session
        rounds = defaultdict(dict)
        for (b, cell), metrics in block.items():
            if b != build:
                continue
            s, r, pos = parse_cell(cell)
            if s != sess:
                continue
            samples = ops.get((build, cell), [])
            if samples:
                rounds[pos][r] = pct(samples, 50)
        deltas = []
        for pos, byround in rounds.items():
            rs = sorted(byround.items())
            for i in range(len(rs) - 1):
                lo, hi = rs[i][1], rs[i + 1][1]
                if lo > 0:
                    deltas.append(abs(hi - lo) / lo)
        noise = max(deltas) if deltas else float("nan")
        bigger = "yes" if (noise == noise and ratio > noise) else "no"
        w(f"| {build} | {sess} | {ratio:.2f}x | "
          f"{noise * 100:.1f}%" if noise == noise else
          f"| {build} | {sess} | {ratio:.2f}x | n/a | n/a |")
        verdicts.append((build, sess, ratio, noise))
    w("")

    # rank consistency: does the slowest position stay the slowest?
    w("### Rank consistency of position medians across sessions")
    w("")
    w("| build | per-session slowest position | mode | repeat? |")
    w("|---|---|---|---|")
    mode_hits = []
    for build in builds:
        slow = [max(per_session[(build, s)].items(),
                    key=lambda kv: pct(kv[1], 50) or 0)[0]
                for (b, s) in sorted(per_session) if b == build]
        if not slow:
            continue
        counts = defaultdict(int)
        for pos in slow:
            counts[pos] += 1
        mode, hits = max(counts.items(), key=lambda kv: kv[1])
        repeat = "yes" if hits == len(slow) and len(slow) > 1 else \
            f"partial ({hits}/{len(slow)})"
        mode_hits.append((build, mode, hits, len(slow)))
        w(f"| {build} | {', '.join(slow)} | pos{mode} | {repeat} |")
    w("")

    # ---- 5. pacing / load ---------------------------------------------
    w("## 5. Pacing and load status per condition")
    w("")
    w("If pacing differed by position, the latency difference would not be")
    w("a position effect.  Each block records its own achieved busy time.")
    w("")
    w("| build | position | busy_s (median over blocks) | idle_s | duty |")
    w("|---|---:|---:|---:|---|")
    by_pos = defaultdict(lambda: defaultdict(list))
    duty_counts = defaultdict(lambda: defaultdict(lambda: defaultdict(int)))
    for (build, cell), metrics in sorted(block.items()):
        sess, rnd, pos = parse_cell(cell)
        if "busy_s" not in metrics:
            continue
        by_pos[build][pos].append(metrics["busy_s"])
        duty_counts[build][pos][metrics.get("duty", "?")] += 1
    for build in builds:
        for pos in sorted(by_pos[build]):
            busy = by_pos[build][pos]
            duties = dict(duty_counts[build][pos])
            w(f"| {build} | {pos} | {median(busy):.4f} | "
              f"{', '.join(f'{k}={v}' for k, v in sorted(duties.items()))} | "
              f"{'/'.join(sorted(duties))} |")
    w("")

    # ---- 6. can position explain the T4 drift? -------------------------
    w("## 6. Can a position effect explain the observed T4 drift?")
    w("")
    ratios = [(b, s, r) for (b, s, r, _n) in verdicts if r == r]
    if ratios:
        w("| build | sessions | median slow/fast position ratio | max |")
        w("|---|---:|---:|---:|")
        for build in builds:
            rs = [r for b, s, r in ratios if b == build]
            if rs:
                w(f"| {build} | {len(rs)} | {median(rs):.2f}x | "
                  f"{max(rs):.2f}x |")
        w("")
        if args.drift_ratio:
            biggest = max(r for _b, _s, r in ratios)
            w(f"T4 drift ratio to compare against (typing median w1 -> w40): "
              f"**{args.drift_ratio:.1f}x**.")
            w("")
            if biggest < args.drift_ratio:
                w(f"The largest position effect observed ({biggest:.2f}x) is far")
                w(f"smaller than the {args.drift_ratio:.1f}x drift, so position")
                w("CANNOT account for the drift.  H2 is then disconfirmed as an")
                w("explanation, whatever its absolute size.")
            else:
                w("The position effect is of the same order as the drift, so")
                w("H2 would survive as a candidate explanation and would need")
                w("to be carried into the age-pair step.")
    else:
        w("No usable per-session results.")
    w("")

    text = "\n".join(out)
    # no trailing blank line: the emacs pre-commit hook rejects one, and
    # the generated file must stay regenerable byte-for-byte
    while text.endswith("\n") or text.endswith(" "):
        text = text[:-1]
    text += "\n"
    sys.stdout.write(text)
    if args.md:
        with open(args.md, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
    if stray:
        sys.stderr.write(f"note: {len(stray)} unparsed lines\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())