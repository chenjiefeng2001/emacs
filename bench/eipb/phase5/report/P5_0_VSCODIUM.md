# EIPB Phase 5 -- P5-0 VSCODIUM probe verdict
# Executed 2026-09-17.  Contract: ../PHASE5.md section 1 (P5-0)
# + ../probe/PHASE5-PROBE.md.  Harness: ../probe/vscode_probe
# (probe extension + runner + offline mock tests).
# Raw: ../probe/run-verified-01/ (BLOCKED), ../probe/run-verified-02/
# (executed).  ENCA untouched; no P5-1 cell was run; no user editor
# was touched; no user profile file was read or written.
#
# Subject as recorded in the wire format: VSCODIUM (not VS Code).
# Measured host: win32 10.0.29667 x64, i7-12700H, VSCodium 1.126.0,
# clangd 19.1.0, llvm-vs-code-extensions.vscode-clangd 0.6.0,
# git HEAD f6a58803666.

## 0. Verdict

**VSCODIUM is recorded OUT-OF-SCOPE for the public-API-only
in-extension instrumentation approach.  Gate: NOT_GO_MISSING_CHAIN.**
0 of 5 segment boundaries carried a real timestamp for any of the 9
executed operations; the run emitted 45 field-specific N/A rows with
reasons instead.  Per PHASE5.md section 1 failure on (a), no
comparative sentence may ever involve this subject on this
instrumentation, and the P5-2 external lane is therefore parked with
VSCODIUM as its only (excluded) candidate.

This is a NEGATIVE PRODUCT, recorded to contract ("negative results
are products", PHASE5.md section 6), and it is a *scoped* negative:
it closes the in-extension public-API approach, not the subject and
not the editor's own documented tracing.  Section 6 states the one
remaining rung and its cost.

## 1. Exit criteria ledger

| criterion (PHASE5.md 1) | outcome | evidence |
|-------------------------|---------|----------|
| (a) segment boundaries for the section-2 chain | FAIL | trace.eipb: keypress/request/backend/result/visible = N/A in all 9 ops |
| (b) trigger/cache/display semantics documented by the run | PARTIAL | trigger observed exactly; cache and backend readiness UNKNOWN; display-commit absent from the API surface |
| (c) raw artifacts archived | PASS | two run directories, manifests, activation marker, runner result, stdout/stderr, exclusive-created trace |

Criterion (a) is the gate.  (b) is PARTIAL by construction: a run
that cannot see the boundaries it is asked to explain cannot
document their semantics, so it is recorded as a consequence of (a),
not as an independent failure.

## 2. What the executed run actually proves

run-verified-02 executed all 9 scripted operations against the
runner-created scratch probe.cpp, in one extension-host clock domain
(process.hrtime.bigint).  Measured invocation spans:

    op/001 editor.edit        64.508 ms   (first edit: doc open + cold)
    op/002 editor.edit        29.913 ms
    op/003 editor.edit        16.104 ms
    op/004 editor.edit        22.762 ms
    op/005 editor.edit        24.428 ms
    op/006 editor.edit         8.998 ms
    op/007 triggerSuggest     20.746 ms   HIT_ATTEMPT #1
    op/008 triggerSuggest      6.546 ms   HIT_ATTEMPT #2
    op/009 triggerSuggest      8.666 ms   MISS_ATTEMPT

    whole 9-op session span  226.296 ms   (op/001 start -> op/009 return)

Two load-bearing readings follow from these numbers alone:

1. `editor.action.triggerSuggest` RETURNS BEFORE ANY RESULT CAN
   EXIST.  Three explicit completion triggers consumed 6.5-20.7 ms
   inside a session whose total length is 226 ms -- far shorter than
   any plausible clangd initialize + index + completion round trip
   (tens to hundreds of ms).  The public API therefore returns at
   request dispatch; a result or visible boundary can never be
   derived from it by waiting, only by a boundary event the
   extension host does not receive.  This is the positive
   demonstration behind criterion (a), stronger than an appeal to
   missing documentation.
2. The probe cannot even establish THAT a completion happened.  HIT_
   ATTEMPT / MISS_ATTEMPT are labels on triggers, not on results
   (PHASE5-PROBE.md already forbids reading repetition as reuse or
   novelty as a miss).  With backend readiness UNKNOWN, the run
   produced no evidence that any candidate list was ever produced,
   let alone displayed.  A subject that cannot prove a result cannot
   supply a keypress->...->visible chain, at any sample count.

Structural limit, for the record: the LSP client stack belongs to
the clangd extension, and vscode-languageclient is not public API.
An in-extension probe cannot passively observe another extension's
LSP traffic.  This is why request/backend/result carry
NO_SUPPORTED_PASSIVE_BOUNDARY_IN_PROBE rather than a timing.

## 3. Semantics documented by the run itself (criterion b, as far as it goes)

    trigger          EXPLICIT.  editor.edit for the typing burst and
                     editor.action.triggerSuggest for the completion
                     rows.  No keystroke-driven and no idle-timer
                     triggering was exercised, so a keystroke-
                     triggered comparison is NOT licensed by this run.
    keypress/input   SCRIPTED_EDIT_NOT_PHYSICAL_INPUT.  editor.edit
                     is a buffer edit API; the probe never saw a
                     hardware key event and never will through this
                     API.
    cache state      UNKNOWN.  Not inferred from op/007 vs op/008.
    backend          clangd extension active (runner.json
                     clangDActive=true; activation marker written).
                     READINESS UNKNOWN.  stdout carries the clangd
                     extension's own "Clang Language Server is now
                     active!" line, which is an activation log, not a
                     readiness signal (PHASE5-PROBE.md: activation is
                     recorded separately from readiness).
    display-commit   NO_PUBLIC_PAINT_COMMIT_EVENT.  The extension host
                     API exposes no paint/frame-commit event.

## 4. Missing-field ledger (recorded, never guessed)

    keypress/input-commit   N/A x9, reason SCRIPTED_EDIT_NOT_PHYSICAL_INPUT
    request-emit            N/A x9, reason NO_SUPPORTED_PASSIVE_BOUNDARY_IN_PROBE
    backend-turnaround      N/A x9, reason NO_SUPPORTED_PASSIVE_BOUNDARY_IN_PROBE
    result-integrate        N/A x9, reason NO_SUPPORTED_PASSIVE_BOUNDARY_IN_PROBE
    display-commit          N/A x9, reason NO_PUBLIC_PAINT_COMMIT_EVENT
    cache state             UNKNOWN (meta row)
    backend readiness       UNKNOWN (meta row)
    complete chains         0 of 9

No field was interpolated, and no segment boundary was merged
silently (PHASE5.md section 2).

## 5. Harness findings (recorded so they are not rediscovered)

- run-verified-01 is BLOCKED, not evidence: the probe ran while the
  scratch editor was not the active editor, the run aborted with
  SCRATCH_EDITOR_REQUIRED, no trace was written, exit code 1.  The
  probe source was changed between the two runs (src:extension sha256
  dc14e334.. -> 5ee2e26..), i.e. run-01 is a superseded harness.
  Only run-verified-02 counts.
- Evidence gap: the manifest hashes the built artifact
  (out/extension.js, sha256 db32308d..) but that file is NOT archived
  and is not present in the tree, so the executed byte-sequence
  cannot be re-verified against the repository.  Source hashes
  (package.json, src/extension.ts, test-host.cjs) ARE archived and
  sufficient to rebuild.  Fix before the next probe run: copy
  out/extension.js into the run's artifacts directory.
- The offline mock test (runner/validate.test.cjs) is a software
  check only and was not counted as IDE evidence.
- Both probe runs used an exclusive-created trace in a unique output
  directory; no overwrite occurred; neither run is a CLI smoke test.

## 6. Routing

    P5-0 VSCODIUM   OUT-OF-SCOPE (public-API-only instrumentation)
    P5-1            proceeds with emacs subjects A/B/C/D only
    P5-2            external lane PARKED (no enrolled external subject);
                    the intra-emacs licensed comparison (clangd
                    backend-turnaround across A/B/C/D) is unaffected
    Rider R / R4    W6 external cross-check UNAVAILABLE -- it was
                    designed to ride on an external subject.  R4 is
                    therefore not executable as written; see
                    RIDER_R1.md section 4, which made W6 the only
                    source of a discriminating frame for R3.

One rung remains open and is NOT taken by this report.  The editor
itself documents server-trace settings (VS Code `lsp.trace.server`,
clangd extension `clangd.trace.server`, both off|messages|verbose)
that write LSP request/response records with timestamps.  If a
future probe run can read those records, then request->response
(backend-turnaround) becomes measurable for VSCODIUM in the LSP
client's own single clock domain -- which is exactly the segment
PHASE5.md section 3 nominates as the expected cleanest licensed
comparison.  Constraints if that rung is ever taken: trace verbosity
adds instrumentation I/O overhead (semantics unchanged, cost
declared); those timestamps are a different clock domain from
process.hrtime.bigint, so cross-domain subtraction stays banned and
only within-log deltas may be computed; and a log-derived backend
turnaround does NOT restore keypress/input-commit or display-commit,
so a VSCODIUM row could at most ever be labelled
backend-turnaround-only and never participate in an end-to-end
sentence.

Recommendation: proceed to P5-1 on the emacs subjects now (it does
not depend on this rung), and decide the rung separately -- it is
roughly one runner launch plus a log parser, and it is the only
thing standing between "T5 fully parked" and "T5 owns one licensed
segment".