# EIPB H3 -- results (undo-list accumulation vs long-session drift)
# Contract: ./H3_PREREGISTRATION.md (frozen 2026-09-17, v1.1).
# Pair history: pair 1 aborted (./H3_ABORTED_PAIR1.md),
# pair 1R aborted (./H3_ABORTED_PAIR1R.md), pair 1R2 judged
# (./H3_REPLACEMENT2_AMENDMENT.md).  Raw logs are never edited.

## 0. Verdict

**SUPPORTED** -- all three section-5 conditions hold for pair 1R2
(sealed pair-1 control arm + second replacement treatment arm).
Decided by eipb_h3_analyze.py on 2026-12-07; the runner's pair
verdict is PAIR_VALID and was re-read independently from the two
raw arm logs.

DECLARED LIMITATION (contract section 2): the Treatment arm
destroys undo history.  It is an attribution manipulation in the
T2-Q2 precedent and is NEVER a recommended configuration, a
default, or a product fix.  This sentence is binding on every
use of the Treatment arm in this report.

## 1. Protocol provenance (pair 1R2)

- Control: pair-1 sealed arm, 2026-12-06 19:22-21:22 CST,
  status CLEAN rc=0, teardown exit-clean, sha256
  d88383ef57076fdad82aae0edc8575cfb5a303ceabfd2805cf328190464d
  dee7 (bench/results/eipb_h3_A_control.log)
- Treatment: 1R2 replacement arm, 2026-12-07 11:10:39-12:43 CST
  (epoch 1796613039), attached-session launch, status CLEAN rc=0,
  teardown exit-clean, sha256 ed4d60540772110b49af7fc8b00ac3612e068bbc
  31e005ca0f8f7626e1921246 (bench/results/eipb_h3_A_treatment.log)
- Runner log bench/results/eipb_h3_replacement2.log (sha256
  9472bcea06263a9e66d5a56f72aea91897dfb90355dc8c75846f35434b75dfef):
  git_head 7adc6fed82739dd880288c2462218928f3aceee7, core_sha256
  987f0c28..., pair_sha256 f71a907d... (corrected judge, commit
  3f26657), control_sha256 d88383ef..., loadavg_at_start
  0.31 0.17 0.09, RUN_DONE epoch 1796620244
- Composition disclosure (binding): the arms ran ~13 h apart
  (previous evening vs next morning).  Comparability was judged
  by the frozen gates below, not assumed.
- Two aborted treatment attempts (pair 1 mid-win08, 1R
  mid-win11) are archived evidence only and are NOT pair data.
- Known cosmetic quirk: the replacement runner's rotation and
  arm-begin rows read pair=1R (formatter string); the epoch and
  log-file identity are the unambiguous 1R2 discriminators.

## 2. Integrity

- Both arms: emitted type-c p50 recomputed from per-op rows,
  40/40 windows checked, max |diff| 0.0 ms, teardown clean,
  FATAL absent
- control meta ops 54607 == ops_recorded 54607,
  ops_consistency 1.0
- treatment meta ops 54886 == ops_recorded 54886,
  ops_consistency 1.0

## 3. Rule 1 -- mechanism (undo_len, w1 -> w40)

| arm | undo_len w1 | undo_len w40 | growth | monotonic | measure ms max |
|---|---:|---:|---:|---|---:|
| control | 2369 | 26412 | 24043 | yes (non-decreasing, plateau win38-40) | 3.1834 |
| treatment | 0 | 0 | 0 | flat (NIL every window) | 0.3607 |

Suppression per the analyzer's declared operationalization
(treatment final <=10% of control final AND treatment growth
<=10% of control growth, control monotonic): **ACHIEVED**
(0 <= 10% of 26412; 0 <= 10% of 24043).

## 4. Rule 2 -- magnitude (typing class type-c)

| arm | p50 w1 | p50 w40 | growth w40/w1 |
|---|---:|---:|---:|
| control | 5.9085 | 112.3986 | 19.0232 |
| treatment | 8.5127 | 75.7110 | 8.8939 |

- growth leg (treatment >=25% lower): **PASS** -- 8.8939 vs
  19.0232 is 53.3% lower
- absolute w40 leg (treatment >=25% lower): **PASS** -- 75.711
  vs 112.399 ms is 32.6% lower
- control drift reproduced (>=2x growth): YES, 19.0232x

Note (declared, not gating): treatment w1 baseline is higher
(8.51 vs 5.91 ms), so the growth leg is the baseline-normalized
statement and the absolute w40 leg is the level statement; both
pass independently.

## 5. Rule 3 -- confounds

| quantity | control | treatment | ratio/flag |
|---|---:|---:|---|
| foreign_cpu_frac run | 0.0077 | 0.0000 | diff 0.0077, gate 0.15/0.30 PASS |
| foreign window peak | 0.0368 | 0.0357 | gate 0.30 PASS |
| ops total | 54607 | 54886 | 0.51%, gate 10% PASS |
| gcs_delta total | 63225 | 67144 | ratio 1.062, band [0.5, 2.0] PASS |
| memlimit_kb final | 57440 | 56728 | ratio 0.988, band [0.67, 1.5] PASS |
| load1 mean | 4.70925 | 1.229 | LOAD1_FLAG 3.83x (reported, NOT gating) |
| duty pacing fraction | 1.0 (40/40) | 1.0 (40/40) | reported |

load1 is flagged and non-gating by contract section 3.2: it is a
1-minute EWMA sampled at window boundaries, it describes the minute
before the measurement, and its observed distribution spans 50x on
this shared host.  The load1 means differ in the direction that
would bias AGAINST the treatment (control had higher external
load), so the flag does not explain the observed improvement away.
The binding load gates (foreign fractions) pass.

## 6. Routing (contract section 6)

H3 SUPPORTED: the attribution round closes.  H4 is not run
automatically.  R3 stays gated (report/DRIFT_PLAN.md section 4).

The finding is scoped to the harness workload: the Treatment arm
changes what the session does (undo history destroyed between
cycles), so this attributes the drift to undo-list accumulation
in the T4 workload as much as to the editor (DRIFT_PLAN.md H3
note).  It licenses no product configuration and no runtime
change.
