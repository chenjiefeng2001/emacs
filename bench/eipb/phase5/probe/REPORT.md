# P5-0 closure record -- VSCODIUM public-API probe route

Status: **CLOSED -- OUT-OF-SCOPE for the public-API probe route.**
Closure date: 2026-09-17.  Contract: ../../phase5/PHASE5.md section 1
(P5-0 feasibility gate) and ./PHASE5-PROBE.md.
Detailed verdict annex: ../report/P5_0_VSCODIUM.md (same evidence,
read for the full per-criterion ledger and the harness findings).
This file is the closure record: what was verified, what was not, what
is decided, and what would have to change to reopen.

Subject as recorded on the wire: `VSCODIUM` (not VS Code).
Host: win32 10.0.29667 x64, i7-12700H, VSCodium 1.126.0, clangd 19.1.0,
llvm-vs-code-extensions.vscode-clangd 0.6.0, git HEAD 102a8504130.

## 1. The nine verified operations

Both runs used the runner-created scratch `probe.cpp` only; no user
editor, no user profile read or write, no user file touched.  Nine
scripted operations executed against one isolated VSCODIUM instance
(`--user-data-dir` / `--extensions-dir` under a throwaway scratch dir):

| op | action | prefix | trigger | raw trace |
|---|---|---|---|---|
| op/001..006 | STEADY | f, fo, foo, foob, fooba, foobar | `editor.edit` | run-verified-02/artifacts/trace.eipb |
| op/007 | HIT_ATTEMPT | fo | `editor.action.triggerSuggest` | same |
| op/008 | HIT_ATTEMPT | fo | `editor.action.triggerSuggest` | same |
| op/009 | MISS_ATTEMPT | nov | `editor.action.triggerSuggest` | same |

run-verified-01 is BLOCKED (superseded harness, `SCRATCH_EDITOR_REQUIRED`,
no trace written, exit 1) and is not evidence.  Only
run-verified-02 counts: 9/9 operations, exclusive-created trace, no
overwrite, `probe|result|DONE`, activation marker written separately
from readiness.

## 2. Evidence that all five target boundaries are N/A

All five contract segments were emitted for all nine ops as N/A with a
field-specific reason -- 45 N/A rows plus their reasons:

| boundary | rows | reason recorded |
|---|---:|---|
| keypress / input-commit | 9 | `SCRIPTED_EDIT_NOT_PHYSICAL_INPUT` |
| request-emit | 9 | `NO_SUPPORTED_PASSIVE_BOUNDARY_IN_PROBE` |
| backend-turnaround | 9 | `NO_SUPPORTED_PASSIVE_BOUNDARY_IN_PROBE` |
| result-integrate | 9 | `NO_SUPPORTED_PASSIVE_BOUNDARY_IN_PROBE` |
| display-commit | 9 | `NO_PUBLIC_PAINT_COMMIT_EVENT` |

Nothing was interpolated and no boundary was merged silently.

## 3. Why completeChains = 0 -- the actual cause

Not "documentation was missing".  Two measured facts:

1. **The public API returns at request dispatch.**  The three explicit
   completion triggers consumed 6.5-20.7 ms inside a session whose
   entire span, op/001 start to op/009 return, is **226.296 ms**.  That
   is far shorter than any plausible clangd initialize + index +
   completion round trip, so `triggerSuggest` demonstrably returns
   before a result can exist.  No amount of waiting produces a
   result/visible boundary.
2. **The LSP client stack is structurally invisible.**  It belongs to
   the clangd extension and `vscode-languageclient` is not public API,
   so an in-extension probe cannot passively observe another
   extension's LSP traffic.  Hence request/backend/result have no
   passive boundary at all.

A consequence worth stating separately: because the window is 226 ms,
the probe cannot even establish that **any** completion result ever
existed.  HIT_ATTEMPT / MISS_ATTEMPT label triggers, not results; cache
state and backend readiness are UNKNOWN in the trace.  A subject that
cannot prove a result cannot supply a complete chain at any sample
count.

## 4. Decision

**The public-API probe route is OUT-OF-SCOPE.**  Per PHASE5.md section
1, failure on exit criterion (a) means no comparative sentence may ever
involve this subject on this instrumentation, and the external lane of
P5-2 is parked.  Recorded as a negative product, to contract.

## 5. What was NOT done

- **The external IDE performance matrix was NOT started.**  No external
  IDE performance comparison exists or is implied by this closure.
- **No internal-implementation comparison** was produced or attempted.
- **No runtime change** was made to the ENCA tree, to Emacs, or to the
  probe harness during the closure.  The probe is a Node/TypeScript
  harness under `bench/`.

## 6. Re-evaluation condition

This route is reconsidered only if a **new, verifiable observation
capability** appears -- i.e. a documented, supported boundary that
exposes input-commit or display-commit in the extension host, or a
supported editor-side trace whose timestamps can be tied to the same
session.  Candidate already on record, not taken: the editor's own
server-trace settings (`lsp.trace.server`, `clangd.trace.server`),
whose timestamps live in a different clock domain than
`process.hrtime.bigint`, so only within-log request->response deltas
would be usable, and which would at best yield a
backend-turnaround-only row -- never an end-to-end sentence.  Absent
that, the subject stays excluded and no re-run is warranted.

## 7. Repository validation run at closure

Run to confirm the tree is clean and that closing the probe changed no
runtime.  The five configurations below are the repo's own native ENCA
gate; the source lists were taken from `test/enca/Makefile`, which is
the authoritative list.

| configuration | result |
|---|---|
| `-O1 -Wall -Wextra -Werror` | **BUILD FAIL** (see finding V2) |
| `-O2 -Wall -Wextra -Werror` | **BUILD FAIL** (same finding) |
| ASan + LSan | builds, 108/108 suites ok, **exit 1 on leaks** (finding V3) |
| UBSan (`-fno-sanitize-recover=all`) | **PASS** -- 34198 checks, 0 failures |
| TSan | **PASS** -- 34198 checks, 0 failures |

Compiler: gcc 13.3.0 (this host has no clang; the Makefile's clang
`-std=c23` was rendered as `-std=gnu11`, the standard its own
`gcc-check` target uses).  Raw logs, archived:
bench/eipb/closure-validation/ (README there carries the exact
commands).

Findings, all pre-existing and all outside `bench/`; none is introduced
by the EIPB work, whose five commits touch only `bench/` (the single
other path any of them touched is `SESSION_HANDOFF.md`, in the earlier
Rider-R1 commit, not a runtime or test file):

- **V1 -- the CI workflow cannot link.**  `.github/workflows/enca-linux.yml`
  hardcodes its own copy of the ENCA/test source lists and omits 6 ENCA
  sources (`completion/completion.c`, `completion/cache.c`,
  `lsp/jsonrpc.c`, `lsp/transport.c`, `lsp/session.c`, `wake/wake.c`) and
  7 test files (`test_wake.c`, `test_completion.c`, `test_lsp.c`,
  `test_ctpath.c`, `test_evs5.c`, `test_ctcache.c`, `test_dstate.c`),
  all of which `test/enca/main.c` references.  Every CI job that builds
  `enca_tests` therefore fails at link with undefined
  `run_test_dstate` and friends.  Minimal fix: make the workflow consume
  the Makefile lists (or update the copy).  Not applied here: it is
  outside the closure scope and is a change to CI config.
- **V2 -- latent -Werror break in a file CI no longer compiles.**
  `src/enca/lsp/transport.c:27` has an unused parameter
  `suggested_bytes`, fatal under `-Werror`.  CI does not see it because
  V1 removed that file from the build.  Minimal fix: mark the parameter
  unused or use it.  Not applied: that is a runtime-source change.
- **V3 -- runtime-side leak in the scheduler result path.**  ASan/LSan
  reports 46204 bytes in 443 allocations across 18 records, dominated by
  `sched_make_result` (src/enca/scheduler/scheduler.c:124) and
  `node_drop` (scheduler.c:150) reached via `enca_sched_submit`
  (scheduler.c:230) from `run_test_sched_exec` / `x_shutdown` in
  `test/enca/test_scheduler.c`.  This is ENCA runtime, not test harness
  and not the LSP/completion/wake code.  Not fixed here (runtime frozen).

V2 and V3 are the two concrete, reproducible things worth a decision.
Neither blocks the EIPB evidence chain, which contains no ENCA runtime
claim: every EIPB result in this repo is an observation about the
measured editor under a frozen runtime.

## 8. Provenance of the measured evidence

    probe/run-verified-01/    BLOCKED, superseded harness, not evidence
    probe/run-verified-02/    the executed run (manifest, trace.eipb,
                              activation.json, runner.json, stdout,
                              stderr)
    ../report/P5_0_VSCODIUM.md  detailed verdict (criteria (a)-(c),
                              missing-field ledger, harness findings)