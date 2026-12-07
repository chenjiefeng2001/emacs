# H3 amendment 2 -- second replacement treatment arm (pair 1R2)
# Recorded 2026-12-07 BEFORE the second replacement starts.
# Incidents: ./H3_ABORTED_PAIR1.md, ./H3_ABORTED_PAIR1R.md.
# Contract: ./H3_PREREGISTRATION.md; first amendment:
# ./H3_REPLACEMENT_AMENDMENT.md.

## Authorization

Owner decision 2026-12-07: one second replacement of the
treatment arm (pair 1R2), launched with a FOREGROUND
ATTACHED wsl client instead of setsid-detached.  This is
the final replacement authorization: a third
infrastructure death aborts H3 as UNRESOLVED-
infrastructure with no further rerun.

## Why the launch method changes

Both deaths killed a setsid-detached runner with the VM
(pair 1 at win08 coincident with a harness server
restart; pair 1R at win11 with no accompanying client
restart).  The survival mechanism is not established --
pair 1 survived 2.5 h detached, so detachment per se is
not always fatal -- but an attached wsl.exe session
cannot idle-shutdown while it is open, which removes one
candidate mechanism without any host configuration edit.
Residual risk accepted and recorded: a harness/server
restart kills the attached session too, and that counts
as the abort condition above.

## What is unchanged

Arms, workload, windows, and every frozen threshold
(3.3 gates; section 5 rules; section 6 routing).  Pair
composition extends the 1R disclosure: control remains
the sealed pair-1 arm of 2026-12-06 (sha256 d88383ef...),
treatment is the 1R2 arm of 2026-12-07.  Both aborted
treatment attempts are archived and are not pair data.
Judge code is the corrected tool (commit 3f26657); the
1R2 runner log (bench/results/eipb_h3_replacement2.log)
records core/pair/control sha256 at launch.

## Pre-launch host readiness (2026-12-07)

eipb_h3_hostcheck.py 3 min at 11:06 CST, immediately
after the 1R VM reboot: QUIET_ENOUGH, host_busy worst
0.0058 (first sample, VM-boot transient), mean 0.0015,
spread 0.0053, load1 0.33 -> 0.03.  Advisory only; the
3.3 gates judge the arm itself.

## Launched (pair 1R2)

2026-12-07 11:10:39 CST (epoch 1796613039), foreground
attached wsl client running eipb_h3_replacement.sh with
EIPB_H3R_LOG=bench/results/eipb_h3_replacement2.log.
Recorded: git_head 7adc6fed..., pair_sha256 f71a907d...
(corrected judge), control_sha256 d88383ef... (sealed
pair-1 control).  ETA ~13:12 CST including judging.
The attached session is held by a background shell
process for the whole arm; a third VM/server death
aborts H3 finally (above).  On completion:
`python3 bench/eipb/phase5/eipb_h3_finish.py
--runner-log bench/results/eipb_h3_replacement2.log`.
