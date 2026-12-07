# H3 amendment -- replacement treatment arm (pair 1R)
# Recorded 2026-12-07 BEFORE the replacement arm starts.
# Incident: ./H3_ABORTED_PAIR1.md.  Contract: ./H3_PREREGISTRATION.md.

## Authorization

Owner decision 2026-12-07: option B -- re-execute ONLY the
treatment arm, once, and judge it against the sealed pair-1
control arm.  No other arm is re-run; no second build starts.

## What is unchanged

- Arms, workload, pacing, window structure: unchanged.
- All frozen thresholds: 3.3 gates (0.15 / 0.30 / 10%,
  LOAD1_FLAG reported) and section 5 decision rules
  unchanged.  The >=25% both-legs magnitude rule stands.
- Section 6 routing: if pair 1R is INVALID, stop and report;
  no further rerun without new authorization.  If the VM
  dies again mid-arm, the pair aborts as infrastructure --
  no second replacement without new authorization.

## Pair 1R composition (disclosure, binding on the report)

- Control: pair-1 sealed arm, 2026-12-06 19:22-21:22 CST,
  status CLEAN rc=0, sha256 d88383ef57076fdad82aae0edc8575
  cf327190464ddee7 (bench/results/eipb_h3_A_control.log,
  copy eipb_h3_A_control_sealed_pair1.log).
- Treatment: replacement arm, 2026-12-07, fresh 7200 s
  session written to bench/results/eipb_h3_A_treatment.log
  by ../eipb_h3_replacement.sh.  The aborted attempt
  (mid-win08, sha256 846442af...) is archived separately
  and is NOT part of pair 1R.
- The arms are ~13 h apart rather than adjacent.  That gap
  is disclosed, not hidden: comparability is not assumed,
  it is judged by the frozen foreign-cpu gates (control run
  0.0077 already recorded; rule 1 voids the pair if the
  replacement's run foreign differs by >0.15).

## Judge correction included

Pair-tool fix 3f26657 (foreign_run is the meta run value,
not win02) is in effect for pair 1R judging.  The
replacement runner log records the new pair sha256; the
aborted runner log recorded 5e3370e1... for the old code.
Thresholds are identical; only the selected field changed,
recorded in H3_ABORTED_PAIR1.md section 4.

## Pre-launch host readiness (2026-12-07)

eipb_h3_hostcheck.py 3 min at 10:22 CST: verdict
QUIET_ENOUGH, host_busy worst 0.00140, mean 0.00041,
spread 0.00123, load1 0.24 -> 0.01 (thresholds 0.30/0.15).
Advisory only, as always: the 3.3 gates judge the arm itself.

## Launched

2026-12-07 10:27:58 CST (epoch 1796610478) via setsid,
bench/results/eipb_h3_replacement.log.  Recorded provenance:
git_head 9bfc79a938eb3287eb9a1ebaadc68a0676b2c7b6, core
987f0c28..., pair f71a907d... (the corrected judge),
control d88383ef... (sealed pair-1).  ETA ~12:30 CST
including judging.  Persistence across separate wsl.exe
sessions verified after launch (emacs alive, treatment log
appending).  On completion:
`python3 bench/eipb/phase5/eipb_h3_finish.py --runner-log
bench/results/eipb_h3_replacement.log`, then fill
H3_RESULTS.md as pair 1R with the composition disclosure
above.
