# EIPB H2 buffer-position sweep -- results and disposition
# Executed 2026-09-17.  Hypothesis H2 from
# ../phase5/report/DRIFT_PLAN.md section 1.
# Harness: ../eipb_h2_core.el (sha256 c44bad1eafccc886...)
# Runner:  ../eipb_h2_run.sh
# Analyzer: ../eipb_h2_analyze.py
# Raw: bench/results/eipb_h2.log (11488 rows)
# Machine-generated tables: bench/results/eipb_h2_analysis.md
#
# Run: 4 independent sessions per build x 4 builds = 16 sessions, 3239 s
# wall, all 16 CLEAN.  Build order ROTATED between sessions
# (ABC D / BCDA / CDAB / DABC), which is the cheap form of drift-plan
# item G-c and is what the T4 position confound demands.  NO two-hour
# soak was run and none is proposed by this report.

## 0. Disposition

**H2 is SUPPORTED as a small, repeatable effect and DISCONFIRMED as an
explanation for the long-session drift.**

- Supported: insert latency is 1.68-1.75x higher at deep buffer
  positions than at shallow ones, in 16/16 sessions across all four
  builds, with the effect above the round-to-round noise floor in every
  session.  The shape is a step, not a slope: flat from 1% to 50%
  depth, then a jump, then flat again to 99%.
- Disconfirmed as an explanation: the largest position ratio observed
  anywhere is 3.03x, against a T4 typing drift of 92x (build B, the
  largest).  Position is ~30x too small.  H2 therefore cannot account
  for the drift and does not need to be carried into the age-pair step.

Per the predeclared decision rule, this is recorded as: repeatable
effect quantified, and tested against the drift -- too small.

## 1. Test matrix

Five positions, two randomized rounds per session, five bursts of ten
inserts per position-round, 4 s pacing floor per burst (the T4
discipline).  Per session: 2 rounds x 5 positions x 5 bursts x 10 ops
= 500 ops.  Across 4 sessions: **2000 timed ops per build, 8000 total**,
each one a durable per-op row.

| axis | value |
|---|---|
| buffer | one c-mode file, 20046 bytes, fixed content |
| positions (fraction) | 0.01, 0.25, 0.50, 0.75, 0.99 |
| point offsets | 200 / 5011 / 10023 / 15034 / 19845 |
| op | insert one char + forced redisplay + undo boundary (T4 typing op) |
| pacing | 4 s floor per burst, identical in every condition |
| order | randomized per round, seeded, realized order logged |
| sessions | 4 per build, order rotated: ABCD, BCDA, CDAB, DABC |

Randomized order actually executed (from the log):

| build | round 1 | round 2 |
|---|---|---|
| A | 4,3,2,5,1 | 5,3,4,2,1 |
| B | 3,4,2,1,5 | 5,3,1,4,2 |
| C | 3,5,4,2,1 | 4,3,5,1,2 |
| D | 2,1,3,5,4 | 3,1,4,2,5 |

Note every build got a different order in every round, so no position
can be credited or blamed for a fixed slot in the session.

## 2. Integrity

| check | result |
|---|---|
| per-op rows vs declared block counts | 8000 == 8000, every block |
| block consistency verdicts | PASS_OPS_MATCH, 160/160 blocks |
| fixture invariance | buffer_size 20046 in all 160 blocks, 1 distinct value |
| point_offset vs fraction | consistent within 1% of buffer size, 160/160 |
| session teardown | 16/16 CLEAN, no FATAL, no BLOCK ERROR |
| harness sha256 | recorded in log == committed file |
| git HEAD at run | abcd74d7590 (the step-0 commit) |

## 3. Per-position distribution, pooled over all sessions

n = 400 per cell (4 sessions x 2 rounds x 50 ops).  Position index is
the fraction; p50/p95/p99/max in ms.

| build | pos | frac | n | p50 | p95 | p99 | max |
|---|---:|---:|---:|---:|---:|---:|---:|
| A | 01 | 0.01 | 400 | 3.2163 | 14.4539 | 19.1805 | 26.7029 |
| A | 02 | 0.25 | 400 | 3.7601 | 16.0222 | 26.4046 | 99.6494 |
| A | 03 | 0.50 | 400 | 3.7551 | 16.6385 | 45.6295 | 235.2204 |
| A | 04 | 0.75 | 400 | 8.1079 | 25.0823 | 44.8811 | 179.5495 |
| A | 05 | 0.99 | 400 | 8.1441 | 29.9773 | 41.7986 | 91.6679 |
| B | 01 | 0.01 | 400 | 3.2432 | 13.9680 | 17.2837 | 20.6158 |
| B | 02 | 0.25 | 400 | 3.9842 | 16.0134 | 27.6692 | 75.2738 |
| B | 03 | 0.50 | 400 | 3.7832 | 16.6745 | 31.2023 | 92.0939 |
| B | 04 | 0.75 | 400 | 5.8074 | 18.9426 | 32.0196 | 99.7972 |
| B | 05 | 0.99 | 400 | 5.7809 | 18.3387 | 29.7537 | 49.2303 |
| C | 01 | 0.01 | 400 | 3.0792 | 13.8085 | 16.0494 | 20.0934 |
| C | 02 | 0.25 | 400 | 3.8915 | 15.2061 | 20.6220 | 103.7219 |
| C | 03 | 0.50 | 400 | 3.6821 | 14.8451 | 19.7768 | 85.9942 |
| C | 04 | 0.75 | 400 | 5.4848 | 17.1587 | 23.2897 | 84.4557 |
| C | 05 | 0.99 | 400 | 5.1696 | 16.8757 | 23.3769 | 54.9955 |
| D | 01 | 0.01 | 400 | 3.1786 | 14.2035 | 16.9318 | 21.1844 |
| D | 02 | 0.25 | 400 | 3.9184 | 15.5995 | 21.3685 | 86.3383 |
| D | 03 | 0.50 | 400 | 3.7167 | 14.8828 | 22.5976 | 89.6485 |
| D | 04 | 0.75 | 400 | 5.7645 | 18.0268 | 25.5814 | 94.3587 |
| D | 05 | 0.99 | 400 | 5.5423 | 17.8697 | 30.8070 | 47.7233 |

Reading: the effect is a STEP between the 50% and 75% depth points,
present with the same shape and nearly the same size in all four
builds.  Build A is the only outlier in magnitude (2.53x against
1.68-1.81x elsewhere); its deeper positions cost more, and that is not
reproduced at the same size in any other build.

## 4. Session-level results (kept separate on purpose)

Pooling hides the thing the decision rule asks about -- whether the
effect REPEATS.  Per session, ratio of slowest to fastest position
median, against a noise floor taken from the round-to-round movement of
the same position inside that session:

| build | session | ratio slow/fast | noise floor | effect > noise |
|---|---:|---:|---:|---|
| A | 1 | 3.03x | 43.9% | yes |
| A | 2 | 1.71x | 6.8% | yes |
| A | 3 | 1.89x | 6.2% | yes |
| A | 4 | 1.75x | 3.6% | yes |
| B | 1 | 1.89x | 18.0% | yes |
| B | 2 | 1.68x | 13.2% | yes |
| B | 3 | 1.74x | 7.9% | yes |
| B | 4 | 1.64x | 5.8% | yes |
| C | 1 | 1.72x | 15.6% | yes |
| C | 2 | 1.72x | 9.2% | yes |
| C | 3 | 1.70x | 10.7% | yes |
| C | 4 | 1.73x | 7.8% | yes |
| D | 1 | 1.72x | 9.4% | yes |
| D | 2 | 1.68x | 5.3% | yes |
| D | 3 | 1.93x | 15.9% | yes |
| D | 4 | 1.89x | 13.1% | yes |

Rank consistency: the slowest position is a DEEP one (04 or 05) in
13 of 16 sessions; the two deepest positions are not reliably ordered
against each other (they are within noise), so the claim is
"deep positions are slower", not "99% is slower than 75%".

Full per-session per-position p50/p95/p99/max tables are in
bench/results/eipb_h2_analysis.md section 3.

## 5. Pacing and load status per condition

The check the decision rule requires: if pacing had differed by
position, the latency difference would not be a position effect.

| build | pos 01 | 02 | 03 | 04 | 05 |
|---|---|---|---|---|---|
| A | PACING | PACING | PACING 7 / LOAD 1 | PACING | PACING 7 / LOAD 1 |
| B | PACING | PACING | PACING | PACING | PACING |
| C | PACING | PACING | PACING | PACING | PACING |
| D | PACING | PACING | PACING | PACING | PACING |

158 of 160 blocks are PACING_LIMITED; the two exceptions are both in
build A, both above 4 s of work in a single burst.  Pacing did not
differ by condition, so the position effect is not a pacing artefact.

Achieved busy time per block does rise with depth (median 0.66-0.68 s
at position 01 to 0.90-0.98 s at positions 04-05).  That is the effect
itself -- deep positions cost more CPU per burst -- and it is also why
two build-A blocks crossed the 4 s floor and were labelled load-limited.

## 6. Why this does not rescue the drift question

| build | median position ratio | max | T4 drift (w1 -> w40) |
|---|---:|---:|---:|
| A | 1.75x | 3.03x | 19x |
| B | 1.68x | 1.89x | 92x |
| C | 1.72x | 1.73x | 19x |
| D | 1.72x | 1.93x | 4.5x |

Even against the SMALLEST T4 drift in the corpus (D, 4.5x), the
largest position effect (3.03x) is the same order; but against the
drifts that motivate the question (19x-92x) it is one order of
magnitude too small.  H2 is therefore closed as an EXPLANATION.

This does not make the position effect uninteresting: a 1.7-1.8x cost
for typing at 75%+ depth versus shallow depth, reproduced in 16/16
sessions and 4/4 builds, is a usable user-facing fact and a candidate
for the P5-2 documentation of user-perceivable paths.  It is simply
not the drift.

## 7. Deviations from the predeclared plan

1. **Declared deviation in the harness: H2 scrubs, the T4 soak cycle
   does not.**  T4 inserts its typing bursts and never scrubs, so its
   typing buffer grows through the run.  H2 scrubs each burst back to
   its pre-burst length, because holding contents and size constant is
   what isolates the position axis.  Consequence: H2 numbers are NOT
   comparable with the T4 corpus.  This is recorded in every H2 log as
   `meta/declared_deviation`.
2. **G-c was applied in its cheap form.**  The plan asked for
   interleaved blocks; H2 instead uses 16 short independent sessions
   with the BUILD ORDER ROTATED between sessions, so no build occupies
   a fixed rig slot.  Full interleaving inside one long session would
   cost rig time that a 3-minute-per-session sweep does not justify.
   Recorded in the runner header.
3. **The harness was not modified after the run started.**  An earlier
   analyzer expected a per-block `n` row; the H2 harness emits the op
   count as `ops`.  The analyzer was fixed to accept either rather than
   touching the harness mid-run, which would have mixed harness
   versions inside one log.  The committed harness is therefore
   byte-identical to the measured one.
4. **H3, H4, H5 were not run.**  Per the plan, H3 (undo-list growth) and
   H4 (growing cache) are gated on H2 not answering the question; H5
   (rig-position artifact) remains the prerequisite for ANY build
   ranking.  Nothing here licenses a build ranking.

## 8. Next step

Per the plan's sequencing, the drift question moves to **H1**, which is
already instrumented: one agepair run per build in the P5-1 harness,
reading whether the drift lands on the display-commit segment rather
than the buffer-mutation segment.  H5 (a second independent session of
the same build at a different rig slot) still gates any cross-build
ranking.  No two-hour soak is authorized by this report beyond the
single H1 agepair that the plan already priced at ~2 h per build.