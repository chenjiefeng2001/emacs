# EIPB Phase 5 -- P5-1 same-trace segment matrix, emacs subjects
# Executed 2026-09-17.  Contract: ../PHASE5.md sections 2 and 3.
# Harness: ../eipb_p5_core.el   Runner: ../eipb_p5_run.sh
# Analyzer: ../eipb_p51_analyze.py   Raw: bench/results/eipb_t51.log
# (+ eipb_t51_rss.csv sidecar, eipb_t51_cells.csv derived table)
#
# Subjects: A/B/C/D, the four enrolled emacs builds, all 32.0.50,
# tty rig (emacs -nw -Q --no-site-file, frame 170x50), i7-12700H,
# WSL2 kernel 5.15.153.1, 20 cores, git HEAD 102a8504130.
# Harness sha256 b8619addbd3fe40cb2f4da25a70004c3519c65e2a37c23ee81c23db0ead4e4cb
# (recorded in the log by the runner).
#
# NO runtime/ENCA/redisplay/GC change was made.  No advice and no hook
# was installed on any measured path: every segment boundary is a
# bracket this harness puts around a call the harness itself makes.
#
# Run: suite mode (W1-W5 + X1 + X2), one session per build, block
# order randomized ONCE for the rig day (C, B, A, D), 683 s wall for
# all four blocks, 23640 log rows, all four teardowns clean, zero
# CELL ERROR, zero FATAL, zero unreadable rig-state files.

## 0. Verdict

**P5-1 executes end to end on all four subjects, and its main product
is negative: two of the six frozen workload rows are NOT SATISFIABLE
as specified in this rig.**  W2 (completion HIT) and W3 (completion
MISS) require a candidate event; stock capf in this core-only tty rig
offers NO candidate set at all (section 3), in all four builds and in
every mode tried.  Those two cells therefore measure completion
INVOCATION cost, and every op carries n_cand=0 with reason
NO_CANDIDATE_SET_OFFERED.  No HIT/MISS claim is licensed.

What the phase does deliver, in order of value:

1. **The user-path cost is NOT in the backend.**  X1 (instrumented,
   complete 5-segment chain, real grep subprocess) shows
   backend-turnaround at 1.06-2.07 ms p50, while X2 (the real user
   command xref-matches-in-directory over the same tree, same
   subprocess) costs 424-1027 ms p50 -- a 200-800x gap where the
   backend is a rounding error.  This contradicts the premise in
   PHASE5.md section 3 that backend-turnaround is "the expected
   cleanest licensed segment": for the one user path in this phase
   that has a backend, backend turnaround is NOT where the time is.
   It is in client-side result materialization (section 5).
2. **A 200-400x, build-independent display asymmetry in the ~1MB
   cell**: appending one byte at end-of-buffer costs 487-802 ms p50 in
   display-commit, while a mid-buffer insert or delete of the same
   size costs 2-3 ms (section 4).  No prior phase measured EOB edits
   on a large buffer; T1/T4 typed mid-buffer only.
3. **At session age 0 the four builds are close** (W1 display-commit
   p50 4.3-8.6 ms) -- which makes the W6 age pair the decisive test,
   because the T4.2 divergence only appeared at 2 h.

## 1. Segment mapping actually realized

| contract segment | emacs tty boundary used here | cells measured | cells N/A + reason |
|---|---|---|---|
| input-commit | op entry -> buffer state mutated | W1 W2 W3 W4 W5 | X1 X2 (NO_INPUT_OP_IN_CELL) |
| request-emit | spawn returned | X1 | W1 W4 W5 (LOCAL_EDIT_NO_DISPATCH / NO_DISPATCH_AFTER_POPUP); W2 W3 (SINGLE_CALL_DISPATCH_NOT_SEPARABLE) |
| backend-turnaround | spawn -> process exit | X1 | as above (X2: SINGLE_CALL_DISPATCH_NOT_SEPARABLE) |
| result-integrate | exit -> result parsed into state | X1 | as above (X2 additionally COMMAND_PRESENTS_NO_BUFFER for display) |
| display-commit | result in state -> (redisplay t) returned | all | -- |

Two structural facts fall out of the mapping and are recorded once
here rather than per cell:

- **Only X1 has a complete chain.**  Everything else collapses
  request..result into a single synchronous call whose sub-segments
  cannot be separated without advice on a measured path, which
  PHASE5.md section 2 forbids.  Where a segment is not separable the
  harness emits N/A plus the reason and additionally emits the
  envelope as `dispatch_total_ms` -- measured, named, never silently
  split.
- **display_meaning = DISPLAY_COMMIT_TTY_FORCED_REDRAW** for every
  cell (declared in the log).  A tty forced repaint includes the
  terminal write; this is the PERMANENT mismatch PHASE5.md section 3
  names against a GPU-composited IDE paint.  Every number below is
  therefore intra-emacs only and is NOT comparable to any IDE.

Declared extensions (not frozen W rows, excluded from every W verdict):
X1/backend-chain (instrumented grep chain) and X2/xref-userpath (the
real command, envelope only).  Both exist because PHASE5.md section 3
leans on backend-turnaround while no W row has a backend at all.

## 2. What the four subjects show at session age 0 (suite pass)

All values ms, n per cell = 120 (W1) / 40 (W2, W3, W4 per integration)
/ 60 (W5) / 20 (X1, X2).  Nearest-rank percentiles; the analyzer
recomputed all 72 harness aggregates from the per-op rows and every
one matched within 1e-6.

| cell | segment | A | B | C | D |
|---|---|---:|---:|---:|---:|
| W1 typing | input-commit p50 | 1.55 | 1.12 | 1.13 | 1.78 |
| W1 typing | display-commit p50 | 6.22 | 4.52 | 4.26 | 8.57 |
| W1 typing | input-commit p99 | 30.3 | 17.7 | 15.3 | 23.2 |
| W1 typing | display-commit p99 | 51.5 | 24.4 | 24.2 | 80.7 |
| W2 capf (inline) | input-commit p50 | 0.0095 | 0.0062 | 0.0074 | 0.0105 |
| W2 capf (inline) | display-commit p50 | 0.485 | 0.316 | 0.322 | 0.525 |
| W2 capf (popup) | display-commit p50 | 0.440 | 0.366 | 0.287 | 0.460 |
| W3 capf (inline) | display-commit p50 | 0.545 | 0.539 | 0.358 | 0.498 |
| W4 edit-after-popup | input-commit p50 | 0.0134 | 0.0060 | 0.0060 | 0.0131 |
| W4 edit-after-popup | display-commit p50 | 0.343 | 0.186 | 0.190 | 0.366 |
| W5 large-file | input-commit p50 | 3.89 | 3.35 | 3.07 | 4.98 |
| X1 backend chain | request-emit p50 | 0.527 | 0.644 | 0.361 | 0.614 |
| X1 backend chain | backend-turnaround p50 | 1.52 | 2.07 | 1.06 | 1.89 |
| X1 backend chain | result-integrate p50 | 0.031 | 0.038 | 0.022 | 0.037 |
| X1 backend chain | display-commit p50 | 1.03 | 1.51 | 0.83 | 1.57 |
| X2 user command | dispatch envelope p50 | 653 | 1027 | 424 | 551 |

Reading, discipline first: A/B/C/D are forks of ONE editor measured in
ONE rig, so these comparisons are licensed (same trigger semantics --
scripted, not keystroke; same integration class; same display meaning;
same backend class).  They are NOT comparable to any external IDE, and
no sentence below compares them to one.

- At age 0 the display segment dominates typing: 3-5x the buffer
  mutation cost in every build.  This is the same segment that
  T4.2 showed growing at 2 h; whether THAT is the segment that drifts
  is exactly what W6 must answer, and it is not answered here.
- Build spread at age 0 is modest and not monotone in any ENCA
  dimension: D (current full ENCA) and A (upstream p0) carry the
  highest W1 display p50 and p99, while B (ENCA disabled) and C
  (ENCA at P0) carry the lowest.  Consistent with every previous phase:
  no ENCA-direction signal, and at age 0 nothing that would predict the
  T4.2 B/C 2 h divergence.
- W5's input-commit p50 (~3-5 ms) is an order of magnitude above W1's
  (~1-1.8 ms) on a 60x larger buffer, and is the one place where the
  input segment itself is expensive.  Its tail is the section-4 story.

## 3. W2 / W3 verdict: CANDIDATE EVENT UNAVAILABLE (missing field)

Measured, per op, on all four builds: prefix, md5 of the candidate set
actually OFFERED, candidate count, integration observed, text capf
inserted.  Result, identical in all four builds:

    n_cand = 0        integration = none
    n_cand_reason = NO_CANDIDATE_SET_OFFERED
    inserted_text = ""            cand_sig = md5("")

The analyzer classifies every completion cell as **NO-SET** and
licenses no HIT/MISS claim, regardless of how the prefixes differ.
Supporting verification, done outside the harness and reproducible:
stock completion-at-point returns NIL with a clean token boundary in
emacs-lisp-mode, c-mode AND fundamental-mode, for prefixes occurring
50+ times in the buffer, with completion-display-always forced, and the
*Completions* buffer is never created.

Two bugs found and fixed on the way to this finding, recorded because
both produced false-positive HIT evidence first:

- the evidence code measured inserted text from BEFORE the typed
  prefix, so "capf inserted nothing" was indistinguishable from
  "capf inserted the prefix" and was reported as one inline candidate;
- the prefix was originally typed mid-token, so capf matched a longer
  symbol than the one under test.

Rejected remedy: forcing a candidate source would mean setting
completion-at-point-functions, i.e. measuring a path no user runs.
PHASE5.md section 2 requires the segment to describe the subject, not a
reconfigured subject.  W2/W3 therefore stand as invocation-cost cells
and the row-level finding is recorded as MISSING FIELD, not as a
measured latency.

Explicitly NOT claimed: a first-op-only penalty.  It was checked and
does not hold -- in A, C and D the largest eob sample happens to be the
first eob op of the cell, but in B it is not (B's first eob op is
1051 ms, its maximum is 1336 ms at a later op).  What the data supports
is the SHAPE effect, not a one-off re-frame cost on the first append.
A within-shape age trend across the 20 eob ops is likewise not
analyzed here.

## 4. W5 large-file: a 200-400x display asymmetry, same in all four builds

W5 rotates three op shapes over one ~1.05 MB buffer (size recorded in
the log).  Splitting the measured display-commit by shape:

| build | ins_mid_1B p50 | del_mid_1B p50 | ins_eob_1B p50 | ins_eob_1B max |
|---|---:|---:|---:|---:|
| A | 2.94 | 2.94 | 796.1 | 1330.2 |
| B | 1.94 | 2.09 | 576.3 | 1335.6 |
| C | 1.95 | 1.85 | 560.4 | 1053.9 |
| D | 3.24 | 3.00 | 801.8 | 1925.5 |

**Every single W5 sample above 100 ms is an ins_eob_1B op** -- 74 of
them across the four builds, none in any other shape.  The cost is in
the DISPLAY segment (W5 input-commit p50 is 3-5 ms for all shapes);
the buffer mutation itself is unremarkable.  The pattern is
build-independent in kind and magnitude-ordered A~D > B~C.

Attribution status: OBSERVED, mechanism UNATTRIBUTED.  The measured
fact is that, under the declared display semantics (tty forced redraw
in a 170x50 frame), an end-of-buffer append on a ~1 MB buffer costs
~0.5-0.8 s to make visible while a mid-buffer edit costs ~2-3 ms.
Candidate mechanisms (window re-framing onto the buffer tail;
point-movement-driven re-anchoring) were NOT tested -- that would be a
redisplay investigation, which PHASE5.md section 0 does not authorize.
Also note this is a cost of the declared tty display semantics and may
not reproduce in a GUI session; it must not be restated as a portable
user-perceivable latency.

## 5. X1 vs X2: the backend is not the cost (contract-relevant)

Both cells drive the same real backend (grep over the same ~1.3 MB
fixture tree), 20 ops each, one session, same rig.

| build | X1 request-emit | X1 backend | X1 result | X1 display | X1 sum | X2 envelope p50 | X2 max |
|---|---:|---:|---:|---:|---:|---:|---:|
| A | 0.53 | 1.52 | 0.03 | 1.03 | 3.11 | 653 | 1185 |
| B | 0.64 | 2.07 | 0.04 | 1.51 | 4.26 | 1027 | 1780 |
| C | 0.36 | 1.06 | 0.02 | 0.83 | 2.28 | 424 | 482 |
| D | 0.61 | 1.89 | 0.04 | 1.57 | 4.11 | 551 | 1293 |

The instrumented chain costs 2.3-4.3 ms in total; the user command that
performs the same grep costs 424-1027 ms p50.  The subprocess
round-trip is 1-2 ms of that.  The remainder is xref materializing
63524 match items into 15881 groups inside Emacs, plus fontification
of the result buffer.  Backend turnaround is therefore NOT the
dominant term for this user path, which is a direct challenge to the
expectation recorded in PHASE5.md section 3 ("expected cleanest
licensed segment").  The challenge is recorded, not acted on: changing
which segment P5-2 leans on is a contract decision, and with the
external subject OUT-OF-SCOPE (P5_0_VSCODIUM.md) there is currently no
cross-subject comparison to license anyway.

Note also that X2's display-commit is N/A with reason
COMMAND_PRESENTS_NO_BUFFER: the bare command presents nothing.  That
was verified, not assumed -- xref-matches-in-directory with a nil
predicate returns a LIST of groups in this build (measured), not a
buffer.

## 6. Rig state, integrity, and defects

- Harness self-checks that passed before the run: reader balanced with
  no defun nested inside another, zero byte-compile warnings, all 29
  referenced functions fbound.  The nesting check exists because a
  missing paren during development made FIVE cells silently void while
  the file still compiled clean -- a static gate now catches it.
- Analyzer cross-check: 72/72 harness aggregate rows recomputed from
  the per-op rows, all within 1e-6.
- Rig state per block is in the log (uptime, load1, memory-limit,
  gcs-done, buffer count, emacs pid/version); the runner adds host,
  CPU, nproc, git HEAD, harness sha256 and loadavg at run start.
- Low-confidence observation, NOT a verdict: the RSS sidecar shows
  A growing +2.9 MB over its block while B/C/D grew +13.7 to +13.9 MB.
  With 2-3 samples per block at 60 s spacing this is far too thin to
  read as anything; it is recorded because the agepair run samples
  every 60 s for 2 h and can settle it.
- Runner defect found by the analyzer and FIXED AFTER this run, log
  preserved unrewritten: `shuf` emits one label per line, so
  EIPB5_ORDER split into four rows and three stray lines
  ("B", "A", "D") landed in the log. The order is still recoverable
  from the block begin/end rows. The runner now collapses the order to
  one line.

## 7. Rider R impact

No new evidence about the B/C 2 h drift: this pass is age-0 only.  Its
one contribution to R is that the drift question can now be asked
per SEGMENT rather than per class -- if W6 shows W1 display-commit
growing 2x at +2 h while W5 input-commit does not, the T4.2 typing
drift is localized to the display path, which is a different (and
narrower) question than the one R1 closed as unexplained.  R3 remains
gated (no bisect variable); R4 has no external subject to run on.

## 8. Next step, with cost

W6, the session-age pair, is the only frozen row not yet executed and
the only thing that can turn sections 2 and 4 into an attribution:

    eipb_p5_run.sh 4 agepair 7200

Estimated 8-9 h wall for four 2 h sessions (683 s per suite pass, plus
7200 s idle per block, plus grace).  It is NOT launched from this
report: it is a rig-day commitment and the choice belongs to the
reviewer.  Everything it needs is already in place and validated --
mode agepair, the per-pass rig-state rows, the pass-aggregates, the
N/A ledger and the analyzer's section 6 age-ratio table.