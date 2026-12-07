# EIPB H3 -- results (undo-list accumulation vs long-session drift)
# Contract: ./H3_PREREGISTRATION.md (frozen 2026-09-17, v1.1).
# Pair 1 aborted by VM death; 1R aborted by VM death; pair 1R2
# = sealed control + second replacement treatment, IN FLIGHT
# as the final authorized attempt (./H3_REPLACEMENT2_AMENDMENT.md).
# PARTIAL PREFILL 2026-12-07: sealed-control values filled from
# the completed arm; treatment-dependent cells remain PENDING
# until 1R2 finishes.  Both aborted treatment attempts are
# archived evidence only (./H3_ABORTED_PAIR1.md, ./H3_ABORTED_PAIR1R.md).
# Fill completion via: python3 ../eipb_h3_finish.py
#   --runner-log bench/results/eipb_h3_replacement.log
# Raw logs are never edited.

## 0. Verdict

PENDING -- pair 1R2 (second, final-authorized replacement
treatment arm) in flight since 2026-12-07 11:10:39 CST,
launched in a foreground attached wsl session.  Pair 1 and
pair 1R both aborted by VM death (reports H3_ABORTED_PAIR1.md,
H3_ABORTED_PAIR1R.md); a third infrastructure death would
finally abort H3 as UNRESOLVED-infrastructure.  No section-5
decision exists yet.
Verdict vocabulary is the contract's: SUPPORTED / DISCONFIRMED /
UNRESOLVED, decided by eipb_h3_analyze.py under section 5.

DECLARED LIMITATION (contract section 2): the Treatment arm
destroys undo history.  It is an attribution manipulation in the
T2-Q2 precedent and is NEVER a recommended configuration, a
default, or a product fix.  This sentence is binding on every
use of the Treatment arm in this report.

## 1. Protocol provenance

Pair 1 (aborted, see H3_ABORTED_PAIR1.md): control completed
2026-12-06 19:22-21:22 CST; treatment died mid-win08 with the
WSL VM.  Pair 1R replaces only the treatment arm.

- pair-1 control: status CLEAN rc=0, teardown exit-clean,
  sha256 d88383ef57076fdad82aae0edc8575cfb5a303ceabfd2805c
  f328190464ddee7
- pair-1R replacement runner log rows (bench/results/
  eipb_h3_replacement.log): git_head 9bfc79a938eb3287eb9a1e
  baadc68a0676b2c7b6, core_sha256 987f0c28a4dca7814e9f62e88f
  15b5e787dadeaeb925821c30a7332951455f42, pair_sha256
  f71a907d2a4a0f61129ed3408a1ec2ba227ea9c6281e33f40931c576edb
  08b56 (corrected judge, commit 3f26657), control_sha256
  d88383ef... as above, loadavg_at_start 0.24 0.05 0.02,
  rotation pair=1R treatment-after-sealed-control
- 1R2 runner rows (bench/results/eipb_h3_replacement2.log):
  RUN_BEGIN epoch 1796613039, git_head 7adc6fed82739dd88028
  8c2462218928f3aceee7, core_sha256 987f0c28..., pair_sha256
  f71a907d... (corrected judge as for 1R), control_sha256
  d88383ef..., loadavg_at_start 0.31 0.17 0.09, pair=1R2
  arm-begin treatment
- 1R2 treatment status row: PENDING
- pair verdict rows (runner + fresh re-read): PENDING

## 2. Integrity

Control arm (complete):

- emitted type-c p50 recomputed from per-op rows: ok=True,
  40 windows checked, max |diff| 0.0 ms, teardown clean,
  FATAL absent
- meta ops 54607 == ops_recorded 54607, ops_consistency 1.0

Treatment arm (1R2 in flight): win01-win03 undo_len_state
NIL each window, foreign_cpu_frac win02 0.0007 / win03
0.0003 -- observations only, not decision inputs.  (The
aborted 1R attempt closed 10 windows before dying mid-
win11; its log is archived sha256 9beab932... and is not
pair data.)

## 3. Rule 1 -- mechanism (undo_len, w1 -> w40)

| arm | undo_len w1 | undo_len w40 | growth | monotonic | measure ms max |
|---|---:|---:|---:|---|---:|
| control | 2369 | 26412 | 24043 | yes (non-decreasing, plateau win38-40) | 3.1834 |
| treatment | PENDING (win01: 0/NIL) | PENDING | PENDING | PENDING | PENDING |

Suppression per the analyzer's declared operationalization
(treatment final <=10% of control final AND treatment growth
<=10% of control growth, control monotonic): PENDING
(control monotonic leg already satisfied: True).

## 4. Rule 2 -- magnitude (typing class type-c)

| arm | p50 w1 | p50 w40 | growth w40/w1 |
|---|---:|---:|---:|
| control | 5.9085 | 112.3986 | 19.0232 |
| treatment | PENDING (win01: 4.3290) | PENDING | PENDING |

- growth leg (treatment >=25% lower): PENDING
- absolute w40 leg (treatment >=25% lower): PENDING
- control drift reproduced (>=2x growth): YES, 19.0232x

## 5. Rule 3 -- confounds

| quantity | control | treatment | ratio/flag |
|---|---:|---:|---|
| foreign_cpu_frac run | 0.0077 | PENDING | gate 0.15/0.30 |
| foreign window peak | 0.0368 | PENDING | gate 0.30 |
| ops total | 54607 | PENDING | gate 10% |
| gcs_delta total | 63225 | PENDING | band [0.5, 2.0] |
| memlimit_kb final | 57440 | PENDING | band [0.67, 1.5] |
| load1 mean | 4.70925 | PENDING | LOAD1_FLAG reported |
| duty pacing fraction | 1.0 (40/40 PACING_LIMITED) | PENDING (win01 PACING_LIMITED) | reported |

## 6. Routing (contract section 6)

PENDING -- SUPPORTED closes the round (H4 not automatic);
DISCONFIRMED/UNRESOLVED -> H4 only by a new authorization;
INVALID pair 1R stops here with no further rerun (amendment).
R3 stays gated in all branches (report/DRIFT_PLAN.md section 4).
