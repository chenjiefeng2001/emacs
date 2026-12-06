# H3 pair 1 aborted -- infrastructure death, evidence preserved
# Written 2026-12-06 after the fact.  No verdict is taken here.
# Contract: ./H3_PREREGISTRATION.md.  Launch: ./H3_IN_FLIGHT.md.

## 1. What happened

- Control arm completed and sealed: start epoch 1796556165
  (2026-12-06 19:22:45 CST), status CLEAN rc=0, teardown
  exit-clean, 40/40 windows.
- Treatment arm started epoch 1796563370 (21:22:50 CST),
  order control->treatment as rotated.
- Treatment win07 closed epoch 1796564637 (21:43:57 CST).
  The arm then died mid-win08: per-op rows exist in win08,
  but there is no win08 close block, no teardown row and no
  FATAL row.
- At 21:57:30 CST the WSL VM reported uptime 7 min: the VM
  had rebooted at ~21:50 CST, killing both the runner
  (setsid pid from launch) and the treatment emacs.  The
  harness server restart at the same moment cancelled a
  background shell with "server restarted".  setsid protects
  against wsl.exe session exit, not against VM death; no
  rig-side software failure is implicated -- the harness
  wrote intact rows up to the kill point.

## 2. Preserved evidence (copies verified by sha256)

- eipb_h3_A_treatment.log =
  eipb_h3_A_treatment_aborted_vmdeath.log
  sha256 846442afc05c2277055c59b7a2068191cd11c28a9a51b788be30
  33aac23dfb2c (aborted mid-win08, 7 closed windows)
- eipb_h3_A_control.log = eipb_h3_A_control_sealed_pair1.log
  sha256 d88383ef57076fdad82aae0edc8575cfb5a303ceabfd2805cf32
  8190464ddee7 (complete sealed arm, see H3_IN_FLIGHT.md
  interim section for its readings)
- eipb_h3.log = eipb_h3_aborted1_runner.log
  sha256 38a82b27da9eaed62df5db7f0943cd7dd741a134e6e507a994a
  3ba5c63a0010d (ends at RUN_ARM_BEGIN treatment; no status,
  no RUN_DONE, no pair rows)

## 3. Machine state of the aborted pair

Diagnostic finish run (--allow-incomplete, outputs
discarded): pair tool INVALID_PAIR (treatment ops missing --
the meta row is written at arm end, which never came);
analyzer UNRESOLVED (incomplete).  This is the designed
refusal path working: no decision was or can be taken on
this pair.  The sealed control arm remains a valid completed
arm observation; it is not half of a verdict.

## 4. Judge field bug found while diagnosing (fix separate)

eipb_h3_pair.py read_log() appended per-window
foreign_cpu_frac values and the meta
foreign_cpu_frac_run into one list and reported
foreign[0] as foreign_run -- which is the win02 window
value, since the meta row is emitted last.  On the sealed
control that prints 0.002 where the meta run value is
0.0077.  Rule 2 (window peak max) is unaffected.  The
aborted pair's INVALID verdict does not depend on this
(rule 3 ops missing already fires), and no valid pair has
ever been judged, so a recorded correction now -- same
kind and timing as the v1.1 scale corrections, thresholds
unchanged -- is the right repair before any replacement
pair is judged.  The fix commit carries before/after smoke
values on the dry-run and aborted logs.

## 5. Open decision (owner authorization required)

Nothing in the contract authorizes silently extending the
run budget after an infrastructure kill.  Options:

  A. Abort H3 here: report pair 1 UNRESOLVED-infrastructure,
     archive everything, spend no more rig time.
  B. Replacement treatment arm only (2 h): fresh hostcheck,
     arms judged by the same frozen rules against the sealed
     control; the pair is disclosed as control-pair1 +
     treatment-replacement, and the 0.15 foreign gate still
     voids it if the evening's host state moved.
  C. Fresh full pair (4 h): both arms re-run adjacently;
     the sealed control is archived as an aborted-pair
     artifact only.

Section 6's second-build rule and all thresholds are
unchanged under B and C; if the replacement/fresh pair is
INVALID, the run stops there with no further rerun without
new authorization.
