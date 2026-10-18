# H3 pre-registration -- undo-list accumulation and long-session drift
# FROZEN 2026-09-17, BEFORE any H3 implementation or run.
# Version 1.1, 2026-09-17: field-definition correction recorded in
# section 3.1a, made by the acceptance smoke before any H3 run existed.
# Thresholds and decision rules are UNCHANGED from version 1.0.
# Parent: ../phase5/report/DRIFT_PLAN.md section 1 (H3), section 3 (R3
# gate), section 5 (what is not being done).
#
# STATUS: contract only.  The 2 h control/treatment experiment is NOT
# authorized by this document; it becomes runnable only after G1 and
# G2 are implemented, smoke-validated and reviewed.
#
# Standing constraints: ENCA/runtime frozen; no redisplay/GC/allocator
# change; no R3; no new soak beyond the arms this contract defines;
# percentiles mandatory, composite scores banned; observation is not
# causality (doctrine 8).

## 1. Hypothesis under test

H3 is NOT "is emacs faster with undo disabled".  It is:

> Is accumulated undo-list state an important contributor to the
> long-session typing-latency drift seen under the T4 CONTINUOUS
> workload?

Why this wording: the H1 run established (H1_AGEPAIR.md section 3)
that an IDLE-aged 2 h session moves the observed segments by at most
~2.6x, while a WORK-aged 2 h session moves typing latency by 19-92x.
The drift therefore requires accumulated WORK.  Undo-list length is an
accumulator of work, not of time, which is what makes it a candidate;
that is a motivation, not evidence.

## 2. Arms

| arm | treatment |
|---|---|
| Control | existing undo behaviour, unchanged |
| Treatment | `(setq buffer-undo-list nil)` on every touched file buffer between cycles, per the frozen T2-Q2 scheme |

DECLARED LIMITATION, binding on how any result may be used: the
treatment destroys undo history.  It is an attribution manipulation in
the T2-Q2 NOGC/NATURAL precedent and is NEVER a recommended
configuration, a default, or a product fix.  Any report of this arm
must carry that sentence.

Both arms run the identical soak cycle, identical pacing floor,
identical window length, identical op counts per cycle.  The only
difference is the undo manipulation.

## 3. G1 -- paired load gate (field definitions and thresholds)

### 3.1 Fields, all recorded per WINDOW, append-only

| field | definition | source |
|---|---|---|
| `load1` | first field of /proc/loadavg, sampled at window close | kernel |
| `host_busy_frac` | (Δ host busy jiffies) / (Δ host total jiffies) over the window, busy = total - idle - iowait.  /proc/stat's total sums every core, so one busy core on a 20-core host reads ~0.05 | /proc/stat |
| `self_cores` | (Δ this process utime+stime / CLK_TCK) / window wall seconds -- CPU cores this emacs used | /proc/self/stat |
| `self_cpu_frac` | `self_cores` / nproc, i.e. the SAME whole-host scale as `host_busy_frac` | derived |
| `foreign_cpu_frac` | max(0, host_busy_frac - self_cpu_frac) -- host CPU this emacs did not use | derived |

Run-level rows repeat the same quantities over the whole run, plus
`nproc` and `clk_tck` so the scale is auditable.

### 3.1a Field-definition corrections (recorded, version 1.1)

Both corrections were made by the acceptance smoke, BEFORE any H3 run
existed, and neither changes a threshold.  They are recorded here
because both would have silently disarmed the gate.

**Correction 1 -- scale mismatch.**  The first implementation of
`self_cpu_frac` divided the process's CPU by wall time alone, which
yields CORES-PER-SECOND (0.93 for one busy core), while
`host_busy_frac` is a whole-host FRACTION (0.047 for one busy core on
a 20-core host).  The two are different quantities and cannot be
subtracted: `foreign_cpu_frac` clamped to 0.000 in every window of the
smoke, i.e. a gate that could never fire.  `self_cpu_frac` is now
divided by nproc like the host figure, and `self_cores` is emitted
separately so the cores-used quantity stays visible.

**Correction 2 -- nproc.**  The CPU count was first taken by counting
every line of /proc/cpuinfo, which carries ~25 lines per CPU and
returned ~550 on a 20-core host.  That made `self_cpu_frac` ~27x too
small and `foreign_cpu_frac` correspondingly too large.  The count is
now taken over `processor' lines only, and `nproc` is emitted per run
so the scale is auditable from the log alone.

Evidence that the corrected gate discriminates: in the acceptance
smoke the Control arm ran at foreign_cpu_frac 0.005-0.015 (quiet) and
the Treatment arm at 0.304-0.606 (the host was busy with something
unrelated -- its own emacs used only 0.027-0.036 of the host).  Under
rule 2 of section 3.3 that pair is INVALID_PAIR, which is the correct
verdict for what actually happened.

### 3.2 Why load1 alone cannot carry the gate (measured, not asserted)

- load1 is a 1-minute exponentially weighted average sampled ONCE at
  the pass/window boundary.  It describes the minute BEFORE the
  measurement, not the measurement.  In the H1 run the measured pass
  lasted ~3 min.
- Observed distribution over 12 recorded samples: min 0.44, median
  1.00, max 22.27, span 50.6x.  The two largest samples (13.08,
  22.27) occurred in passes whose own emacs was idle -- they are
  external bursts, not measurement load.
- On the only paired corpus that exists (H1 age-pair), a symmetric
  ratio gate gives 4/4 INVALID at thresholds 1.25x, 1.5x and 2.0x,
  and 3/4 at 2.16x.  Every threshold in [2.16, 41.24] yields the
  SAME verdict set.  A value chosen inside that band cannot be
  distinguished from its neighbours by the available evidence.

### 3.3 Frozen rules

GATING (any one makes the pair INVALID_PAIR):

1. `|foreign_cpu_frac(control) - foreign_cpu_frac(treatment)| > 0.15`
2. `foreign_cpu_frac > 0.30` in either arm
3. total ops differ by more than 10% between arms (workload
   equivalence)

REPORTED, NOT GATING:

4. symmetric `load1` ratio between the arms > 1.5x -> `LOAD1_FLAG`
   on the pair row.  Kept at the value the reviewer suggested, erring
   toward sensitivity; it does not void a pair because section 3.2
   shows it is an unreliable instrument here.

All four thresholds are declared FROZEN PRIORS, not fitted values: no
paired corpus with a known-clean ground truth exists to fit them on.
They must not be revised after seeing H3 results; a revision requires
a new contract version with the reason recorded.

Raw rows are NEVER deleted for being anomalous.  An invalid pair is
reported as invalid, with the raw data intact.

## 4. G2 -- per-window undo-list observation

Recorded per window, on the main thread, in the measured process:

| field | definition |
|---|---|
| `undo_len` | length of `buffer-undo-list` on the typing buffer, summed over the touched file buffers |
| `undo_len_measure_ms` | wall cost of taking that measurement, so its overhead is visible |
| `undo_len_state` | `LIST`, `DISABLED` (buffer-undo-list is t) or `NIL` |

Also recorded per window, already present from the step-0
instrumentation: window index, session age, ops, p50/p95/p99/max,
gcs_delta, gcs_done, gc_cons_threshold, memlimit_kb, memory_limit,
cycles, busy_s, idle_s, duty.

Hard requirements:

- computed on the main thread, inside the measured process;
- MUST NOT modify the measured buffers' undo state.  `length` on
  buffer-undo-list is a pure read and is the only operation used;
  no `setq buffer-undo-list` anywhere in the Control path, and the
  only place it is set is the Treatment arm between cycles;
- `length` is O(n) and n grows to ~55k during a 2 h soak, so the
  per-window cost is measured and reported, and a smoke run must show
  it is negligible against a 180 s window.

## 5. Decision rules (frozen)

All three must hold for H3 SUPPORTED:

1. **Mechanism observed**: the Treatment arm's `undo_len` shows the
   accumulation suppressed -- window-over-window growth flat -- while
   the Control arm's grows monotonically.  Without this the arm did
   not do what it claims and the pair is UNRESOLVED.
2. **Improvement magnitude**: the Treatment arm's typing-class p50
   growth factor (w40/w1) is at least **25% lower** than Control's
   AND its absolute w40 typing p50 is at least **25% lower**.
3. **Not explained away**: the pair is VALID under section 3.3, op
   counts match within 10%, and the improvement is not attributable to
   differences in load, ops, gcs_delta, memlimit_kb or duty.

| outcome | condition |
|---|---|
| SUPPORTED | 1, 2 and 3 all hold |
| DISCONFIRMED | undo growth demonstrably suppressed (1 holds) but improvement < 25% (2 fails) |
| UNRESOLVED | pair INVALID, or suppression not achieved, or a confound cannot be excluded |

Explicitly insufficient on their own, per the review directive: a
shorter undo list, or a lower typing latency, without the magnitude
threshold and without the confound exclusion.

## 6. Cost and stopping conditions

- Cost: 2 h per arm per build.  Order: one build first (2 arms = 4 h),
  and only if that pair is VALID does a second build run.
- STOP and report without extending, if: the first pair is INVALID
  under section 3.3; or Treatment's undo_len is not suppressed; or
  the Control arm's typing drift does not reproduce the T4 shape
  (a Control arm that does not drift cannot test a drift hypothesis).
- If H3 is SUPPORTED, the attribution round closes per the drift plan
  and H4 is not run automatically.
- If H3 is DISCONFIRMED or UNRESOLVED, H4 follows only by a new
  authorization.

## 7. What this contract does not authorize

No R3, no ENCA/runtime change, no extra soak beyond the arms above, no
cross-build ranking (H5 still gates it), no external-IDE work, and no
recommendation of the Treatment configuration for any real use.
