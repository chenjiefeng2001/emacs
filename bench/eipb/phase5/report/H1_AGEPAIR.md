# EIPB H1 -- display-commit attribution, age-pair verdict
# Executed 2026-09-17.  Hypothesis H1 from
# ../phase5/report/DRIFT_PLAN.md section 1.
# Boundary gate: ./H1_BOUNDARY_AUDIT.md (written before the run).
# Harness: ../eipb_p5_core.el sha256 3f286660bd4e191d...
# Analyzer: ../eipb_p51_analyze.py
# Raw: bench/results/eipb_p51_agepair.log
# Tables: bench/results/eipb_p51_agepair_analysis.md
#
# Run: one age-pair per build, 7200 s age, 4 blocks, randomized order
# (B D C A), 30462 s wall, 4/4 blocks clean, 11802 lines each.
# Run git HEAD 50c0ab8423.  Host load at run start 4.25/4.82/2.65.

## 0. Verdict

**H1 is UNRESOLVED.  Neither supported nor disconfirmed.**  The
observation was complete and clean -- every segment H1 needs was
directly timed at both age points in all four builds, 0% missing, and
all 576 harness aggregates reproduced from the per-op rows within 1e-6.
The comparison itself is not valid, for two reasons that are visible in
the data and neither of which is a measurement error:

1. **The age pair does not reproduce the phenomenon.**  T4 aged a
   session with ~2 h of CONTINUOUS workload (~1700 cycles, ~55k ops);
   this run aged it with 2 h of IDLE and 840 ops.  Build B's typing
   median at 2 h here is 7.76 ms (display) against 350 ms in T4 -- a
   45x discrepancy in the opposite direction from what the hypothesis
   needs.  Whatever T4 measured requires accumulated WORK, not elapsed
   time, and an idle-aged session does not produce it.
2. **Host load differs between the two passes of the same block.**
   load1 at t0 vs at age: A 2.16/1.00, B 4.25/13.08, C 0.54/**22.27**,
   D 3.82/1.00 on a 20-core host.  That asymmetry is large enough to
   produce both the apparent 2.63x degradation in C and the apparent
   0.30x IMPROVEMENT in D.

A third candidate explanation, process warm-up asymmetry (t0 is a cold
process, age is warm), was tested and **ruled out**: dropping the first
10 ops of every pass moves no ratio materially (A 1.38 -> 1.47,
B 1.10 -> 1.10, C 2.63 -> 2.58, D 0.30 -> 0.36).

So the run produced a valid measurement of two segments at two age
points, and an INVALID comparison between them.  Per the frozen rule,
that is H1-unresolved, not H1-supported and not H1-disconfirmed.

## 1. What was measured, per the boundary gate

    keypress            NOT OBSERVABLE  (scripted insert; no key event)
    buffer mutation     MEASURED       input_commit_ms
    redisplay/display   MEASURED       display_commit_ms, forced tty repaint
    visible             NOT OBSERVABLE  (no ack after bytes reach the pty)

No segment was substituted by an indirect timer.  Per H1 report rules:
keypress-to-visible is NOT REPORTED because neither endpoint is
observable; display-commit is reported with the declared meaning
DISPLAY_COMMIT_TTY_FORCED_REDRAW (repaint work + terminal write; no
compositor, no perception claim).

Missing rate, both observed segments, both age points, all four builds:
**0.0%** (120 valid of 120 ops).  The three non-dispatch segments are
100% N/A with reason LOCAL_EDIT_NO_DISPATCH, which is a declared
property of a local edit, not a loss.

Pacing status: DECLARED CONSTANT -- the P5-1 suite is free-running with
no pacing floor and no sit-for between cells, so both passes of a
block ran under the same condition by construction.  Achieved
throughput is visible as per-pass wall time and op count.

Session context per build (age point = 7200 s):

| build | session age at age-pass | ops whole session | W5 buffer bytes | pacing |
|---|---:|---:|---:|---|
| A | 7391.7 s | 840 | 1048581 | free-running |
| B | 7398.9 s | 840 | 1048581 | free-running |
| C | 7264.0 s | 840 | 1048581 | free-running |
| D | 7537.9 s | 840 | 1048581 | free-running |

## 2. W1 typing, per build, per age point -- no cross-build ranking

Distribution tables are given per build; the builds are forks of one
editor and are NOT ranked against each other here (H5 still gates that).

### Build A

| age point | segment | n | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|
| t0 | input-commit | 120 | 1.6747 | 18.7249 | 30.5080 | 37.3945 |
| age7200 | input-commit | 120 | 1.7891 | 29.3870 | 36.0126 | 40.0906 |
| t0 | display-commit | 120 | 6.5465 | 35.9478 | 48.7988 | 49.8383 |
| age7200 | display-commit | 120 | 8.5938 | 52.5451 | 58.4929 | 59.0270 |

age/t0: input 1.068, display 1.313 (p50); input 1.180, display 1.199 (p99).

### Build B

| age point | segment | n | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|
| t0 | input-commit | 120 | 1.7238 | 26.2394 | 36.8702 | 37.1790 |
| age7200 | input-commit | 120 | 1.8277 | 29.8758 | 44.0860 | 51.8670 |
| t0 | display-commit | 120 | 7.0500 | 40.9901 | 51.6989 | 53.2918 |
| age7200 | display-commit | 120 | 7.7620 | 42.0094 | 56.4351 | 58.7437 |

age/t0: input 1.060, display 1.101 (p50); input 1.196, display 1.092 (p99).

### Build C

| age point | segment | n | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|
| t0 | input-commit | 120 | 0.7710 | 10.4175 | 10.9577 | 11.0853 |
| age7200 | input-commit | 120 | 1.8623 | 27.2977 | 38.1982 | 53.6625 |
| t0 | display-commit | 120 | 2.9438 | 13.0479 | 13.9952 | 15.6536 |
| age7200 | display-commit | 120 | 7.6363 | 57.5964 | 67.5521 | 72.4063 |

age/t0: input 2.415, display 2.594 (p50).  NOTE: this is the pass that
ran at host load1 = 22.27; the ratio is not attributable to session age.

### Build D

| age point | segment | n | p50 | p95 | p99 | max |
|---|---|---:|---:|---:|---:|---:|
| t0 | input-commit | 120 | 1.9155 | 38.2817 | 52.0012 | 54.5247 |
| age7200 | input-commit | 120 | 0.9508 | 12.6271 | 16.3150 | 19.3253 |
| t0 | display-commit | 120 | 13.1855 | 67.9655 | 79.4618 | 82.5934 |
| age7200 | display-commit | 120 | 3.9418 | 19.8703 | 23.9038 | 41.3570 |

age/t0: input 0.496, display 0.299 (p50) -- an apparent 3x IMPROVEMENT
with age.  D's t0 pass ran at load1 = 3.82 against 1.00 at age, and
its t0 per-op series is uniformly ~2x its age series from the very
first op (15.46, 6.23, 15.88, 15.44 vs 2.86, 2.89, 3.03).  A regression
with session age does not look like this; a slower t0 pass does.

## 3. The decisive negative: idle is not enough

T4 (bench/results/eipb_t42.log), typing median at the end of 2 h of
continuous work, versus this run at 2 h of idle, same four builds:

| build | T4 w40 type-c p50 (ms) | this run age7200 W1 display p50 (ms) | ratio |
|---|---:|---:|---:|
| A | 74.2 | 8.59 | 0.12 |
| B | 350.7 | 7.76 | 0.02 |
| C | 303.6 | 7.64 | 0.03 |
| D | 72.0 | 3.94 | 0.05 |

(The two numbers are not the same metric -- T4 type-c p50 is a mixed
per-op median over the soak, this is the forced-repaint p50 of a 120-op
burst -- so the ratio column is indicative only, not a like-for-like
comparison.  The ORDER OF MAGNITUDE gap is the point.)

An idle-aged 2 h session shows at most a ~1.1-2.6x segment shift,
while a work-aged 2 h session shows a 19-92x typing shift.  The drift
therefore requires accumulated work.  That is a real, reproducible
finding from this run, and it REDIRECTS the search: H3 (undo-list
growth) and H4 (growing cache) are both accumulators of WORK, not of
TIME, so both are more consistent with the evidence than H1 was.
H1 is not refuted -- it was not testable in an idle-aged session.

## 4. Integrity

| check | result |
|---|---|
| blocks | 4/4 clean, 11802 lines each |
| per-op rows vs declared counts | equal in every cell |
| harness aggregate vs analyzer recomputation | 576/576 within 1e-6 |
| missing rate, input_commit and display_commit | 0.0% at both age points, all builds |
| harness sha256 in log | 3f286660... matches the committed harness |
| git HEAD at run | 50c0ab8423 |

## 5. What is NOT concluded

- NOT concluded that display-commit is or is not the drift carrier.  H1
  is unresolved, and the rule that would let H1 support a conclusion
  (growth concentrated in the display segment AND reproduced across
  repeated observations) is not met: only one age-pair per build, and
  the host-load asymmetry makes even that one uninterpretable.
- NOT concluded anything about the Emacs redisplay algorithm, the
  window system, or a GPU compositor.  The display segment measured
  here is a forced tty repaint and carries none of those meanings.
- NOT concluded any build ranking: H5 is unsatisfied, and this run shows
  concretely why it matters (load1 ranged 0.54-22.27 across passes).

## 6. Next step, under the frozen rule

The rule says: if H1 does not explain the drift (or is unresolved),
choose H3 or H4 by the predeclared plan.  The plan's order is H3 then
H4, and section 3 above independently favours both over H1.

Proposed H3 (cheapest next, and now better motivated than when the plan
was written): a 2-arm manipulation in the SOAK harness, which is the
only harness that reproduces the T4 condition --
  arm 1: control, unchanged soak cycle;
  arm 2: `(setq buffer-undo-list nil)` between cycles (session-level
  manipulation in the T2-Q2 NOGC/NATURAL precedent, declared as such).
Prediction: if undo-list length drives the drift, arm 2's typing median
curve is markedly flatter.  Disproof: arm 2 tracks arm 1.
Cost: 2 h per arm per build; one build first.

Preconditions before any H3 arm runs, all harness-side and cheap:
  - host-load logging per window is already added (G-d), but the
    runner must also refuse or flag a pass whose load1 differs from its
    paired pass by more than a stated factor;
  - the soak harness must emit the undo-list length per window, so the
    arm's mechanism is observed, not just its outcome.

No two-hour soak beyond those arms, no R3, no ENCA/runtime change.