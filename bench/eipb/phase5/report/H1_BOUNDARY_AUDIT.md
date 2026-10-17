# H1 boundary audit -- what the P5-1 harness can and cannot observe
# Written 2026-09-17, BEFORE the H1 age-pair run was launched.
# Harness audited: ../eipb_p5_core.el, W1/typing cell.
#
# This is the gate required before executing H1: confirm that the
# harness' event boundaries correspond to the frozen H1 chain, and
# refuse to run if display-commit is not directly observable.  It is
# observable, with declared limits.  Nothing here substitutes an
# indirect timer for a missing boundary: the segments H1 needs are
# either directly timed or reported N/A with a reason.

## 1. The frozen chain and its mapping

    keypress
      -> buffer mutation
      -> redisplay / display commit
      -> visible

| chain segment | observable here? | instrument | what the span contains |
|---|---|---|---|
| keypress | **NO** | -- | scripted `(insert "x")`; no physical key event is ever seen, exactly as in the P5-0 VSCODIUM probe |
| buffer mutation | **YES** | `input_commit_ms` = t0 -> t1 around `(insert "x")` | the elisp call that mutates the buffer, including mark/extent bookkeeping |
| redisplay / display commit | **YES** | `display_commit_ms` = t1 -> t2 around `(redisplay t)` | a FORCED repaint of the tty frame, including the terminal write |
| visible | **NO** | -- | no acknowledgment exists after the bytes reach the pty; what the terminal emulator then does is unobservable from Emacs |

The exact instrumentation, from the harness source:

    (t0 (float-time))
    (t1 (progn (insert "x") (float-time)))
    (t2 (progn (redisplay t) (float-time)))
    (t3 (progn (undo-boundary) (float-time)))

    input_commit_ms   = t1 - t0
    display_commit_ms = t2 - t1
    total_ms          = t2 - t0
    harness_overhead  = t3 - t2   (excluded from every reported segment)

## 2. The specific trap, stated explicitly

The forbidden move is calling "the time between buffer-mutation
completion and the next observation" display time.  That is NOT what is
measured here.  The harness invokes `(redisplay t)` explicitly, as its
own operation, and times that call.  The two are different quantities:

- "mutation done -> some later moment" includes idle time, other work,
  and scheduler delay, and is NOT a display cost;
- "(redisplay t) returns after this call" is the cost of performing one
  forced repaint, and is what `display_commit_ms` reports.

If H1 later shows `display_commit_ms` growing, the growth is in the
work of repainting, not in the delay before somebody thought to repaint.

## 3. Declared limits of the display-commit segment

`display_commit_ms` is `DISPLAY_COMMIT_TTY_FORCED_REDRAW`, emitted in
every log.  It therefore means, and only means:

- INCLUDES: frame/window update computation for what changed, and the
  write of those bytes to the terminal;
- EXCLUDES: the natural redisplay delay in interactive use (the harness
  forces the repaint immediately after the mutation, so this segment
  can never show a "the editor waited before painting" effect);
- EXCLUDES: anything about the terminal emulator or a window system
  compositing the bytes afterwards;
- EXCLUDES: GUI paint entirely.  This rig is `emacs -nw`.

Consequence, frozen before the run: H1 can answer "does the forced
repaint work grow with session age, relative to buffer mutation?" and
CANNOT answer anything about a GUI compositor, about first paint, or
about what a user perceives as latency.  PHASE5.md section 3 already
records tty-vs-GUI display as a PERMANENT mismatch.

## 4. Boundaries H1 must not use

These exist in the harness and are usable, but they are NOT part of the
H1 chain and must not be substituted into it:

- `total_ms` -- a sum, not a segment;
- `harness_overhead_ms` -- the undo-boundary call, harness cost, must
  stay out of every reported segment;
- `dispatch_total_ms`, `popup_display_ms` -- completion-cell metrics
  whose cells are already recorded NO-SET (P5_0/PHASE5_1: stock capf
  offers no candidate set in this rig), so they carry no result;
- the T4 class medians (`type-c`) -- a different harness, pre-aggregated,
  with no segment decomposition; usable as context only.

## 5. Observation capability, per required metric

| required report item | status |
|---|---|
| buffer mutation latency p50/p95/p99/max | **AVAILABLE**, n per cell |
| display-commit latency p50/p95/p99/max | **AVAILABLE**, declared meaning as in section 3 |
| keypress-to-visible | **NOT AVAILABLE** -- both endpoints unobservable (section 1) |
| valid samples and missing rate per segment | **AVAILABLE** (analyzer section 3b) |
| session age, op count, buffer size, pacing status | **AVAILABLE** / **DECLARED** below |
| raw event timestamps and environment | **AVAILABLE** (per-op rows; runner env block; harness sha256) |

Pacing status for P5-1 is a DECLARED CONSTANT, not a measurement: the
P5-1 suite is free-running with no pacing floor and no `sit-for` between
cells, so the t0 pass and the age pass run under the same condition by
construction.  The achieved throughput is visible as per-pass wall time
and op count, and is reported per age point.

Clock: `float-time` wall clock; this build has no `monotonic-time`
(verified).  Session age per pass is emitted as `meta/<pass>/
session_wall_s`, which is the authoritative age coordinate for H1.

## 6. Gate decision

**PROCEED.**  Both segments H1 needs are directly observable at both
age points, with reasons recorded for everything that is not.  The
age-pair path itself was smoke-validated before launch (build A, 120 s
age: both passes BEGIN/DONE, W1 cells labelled `@t0` and `@age120`,
n=120 per segment per age point, clean teardown).

If the run's missing-rate table shows any segment above a trivial
missing rate at an age point, that segment is reported as unobserved
for that point and the verdict is H1-unresolved rather than a number.