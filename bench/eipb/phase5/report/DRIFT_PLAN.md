# Long-session drift: attribution plan and Rider R3 gate
# Written 2026-09-17, after the P5-0 closure and the T4 log audit.
# Inputs: ../phase4/report/PHASE4_2.md, ../phase4/report/T4_AUDIT.md,
# ../phase5/report/RIDER_R1.md, ../phase5/report/PHASE5_1.md,
# ../probe/REPORT.md.
#
# Standing constraints (unchanged): ENCA/runtime frozen, no
# redisplay/GC/allocator change; percentiles mandatory, composites
# banned; observation is not causality (doctrine 8); n=1 per build is
# not a result (doctrine 3); negative outcomes are products.

## 0. Question

Why does insert-typing latency grow with session age in all four
enrolled builds over 2 h, when GC frequency DECLINES, memlimit
ratchets identically in all four, GC pause durations show no trend,
and the effect is typing-specific?

The audit already eliminates, from raw rows:

- GC frequency as driver (anti-correlated in 4/4 builds, B loses 19x of
  its GC rate while its typing median rises 92x);
- memory-limit growth as a build-separating driver (identical ~23 MB
  ratchet in all four);
- GC pause cost leaking into typing (no trend, T4.2 section 4);
- global memory pressure or allocator decay (non-typing classes hold
  or shrink late-session);
- ENCA as the driver (disabled-B degrades worst).

What the audit ADDED, and what any mechanism must now explain:

- a 4x type-c baseline split at window 1 between the {A,B} and {C,D}
  lineages, present before aging;
- a non-monotone trajectory in C (dips at w30) and D (peaks at w20,
  then partially recovers);
- a duty-cycle divergence late in the session (A idle-padded at the
  pacing ceiling, B and C load-limited);
- from P5-1: at age 0 the typing path is DOMINATED by the display
  segment -- display-commit p50 is 3-5x input-commit p50 in every build
  -- and a ~1 MB end-of-buffer insert costs 0.5-0.8 s to display.

## 1. Hypotheses that survive, cheapest first

Each row is falsifiable and states what would kill it.  None requires a
runtime change; the manipulations in H3/H4 act on the SESSION, in the
T2-Q2 NOGC/NATURAL precedent, and are declared as such when run.

### H1 -- the drift is display-side, not mutation-side  (FIRST)

- Hypothesis: the typing-median growth is carried by the display-commit
  segment; buffer mutation per keystroke is roughly flat.
- Prediction: in one 2 h session per build, W1 input_commit p50 at
  +2 h is within ~1.5x of its t0 value, while display_commit p50 rises
  by a large factor, and the ratio display/input grows with age.
- Disproof: input_commit p50 grows comparably (the mutation path is
  where the time is), OR neither segment grows materially (the drift is
  not in the P5-1 typing chain at all and the whole segment framing
  fails for this phenomenon).
- Instrument: the EXISTING P5-1 harness in agepair mode; no new code.
- Cost: 1 build x 2 h for the first cut (A or D), 4 builds x 2 h only
  if the single-build cut is positive and we need the cross-build shape.
- Why first: it is already instrumented, it discriminates mutation vs
  display with one run, and it is the only hypothesis the P5-1 evidence
  already hints at.

### H2 -- the drift is a function of point position in the buffer

- Hypothesis: cost grows with distance from the window start (or with
  absolute point offset), independent of session age; aging merely
  moves the point deeper or invalidates a position cache.
- Prediction: within ONE short session, typing p50 at a deep buffer
  position is already several times typing p50 at the top, and the
  deep/top ratio is of the same order as the 2 h ratio.
- Disproof: position has little effect (<2x) while age has 10-90x.
- Instrument: P5-1 harness with a position sweep (top / middle /
  deep), no aging required.
- Cost: minutes.  This is the cheapest discriminator in the plan and
  it must run before any 2 h block.

### H3 -- undo-list growth

- Hypothesis: the scripted workload appends undo records every cycle;
  some path walks the undo list, so latency grows with list length.
- Prediction: with undo recording suppressed periodically
  (`setq buffer-undo-list nil` between cycles -- session-level
  manipulation, no runtime change), the typing drift is strongly
  reduced or absent.
- Disproof: drift persists unchanged with the undo list bounded.
- Cost: 2 h per arm, 2 arms x 1 build first.
- Note: this changes what the session does, so a positive result
  attributes the drift to undo-list growth in the HARNESS WORKLOAD as
  much as to the editor; it must be reported with that caveat.

### H4 -- a growing cache (faces / glyphs / overlays / completions)

- Hypothesis: a cache that only grows over the session is the carrier.
- Prediction: clearing the specific cache between cycles (documented
  public entry points only) removes or reduces the drift.
- Disproof: drift persists with the candidate caches cleared.
- Cost: 2 h per arm.  Attempt only if H3 is disproof-confirmed and a
  specific cache is named in advance; "clear everything" is not an
  experiment.

### H5 -- rig/position artifact rather than session aging

- Hypothesis: part of the 2 h growth is a host-level drift (thermal,
  background load, page cache) aliased with session age.
- Prediction: the SAME build re-run in a fresh session at a different
  rig position shows a materially different growth curve.
- Disproof: growth curves reproduce within noise across positions.
- Cost: 2 h per repeat; this is doctrine 3 (multi-session) and is the
  minimum needed before ANY build ranking is published.
- Note: the audit's single-sample-per-build design makes this
  unavoidable: it is not optional for a causal claim.

## 2. Prerequisites before any 2 h block (harness-only, no runtime)

Taken from T4_AUDIT section 5; these are recording changes, not
behavior changes:

- **G-a** emit per-window epochs AND keep per-op rows for every cell.
  T4 kept only pre-aggregated rows, which is why no distributional
  analysis was possible.  The P5-1 harness already emits per-op rows.
- **G-b** emit gc-cons-threshold (and the pacing knobs the build uses)
  per window.  Unreadable forever otherwise.
- **G-c** interleave blocks and rotate order across repeats.
- **G-d** report achieved duty cycle per window, or drop the 4 s pacing
  floor and state the achieved load.  Silently changing the workload
  late in a session is what produced the duty-cycle confound.

G-a, G-b and G-d are edits to the harness only.  G-c costs rig time and
should be attached to the first real repeat, not run alone.

## 3. Sequencing, with stopping rules

    step 0   G-a, G-b, G-d in the harness            (no rig time)
    step 1   H2 position sweep, minutes, all 4 builds
             stop: if position explains >= half the ratio, go straight
                    to H3/H4 on that axis and drop H1
             stop: if position explains < 2x, H2 is disproof-confirmed
    step 2   H1 agepair on ONE build (A or D), 2 h
             stop: H1 disproof-confirmed if input_commit carries the
                    growth, or if neither segment grows
             stop: H1 POSITIVE -> the question is answered for that
                    build; the cross-build comparison becomes optional
             stop: H1 POSITIVE and the P5-1 NO-SET rows for completion
                    mean W2/W3 stay unusable; that is accepted
    step 3   H5 repeat of the SAME build at a different rig position
             stop: curves differ beyond run-to-run noise => every
                    build ranking published so far is withdrawn and
                    re-labelled POSITION-CONFOUNDED
    step 4   H3, then H4, only if step 2 did not answer the question
    step 5   report; if nothing survives, park UNRESOLVED

Cost of the full sequence: ~1 h (step 1) + 2 h (step 2) + 2 h (step 3)
+ 4-8 h (steps 4-5) -- roughly one rig day, versus the ~8-9 h for a
bare repeat of the 2 h soak that buys no new analysis.

## 4. Rider R3 gate -- what must be true before a build bisect opens

R3 remains GATED.  A single-variable rebuild bisect is authorized only
when ALL of the following hold, in writing, before any rebuild:

1. H1 through H4 have each been run and DISPROOF-CONFIRMED on this
   rig, with their raw logs archived.
2. A repeatable effect survives: the same build shows the same drift
   across >= 2 independent sessions (step 3), within stated noise.
3. A NAMED single variable exists that differs between the affected and
   unaffected lineages and is plausibly on the typing path.  "The fork
   base differs" does not qualify -- the audit's baseline split is a
   lineage difference that exists at t0, which is a different problem
   from aging.
4. The bisect's disproof condition is written down in advance, together
   with the metric, the number of repeats, and the stop rule.

If any of 1-4 fails, R3 stays closed and the rider PARKS as UNRESOLVED.
R4 is not executable: it was defined as a cross-check against an
external subject, and P5-0 recorded VSCODIUM OUT-OF-SCOPE.

## 5. What is explicitly not being done

- No GC tuning arm (R1 removed its premise: there is no GC/latency
  synchronization to verify).
- No new 2 h soak before steps 1-2 land; a repeat of the existing
  design would reproduce its confounds and add no analysable data.
- No ENCA/runtime change, and no build bisect.
- No cross-IDE comparison: the external lane is parked.

## 6. Immediate next action

Step 0 + step 1 only: harness recording additions (G-a, G-b, G-d) and
the H2 position sweep.  Both are cheap, both are decisive for
sequencing, and neither spends rig time on a 2 h block.

## 7. Round status (2026-12-07) -- outcomes, appended not rewritten

- **H1 UNRESOLVED**: idle-aged age pair moved segments <=2.6x while
  work-aged T4 moved typing 19-92x; the drift needs accumulated
  WORK, not elapsed time.  Report H1_AGEPAIR.md.  Not refuted --
  not testable in an idle-aged session.
- **H2 closed as an explanation**: deep-position effect real and
  repeatable (1.68-1.75x in 16/16 sessions) but ~30x too small to
  carry the drift.  Report H2_POSITION_SWEEP.md.
- **H3 SUPPORTED** (pair 1R2, sealed control + replacement
  treatment): undo suppression flat (0/NIL every window) while
  control grew 2369 -> 26412; typing growth 19.02x -> 8.89x (53%
  lower) and w40 p50 112.40 -> 75.71 ms (33% lower), both past the
  frozen 25% legs; pair VALID, confounds in band.  Report
  H3_RESULTS.md.  Two treatment attempts lost to WSL VM reboots
  are archived (H3_ABORTED_PAIR1.md, H3_ABORTED_PAIR1R.md).
- **H4 not run**: contract section 6 -- not automatic after
  SUPPORTED; candidate identification is parked in
  H4_CANDIDATE_IDENTIFICATION.md.
- **H5 still open as a CONTROLLED repeat**: a free cross-session
  observation exists -- T4 build A typing growth ~19x (August
  session, old harness) vs H3 control 19.02x (December session,
  G-instrumented harness).  The shape reproduces across sessions,
  but the runs were not interleaved and the harness versions
  differ, so this is a datum, not an H5 result.  R3 gate item 2
  (repeatable effect over >=2 sessions) has its first datum;
  R3 stays GATED because items 1/3/4 are still unmet (H3 was
  SUPPORTED, not disproof-confirmed; H4 not run; no named
  variable).
- Step 4's H3 leg answered the drift question for build A under
  the T4 workload; the attribution round CLOSES.  Remaining
  rig-time items (H5 controlled repeat 2 h; H3 second build 4 h;
  P5-1 W6 age pair 8-9 h) each need a new authorization.
- **Optimization probe (2026-12-07)** DRIFT_MICRO_PROBES.md: a
  15-min compressed-soak A/B testbed was built and used to test
  the optimization levers.  Result: NO single component carries
  the growth.  gc-cons-percentage 0.25 changed nothing (10.4x vs
  9.2x baseline); no font-lock (20.2x growth, 3x lower base), no
  redisplay (7.9x, 3x lower base), and both removed (8.8x) all
  keep the aging curve.  Undo suppression remains the only
  manipulation that reduced growth (H3).  No runtime change is
  licensed: every named mechanism is ruled out or partial.
  Any H4 candidate must now flatten the 15-min growth curve
  before a 2 h arm is considered.