# H3 finish draft -- GENERATED, not the report

- complete: True
- pair verdict (fresh re-read): PAIR_VALID
- section-5 verdict: **SUPPORTED**
- DECLARED LIMITATION (contract section 2): the Treatment arm destroys undo history. It is an attribution manipulation in the T2-Q2 precedent and is NEVER a recommended configuration, a default, or a product fix.

## Arm summary

| arm | ops | windows | undo_len w1 | undo_len w40 | undo growth | type-c p50 w1 | type-c p50 w40 | growth | gcs_delta total | memlimit_kb final | load1 mean | duty pacing frac |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| control | 54607 | 40 | 2369 | 26412 | 24043 | 5.9085 | 112.399 | 19.0232 | 63225 | 57440 | 4.70925 | 1 |
| treatment | 54886 | 40 | 0 | 0 | 0 | 8.5127 | 75.711 | 8.89389 | 67144 | 56728 | 1.229 | 1 |

## Section-5 checks

- mechanism_suppressed: True
- drift_reproduced_in_control: True
- magnitude_both_legs_at_least_25pct: True
- pair_valid: True
- control_undo_grows_monotonically: True
- treatment_final_le_10pct_of_control: True
- treatment_growth_le_10pct_of_control: True
- growth_at_least_25pct_lower: True
- w40_abs_at_least_25pct_lower: True
- confounds: {"gcs_total_ratio": 1.0619849742981415, "gcs_within_band": true, "memlimit_final_ratio": 0.9876044568245126, "memlimit_within_band": true}

## Integrity

- control: ok=True windows_checked=40 max_abs_p50_diff_ms=0.0 teardown_clean=True fatal=False missing_emitted_p50=[]
- treatment: ok=True windows_checked=40 max_abs_p50_diff_ms=0.0 teardown_clean=True fatal=False missing_emitted_p50=[]

## Routing (contract section 6)

- SUPPORTED: attribution round closes; H4 not run automatically.
- R3 stays gated regardless.
