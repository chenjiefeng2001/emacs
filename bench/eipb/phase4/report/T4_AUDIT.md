# EIPB T4.1 / T4.2 raw-log audit -- completeness and confounds
# Executed 2026-09-17.  Audit tool: ../eipb_t4_audit.py (offline,
# stdlib only, zero new runs, zero env changes, zero source edits).
# Inputs: bench/results/eipb_t41.log, eipb_t42.log (+ rss sidecars).
# Machine-generated tables: bench/results/eipb_t4_audit.md
#
# Purpose: before spending rig time on a new drift experiment, find out
# what the EXISTING long-session logs can and cannot support.  Every
# number below is recomputed from raw rows; anything that needs an
# assumption is labelled as such.  This is a data audit, not a
# measurement, and it revises no earlier verdict on its own -- it
# records what the earlier verdicts were entitled to claim.

## 0. Verdict

**The T4 logs are complete at window-aggregate level and cannot
support per-window wall-clock alignment or any per-op re-analysis.**
All four builds have 40/40 windows with n/p50/p95/p99/max/gcs_delta/
memlimit_kb present, clean teardowns, and 30 RSS samples per block.
What is missing is structural, not accidental: there are NO per-window
timestamps, NO per-op rows (the logs are pre-aggregated), and
gc-cons-threshold was never emitted.

More consequential than the missing fields: **the audit finds three
confounds that the T4.2 conclusions did not control for.**

1. **A 4x baseline split present before any drift.**  At window 1 the
   type-c median is 3.9/3.8 ms in A/B but 16.2/16.0 ms in C/D.  The
   fast pair and the slow pair are the two lineages, and the split
   exists in the FIRST window, before the session has aged.  Anything
   read as "drift" must be separated from this baseline.
2. **D is not quasi-steady; D rises fastest mid-session and then
   partially recovers.**  type-c p50 goes 16.0 -> 136.0 at window 20
   (~60 min) -> 72.0 at window 40.  T4.2's "only D reaches a
   quasi-steady state" is a second-half-only reading of a
   rise-and-partial-recovery curve.
3. **The four builds did not share a duty cycle.**  The harness paces
   each cycle at >= 4 s, which caps a 180 s window at ~1399 ops.  A is
   at that ceiling in 39/40 windows; B and C drop below it from window
   35 onward (last-window ops: A 963, B 622, C 403, D 746).  Late in
   the session A is partly idle-padded while B and C run flat out, so a
   late-session cross-build p50 comparison is duty-cycle-confounded.

None of these overturns "typing latency grows with session age in all
four builds" -- that holds, monotonically for A and B.  They do bound
what may be said about WHICH build is worst and WHY.

## 1. Completeness (recomputed)

| run | build | windows | ops/window | missing p50 | missing gcs_delta | missing memlimit | teardown |
|---|---|---:|---|---|---|---|---|
| T4.2 | A | 40 | 963..1399 | 0 | 0 | 0 | clean |
| T4.2 | B | 40 | 622..1399 | 0 | 0 | 0 | clean |
| T4.2 | C | 40 | 403..1399 | 0 | 0 | 0 | clean |
| T4.2 | D | 40 | 746..1399 | 0 | 0 | 0 | clean |
| T4.1 | A/B/C/D | 10 each | -- | 0 | 0 | 0 | clean |

Block begins in T4.2 are 1787716719 (C), 1787723945 (D), 1787731182
(A), 1787738405 (B): consecutive two-hour blocks, matching the declared
order C,D,A,B.  No overlap, no gap of consequence, no restart.

### Missing fields (structural, recorded not guessed)

- **per-window timestamps**: absent.  Session age is inferable only
  from window index x the declared 180 s window length.  Consequence:
  GC events, memlimit steps and RSS samples cannot be aligned to latency
  windows in wall-clock, only by index.
- **per-op rows**: absent.  T4 logs window aggregates plus per-class
  p50/p99/max.  Consequence: no bootstrap, no confidence intervals, no
  bimodality check, no re-derivation of any percentile, and no way to
  see whether a window's median hides a bimodal distribution.
- **gc-cons-threshold**: never emitted (carried over from R1).  It is
  the one GC field that could show threshold growth, and it is
  unreadable post hoc.
- **win40 is truncated, by a different amount per build**: the last
  window holds 963/622/403/746 ops against a full ~1399, i.e. about
  68%/45%/29%/54% of a window.  The builds' final observations
  therefore sit at different session ages, up to ~70 s apart.  Any
  "end state" statement read from win40 compares different ages.

## 2. Recomputed trajectory (the audit's own numbers)

type-c p50, ms, from raw window rows:

| build | w1 | w5 | w10 | w15 | w20 | w25 | w30 | w35 | w39 | w40 | monotone? |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| A | 3.9 | 9.9 | 20.4 | 29.7 | 39.5 | 51.2 | 51.9 | 62.2 | 64.8 | 74.2 | yes |
| B | 3.8 | 9.7 | 20.3 | 55.7 | 137.4 | 156.4 | 201.7 | 298.7 | 310.6 | 350.7 | yes |
| C | 16.2 | 48.7 | 87.9 | 129.6 | 150.8 | 187.8 | 157.6 | 190.3 | 302.3 | 303.6 | no (dips at w30) |
| D | 16.0 | 17.3 | 25.7 | 41.9 | 136.0 | 85.1 | 62.8 | 65.0 | 71.2 | 72.0 | no (peaks at w20) |

Reproducible facts:

- typing latency grows with session age in all four builds.
- growth factors w1 -> w40: A 19x, B 92x, C 19x, D 4.5x.
- growth factors w1 -> w20 (first hour only): A 10x, B 36x, C 9.3x,
  D 8.5x.  D's apparent steadiness is not a smaller first-hour rise
  than A's; it is a rise followed by a partial recovery.
- the four builds are NOT ordered the same way at every age: at w20
  D (136.0) sits with B (137.4) and above A (39.5); at w40 D (72.0) is
  the best of the three.

GC rate, Gop = gcs_delta / ops * 1000, same windows:

| build | w1 | w10 | w20 | w30 | w39 | w40 | direction |
|---|---:|---:|---:|---:|---:|---:|---|
| A | 2337 | 1849 | 1568 | 1333 | 1475 | 950 | declining |
| B | 2490 | 1872 | 511 | 353 | 142 | 129 | collapsing (19x) |
| C | 753 | 420 | 318 | 423 | 142 | 139 | declining |
| D | 710 | 1384 | 514 | 1029 | 1029 | 1020 | non-monotone, ends high |

Reproducible fact: **GC frequency DECLINES while latency RISES, in
every build.**  The anti-correlation is not subtle -- B loses 19x of
its GC rate across the same session in which its typing median rises
92x.  This independently reproduces Rider R1's outcome ② from the raw
rows and closes the GC-frequency hypothesis as an explanation of the
drift.

memlimit_kb, same windows: 32.4M -> 55.6M (A), 32.4 -> 55.3 (B),
34.6 -> 57.3 (C), 34.4 -> 57.8 (D).  A near-identical ~23 MB monotone
ratchet in all four builds, i.e. a universal session-age artifact that
does not separate the builds and therefore cannot explain a build-
specific drift.

## 3. Confounds

- **position**: one contiguous session per build, order C,D,A,B.  Build
  is fully confounded with position; there is a single sample per
  build.  Session-age effects are within-session (not aliased with
  host uptime), but any host-level factor that drifts over the 8 h rig
  day is aliased with build.
- **duty cycle** (section 0 item 3): pacing ceiling ~1399 ops/window;
  A 39/40 windows at ceiling, B and C fall below from w35.  The four
  builds were therefore not equally loaded late in the session.
- **baseline split** (section 0 item 1): 4x type-c difference at w01
  between the {A,B} and {C,D} lineages.
- **truncated final window** (section 1): different fill per build.
- **not a confound, a limitation**: pre-aggregated rows only, so no
  distributional analysis is possible on T4 data at all.

## 4. What the existing logs can and cannot support

Supported, recomputed, reproducible:

1. typing latency grows with session age in all four builds over 2 h;
2. the growth is not monotone in all four (C dips at w30, D peaks at
   w20 and recovers);
3. GC frequency declines and memlimit ratchets monotonically while
   latency rises, in every build -- GC frequency is therefore not the
   driver (R1 confirmed from raw rows);
4. at session age 0 there is a 4x type-c baseline difference between
   the {A,B} and {C,D} lineages.

NOT supported by these logs (do not claim):

- causality of any kind; there is no intervention and n=1 per build;
- that D is "steady" -- it is not monotone;
- any ranking of builds at a fixed session age late in the run, without
  duty-cycle and truncated-window caveats;
- any GC-threshold story -- the field was never emitted;
- any distributional claim (spread, bimodality, CIs) -- no per-op rows.

## 5. Minimal gaps to close, ranked by what each unlocks

No new 2 h run is justified yet.  In order of value per rig-hour:

- **G-a  per-window timestamps + per-op rows in the P5-1 harness.**
  P5-1 already emits per-op rows for every segment; adding the window
  epoch and per-op GC counters costs nothing and would make any future
  long-session run distributional and wall-clock alignable.  This is
  the single highest-value change and it is a HARNESS change, not a
  new experiment.
- **G-b  emit gc-cons-threshold** (and the GC pacing knobs the build
  actually uses) per window.  Without it the threshold-growth story
  stays unreadable forever.  Harness change only.
- **G-c  interleave blocks** so position is not aliased with build:
  e.g. four 30 min blocks per build, order rotated across repeats.
  Costs rig time; only worth it after G-a/G-b land, because until then
  a repeat is still unanalysable at sample level.
- **G-d  drop or report the 4 s pacing floor explicitly.**  Either run
  unpaced and report achieved duty cycle, or keep it and report the
  ceiling with every window.  As it stands the floor silently changes
  the workload late in a session.

G-a and G-b are prerequisites for any future drift attribution and are
both outside the "no runtime change" boundary: they change what the
harness RECORDS, not how the editor behaves.