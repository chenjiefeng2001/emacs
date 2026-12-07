# H3 pair 1R aborted -- second VM death (amendment stop)
# Written 2026-12-07.  No verdict is taken here.
# Contract/amendment: ./H3_PREREGISTRATION.md,
# ./H3_REPLACEMENT_AMENDMENT.md.  Pair-1 incident:
# ./H3_ABORTED_PAIR1.md.

## 1. What happened

- Replacement treatment arm launched 2026-12-07
  10:27:58 CST (epoch 1796610478), hostcheck
  QUIET_ENOUGH minutes before.
- win10 closed epoch 1796612288 (10:58:08 CST).
  The arm died during win11 (last row:
  win11/gcpause/op/014017).  No win11 close
  block, no teardown, no FATAL.
- At 11:05:29 CST the WSL VM reported uptime
  0 min: the VM had rebooted again, killing the
  setsid runner and emacs.  Death window:
  10:58-11:05 CST.  No harness-client restart
  accompanied this one; the mechanism is not
  established (idle-VM shutdown and host restart
  are both consistent with the observation, and
  the two deaths differ: pair 1 coincided with a
  harness server restart, this one did not).

## 2. Preserved evidence (sha256-verified copies)

- eipb_h3_A_treatment.log =
  eipb_h3_A_treatment_aborted1R_vmdeath.log
  sha256 9beab9325b422829bbbbe53632027194fb0eee
  4e8d37278eb22009c8640cf256 (10 closed windows,
  died mid-win11)
- eipb_h3_replacement.log =
  eipb_h3_replacement_aborted1R_runner.log
  sha256 2b3cfd6d1a2c5e36678e77960457d2988aa1ac
  1e098ec0c3a2a388736961d4e9 (ends at
  RUN_ARM_BEGIN; no status, no RUN_DONE)

## 3. Machine state

Diagnostic finish (--allow-incomplete --runner-log
replacement log, outputs discarded): pair INVALID
(treatment ops/foreign run meta missing; LOAD1_FLAG
on partial data is meaningless and reported only),
analyzer UNRESOLVED-incomplete.  Control foreign
peak (complete arm) 0.0368, treatment partial peak
0.0009 -- observations only.  No decision taken.

## 4. Contract consequence

The 1R amendment stated: a second infrastructure
death aborts the pair with no second replacement
without new authorization.  That condition is met.
H3 therefore stands UNRESOLVED-infrastructure as of
2026-12-07 unless the owner authorizes otherwise.
The sealed control arm and both partial treatment
attempts remain archived evidence; the H3 question
itself is neither supported nor disconfirmed.
