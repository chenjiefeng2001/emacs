# Drift micro-probes -- fast testbed and multi-carrier result
# Executed 2026-12-07.  Follows H3 SUPPORTED (./H3_RESULTS.md).
# Purpose: turn the 2 h drift into a 15 min A/B loop and find a
# SINGLE component that carries it, so an optimization can be aimed.
# Raw: bench/results/soak_ab_*/soak.log, bench/results/soak_prof3/.

## 0. Verdict

No single component carries the typing drift.  Every declared
manipulation leaves a large growth factor, and the two
"obvious" tuning levers do nothing:

| arm (declared manipulation) | type-c p50 w1 -> w15 ms | growth |
|---|---:|---:|
| baseline (defaults) | 5.98 -> 55.19 | 9.2x |
| gc-cons-percentage 0.25 | 6.04 -> 63.10 | 10.4x |
| no font-lock in typed buffers | 2.00 -> 40.29 | 20.2x |
| no forced redisplay | 1.95 -> 15.48 | 7.9x |
| no redisplay AND no undo | 1.55 -> 13.75 | 8.8x |

Reading: removing font-lock or redisplay cuts the BASELINE
cost (w1) by 3x and 3x but the growth factor stays -- the
drift rides on something global.  Raising the GC threshold
does not help (it slightly hurts).  Even with display and undo
both removed, 8.8x growth remains.  This is consistent with
H3's finding that undo is ONE contributor (~2x of ~19x) and
with Rider R1's "no single field syncs with the drift".

## 1. Testbed (reusable)

bench/eipb/phase4/eipb_soak_core.el with the 4 s pacing floor
reduced to 0.02 s, 60 s windows, build A, 15 min per arm.
Same cycle, same op sequence, same recorded fields; the
compressed session reproduces the T4 shape in 15 min
(baseline 9.2x at w15 vs T4 19x at w40).  Arms are
comparable among THEMSELVES, not to the T4 corpus
(different pacing and window length -- declared).

Manipulations are ATTRIBUTION MANIPULATIONS (T2-Q2
precedent), never recommended configurations:
- no font-lock: font-lock-mode -1 in the typed buffers;
- no redisplay: the op keeps insert + undo-boundary +
  record but drops the forced redisplay;
- no undo: buffer-undo-list t on the touched buffers.

## 2. Supporting micro-measurements (fresh sessions)

- Insert cost vs undo length (1 -> 1600 entries): identical
  curve with undo on, off, or cleared after every insert
  (0.8 -> 2.0 ms is warm-up/buffer growth, not undo).
- Forced full GC cost vs undo length: flat ~10 ms at 0 vs
  ~400 vs ~670 entries (no dependence).
- Insert cost vs buffer size: flat 0.8-1.4 ms from 7 KB to
  56 KB (undo off, c-mode).
- Correlations in the sealed 2 h control arm: forced-GC p50
  vs type-c p50 r = 0.82; gcs_delta vs type-c p50 r = -0.78
  (fewer GCs when slower -- a consequence, not a cause:
  slower ops -> fewer cycles -> less allocation).
- CPU profile of the compressed soak: Automatic GC ~28-29%
  of samples at w3 and w14, jit-lock family ~11%, redisplay
  ~7%.  (The harness's own interpreted code also shows up
  large -- a known limitation of profiling a benchmark.)

## 3. What this means for optimization

- GC pacing tuning is NOT an optimization lever here
  (measured, not assumed): 0.25 percentage changed nothing.
- Font-lock and redisplay are large BASE costs; optimizing
  them would help absolute latency but not the aging curve.
- The aging carrier survives every single-component removal,
  so it is distributed session state (heap/live-set,
  allocator behaviour, cumulative allocations).  Any further
  single-cache hypothesis (H4) must predict growth, and this
  probe set is the cheap falsifier: a candidate that does not
  flatten the growth curve at 15 min is disproved before any
  2 h arm.
- The only manipulation that measurably reduced growth remains
  H3's undo suppression (2 h sealed pair, SUPPORTED).

## 4. What was not done

No runtime change.  Per the project rule (no change without
millisecond attribution of a NAMED mechanism) none is
licensed by these results -- every named mechanism is either
ruled out or partial.  No further 2 h arms were authorized.
