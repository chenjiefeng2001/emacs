# EIPB H3 -- results (undo-list accumulation vs long-session drift)
# SKELETON written 2026-12-06 BEFORE the formal pair finished --
# structure and frozen questions only, no measured H3 byte yet.
# Contract: ./H3_PREREGISTRATION.md (frozen 2026-09-17, v1.1).
# Launch record: ./H3_IN_FLIGHT.md.
# Fill procedure: python3 ../eipb_h3_finish.py  (pair re-read +
# section-5 analyzer; draft tables in bench/results/eipb_h3_finish.md,
# then human verdict prose here).  Raw logs are never edited.

## 0. Verdict

PENDING -- formal pair in flight (launched 2026-12-06 19:22 CST,
build A, control then treatment, 7200 s/arm).
Verdict vocabulary is the contract's: SUPPORTED / DISCONFIRMED /
UNRESOLVED, decided by eipb_h3_analyze.py under section 5.

DECLARED LIMITATION (contract section 2): the Treatment arm
destroys undo history.  It is an attribution manipulation in the
T2-Q2 precedent and is NEVER a recommended configuration, a
default, or a product fix.  This sentence is binding on every
use of the Treatment arm in this report.

## 1. Protocol provenance (fill from bench/results/eipb_h3.log)

- git_head, core_sha256, pair_sha256: PENDING
- arm order realized (rotation row): PENDING
- per-arm status rows (CLEAN / NO_CLEAN_TEARDOWN): PENDING
- pair verdict row (runner) + fresh re-read (pair tool): PENDING

## 2. Integrity

- emitted type-c p50 recomputed from per-op rows, max |diff| ms,
  per arm; windows checked; teardown clean; FATAL absent: PENDING
- ops == ops_recorded (harness self-check, meta): PENDING

## 3. Rule 1 -- mechanism (undo_len, w1 -> w40)

| arm | undo_len w1 | undo_len w40 | growth | monotonic | measure ms max |
|---|---:|---:|---:|---|---:|
| control | PENDING | PENDING | PENDING | PENDING | PENDING |
| treatment | PENDING | PENDING | PENDING | PENDING | PENDING |

Suppression per the analyzer's declared operationalization
(treatment final <=10% of control final AND treatment growth
<=10% of control growth, control monotonic): PENDING

## 4. Rule 2 -- magnitude (typing class type-c)

| arm | p50 w1 | p50 w40 | growth w40/w1 |
|---|---:|---:|---:|
| control | PENDING | PENDING | PENDING |
| treatment | PENDING | PENDING | PENDING |

- growth leg (treatment >=25% lower): PENDING
- absolute w40 leg (treatment >=25% lower): PENDING
- control drift reproduced (>=2x growth): PENDING

## 5. Rule 3 -- confounds

| quantity | control | treatment | ratio/flag |
|---|---:|---:|---|
| foreign_cpu_frac run | PENDING | PENDING | gate 0.15/0.30 |
| ops total | PENDING | PENDING | gate 10% |
| gcs_delta total | PENDING | PENDING | band [0.5, 2.0] |
| memlimit_kb final | PENDING | PENDING | band [0.67, 1.5] |
| load1 mean | PENDING | PENDING | LOAD1_FLAG reported |
| duty pacing fraction | PENDING | PENDING | reported |

## 6. Routing (contract section 6)

PENDING -- SUPPORTED closes the round (H4 not automatic);
DISCONFIRMED/UNRESOLVED -> H4 only by a new authorization;
INVALID first pair already stopped the runner.  R3 stays gated
in all branches (report/DRIFT_PLAN.md section 4).
