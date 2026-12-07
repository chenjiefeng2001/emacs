# Redisplay static audit -- improvement plan
# Written 2026-12-07.  Source: src/xdisp.c at HEAD (line numbers
# below).  Context: DRIFT_MICRO_PROBES.md (multi-carrier drift);
# this audit looks for redisplay-side improvements and, where
# cheap, tests the top candidate on the 15-min compressed-soak
# testbed.  No runtime change is made by this document.

## 0. Summary

The per-keystroke redisplay path is already guarded by several
conservative fast paths, but two of them are DISABLED BY
DEFAULT by one condition: dynamic bidi paragraph direction.
Fixing that is a documented user-variable change, and a first
A/B shows a suggestive ~15% tail improvement (single run, not
confirmed).  Everything else found is either small, already
optimal, or not redisplay at all.

## 1. Findings, by expected value

### F1 [HIGH] bidi dynamic direction disables BOTH typing fast paths

Two separate bail-outs test the same condition
(`bidi-display-reordering` non-nil AND `bidi-paragraph-direction`
nil), and both defaults are exactly that:

- xdisp.c:22686-22696 -- `try_window_id` GIVE_UP (22).  This is
  the scrolling/matrix-reuse fast path (called from
  redisplay_window, xdisp.c:20977).
- xdisp.c:17045-17054 -- `text_outside_line_unchanged_p`
  returns false, which kills "optimization 1", the one-line
  redisplay in redisplay_internal (xdisp.c:17610-17767).

With the defaults, every redisplay after a buffer change falls
through to `try_window_reusing_current_matrix` or a full
`try_window` layout of the window.  The variable's own
docstring (buffer.c:5320-5326) says setting
`bidi-paragraph-direction` non-nil "might speed up redisplay".

Measured on the compressed-soak testbed (15 min, build A,
declared probe only):

| arm | type-c p50 w1 | w15 | growth |
|---|---:|---:|---:|
| baseline | 5.98 | 55.19 | 9.2x |
| bidi-paragraph-direction left-to-right, run 1 | 9.05 | 46.75 | 5.2x |
| bidi-paragraph-direction left-to-right, run 2 | 9.53 | 64.10 | 6.7x |

Reading: NOT CONFIRMED.  Run 1 looked 15% better at w15, run 2
looked 16% worse; the three w15 values (46.8 / 64.1 / 55.2)
overlap within run-to-run noise of this testbed.  Both bidi
runs also started higher at w1 (9.0-9.5 vs 6.0), consistent
with an initial full redisplay when the variable is set.  The
STATIC finding stands as a code fact -- the two fast paths are
unreachable under defaults -- but re-enabling them via this
variable shows no reliable win in this tty workload.

Status: the variable change is NOT recommended on this
evidence.  The plan item below is the GLYPH_DEBUG counter
(F6), which can tell whether try_window_id is even reached and
where it gives up, before any further timing spend.

### F2 [MEDIUM] fontification runs inside redisplay

`handle_fontified_prop` (xdisp.c:6836) calls the jit-lock
functions during the redisplay pass, so fontification cost is
inside every measured insert+redisplay op (~11% of CPU samples
in the compressed-soak profile, DRIFT_MICRO_PROBES.md).  This is
by design (deferred fontification is a feature), but it means
font-lock performance IS redisplay performance on the typing
path.  No safe code change is proposed here; the audit note is
that any font-lock work should be measured with this harness.

### F3 [MEDIUM] mode-line column tracking per keystroke

`mode_line_update_needed` (xdisp.c:13862) calls
`current_column ()` on every redisplay where point moved and
`column-number-mode` is on -- O(line length) per keystroke.  It
short-circuits when column numbers are not displayed (default
off), so the cost is opt-in.  Improvement for users who keep
column numbers on: none cheap without caching; recorded as a
known per-keystroke O(line) cost, not O(buffer).

### F4 [LOW] tty output path

`update_frame` compares desired vs current rows and writes only
changed rows; for a one-line change the terminal write is one
line.  Nothing to improve statically.

### F5 [INFO] GC is the largest single sampled cost (28-29%)

Not redisplay.  Cross-ref DRIFT_MICRO_PROBES.md: gc-cons-
percentage tuning was measured to have NO effect on the drift.

### F6 [INFO] try_window_id has many other bail-outs

After the bidi condition, try_window_id can still give up on
overlay modification (22636), window_end_valid (22667),
clip_changed (22643), etc.  A GLYPH_DEBUG build would count
which GIVE_UP fires per op, but that needs
--enable-checking=glyphs and a full rebuild of a build tree, so
a cheaper discriminator was run instead:

Fast path live?  Insert at EOB reuses the most rows if
try_window_id runs; a mid-window insert reuses fewer.  If the
fast path were enabled by the bidi variable, the EOB/mid cost
ratio should DROP when it is set.  Measured (50 ops per cell,
fresh 50-line tty window, medians of 20 rounds):

| bidi setting | mid ms/op | EOB ms/op | EOB/mid |
|---|---:|---:|---:|
| default | ~0.89 | ~0.78 | 0.88 |
| left-to-right | ~0.86 | ~0.76 | 0.88 |

The ratio is identical: re-enabling the bidi condition does NOT
turn the fast path into a measurable win here -- either another
bail-out still fires (e.g. window_end_valid) or its savings are
negligible at this scale.  Conclusion: the static finding F1 is
recorded as a code fact, the timing is NOT confirmed, and no
further timing arms are justified on it.

## 2. Prioritized plan

1. F1 timing is NOT confirmed (two runs disagree, both within
   noise; the EOB/mid discriminator shows no change) -- do not
   recommend the variable change on this evidence.  F6
   diagnostic: DONE by the discriminator; no fast-path win to
   chase here.
2. Only if redisplay work resumes: the GLYPH_DEBUG GIVE_UP
   counter (needs --enable-checking=glyphs + rebuild) is the
   next instrument that could name the remaining bail-out.
3. Re-check F2 with the same testbed if font-lock work is ever
   resumed.
4. No GC tuning (F5, measured dead end).

## 3. What this audit does not claim

No runtime change is licensed or made.  F1 is suggestive from
one run per arm; the testbed arms are comparable only among
themselves (60 s windows, compressed pacing), not to the T4
corpus.  The H3 SUPPORTED result stands on its own sealed 2 h
pair and is unaffected by anything here.
