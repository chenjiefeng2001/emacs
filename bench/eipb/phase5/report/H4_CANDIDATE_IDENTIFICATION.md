# H4 candidate identification -- preparatory, no authorization
# Written 2026-12-06 while the H3 formal pair is in flight.
# Status: READING ONLY.  No run is authorized by this note.
# H4 may be attempted only if H3 is DISPROOF-CONFIRMED and a
# specific cache is named in advance (DRIFT_PLAN.md H4,
# H3_PREREGISTRATION.md section 6).  This note tests the current
# candidates against that naming bar using existing artifacts
# and source reading only -- zero rig time, zero new measurement.

## 1. The naming bar

A cache is nameable as an H4 variable only if all four hold:

  (i)   accumulated by typing WORK (H1 showed idle time does not
        accumulate the drift carrier: idle-aged display moves
        <=2.6x vs work-aged typing 19-92x);
  (ii)  read/walked during the type-c op (insert + redisplay);
  (iii) clearable between cycles through a documented public
        entry point, without changing the measured op sequence
        (the undo setq precedent);
  (iv)  observable per window (a length/state field like
        undo_len), so suppression is verified, not assumed --
        and its measurement cost is itself reported.

"Clear everything" fails (iii)/(iv) by construction and is not
an experiment (drift plan, H4).

## 2. Candidates against the bar

### Font cache (`clear-font-cache`, src/font.c)

Public entry exists.  Fails (i) in this rig: the rig is tty
(`-nw` under script), where no font-driver font objects are
opened for display; there is no per-keystroke accumulation of
driver font entries to clear.  A treatment here would be a
no-op arm measuring nothing.  REJECTED for the tty rig.

### Face cache (`clear-face-cache`, src/xfaces.c)

Public entry exists and is used by tty term files.  Fails
(i)/(iv): the tty face cache is keyed by distinct face
attributes, a set bounded by the workload's face vocabulary,
not by accumulated work; there is no growing length for typing
work to inflate, and no per-window observable analogous to
undo_len.  REJECTED as an accumulation carrier (it may still
incur first-use costs, which are warm-up, not drift).

### Fontification text-property state (jit-lock/font-lock)

Closest to the bar.  Typing bursts run in font-locked c-mode
and emacs-lisp-mode buffers with jit-lock engaged; every
insert+redisplay walks fontified text properties, and the
property-interval state is work-accumulated (i)/(ii) plausibly
hold -- consistent with P5-1's display-commit dominance and
with the EOB-insert display asymmetry.  BUT:

  - (iii) is not cleanly met: jit-lock.el exposes
    `jit-lock-refontify` / `jit-lock-fontify-now`, i.e. ways to
    (re)fontify, not a between-cycle "clear this cache"
    manipulation.  Erasing font-lock-face properties region-
    wide would move refontification cost into the next
    measured redisplay -- the manipulation would contaminate
    the measurement it is meant to explain.
  - (iv) is not met: there is no emitted length.  Interval
    count would have to be measured by property traversal,
    whose O(n) cost and semantics are unvalidated.

NOT YET NAMEABLE.  It is the only candidate worth a future
short diagnostic (below), not a 2 h arm.

### Glyph matrices / window state

Fixed-size per window; no work accumulation.  REJECTED (i).

### ENCA completion cache

Frozen, and exonerated twice over (disabled-B is the worst
drifter).  Not an H4 candidate in the drift plan's sense.

## 3. Conclusion

No specific cache currently passes all four criteria, so H4
cannot yet be frozen as an experiment -- and on this evidence
it must not be.  If (and only if) H3 ends DISCONFIRMED or
UNRESOLVED and a new authorization opens H4, the named next
step is a SHORT diagnostic, not a 2 h arm: make the
fontification-property candidate observable (interval-count
traversal with measured cost, smoke-validated like G2) and
test whether a between-cycle clear exists whose cost does not
leak into measured ops.  Only a candidate passing (i)-(iv)
after that diagnostic may be frozen into an H4 pre-registration.

Until then H4 stays undesigned, exactly as the drift plan's
sequencing requires.  R3 remains gated.
