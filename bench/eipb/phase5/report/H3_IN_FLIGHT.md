# H3 in flight -- formal pair launched 2026-12-06
# Pre-registration: H3_PREREGISTRATION.md (frozen 2026-09-17, v1.1).
# Tooling commits: 998001f (G1/G2 + pair judge), 40c86a2 (runner +
# hostcheck), 34ac519 (section-5 decision analyzer).

## Launched

- 2026-12-06 19:22 CST (epoch 1796556165), build A only, pair 1.
- Arm order: control, then treatment (runner rotation for pair 1).
- 7200 s per arm, 180 s windows (40 windows/arm), grace 8100 s/arm.
- ETA ~23:25 CST same day (4 h + pair judging).
- Launcher: `setsid bash eipb_h3_run.sh </dev/null` from WSL, per the
  recorded lesson that a bare nohup job dies with the wsl.exe session
  (bench/REPORT.md, phase-2 postmortem item).  Persistence across
  separate wsl.exe client sessions verified after launch (runner and
  emacs processes alive, control log appending in win01).
- Provenance recorded by the runner in bench/results/eipb_h3.log:
  git_head 34ac519ada98f92badf195ad3b3cf710a77ed9ed,
  core_sha256 987f0c28a4dca7814e9f62e88f15b5e787dadeaeb925821c30a7332951455f42,
  pair_sha256 5e3370e1d14c6c332d2efef16b41daf7ba619238ddaee52289907dca577ddcfd,
  nproc 20, clk_tck 100, loadavg at start 0.43 0.22 0.08.

## Host readiness before launch (both QUIET_ENOUGH)

- 3 min probe: host_busy worst 0.00043, mean 0.00033, load1 0.44->0.02.
- 1 min pre-launch probe: host_busy worst 0.00098, mean 0.00058,
  load1 1.28->0.47.
- Thresholds are 0.30 absolute / 0.15 spread: three orders below.

## Logs

- bench/results/eipb_h3.log              runner events + pair verdict
- bench/results/eipb_h3_A_control.log    arm 1 raw (overwrites dry run)
- bench/results/eipb_h3_A_treatment.log  arm 2 raw
- bench/results/eipb_h3_launch.log       runner stdout (setsid output)

The 70 s dry-run pair was archived before launch as
eipb_h3_dryrun70s_A_{control,treatment}.log (committed in 34ac519);
the runner overwrites the eipb_h3_A_*.log names by design.

## What the next session must do when it finishes

1. Confirm `EIPB5_H3_RUN_DONE` in eipb_h3.log, both arms
   `status|CLEAN`, and the pair verdict row.  If the pair is INVALID
   the runner has already stopped per contract section 6 -- report
   it invalid with raw data intact; do NOT extend to a second build.
2. Re-read the verdict independently from the two raw arm logs:
   `python3 bench/eipb/phase5/eipb_h3_pair.py <control> <treatment>`.
3. Apply the section 5 decision rules:
   `python3 bench/eipb/phase5/eipb_h3_analyze.py <control> <treatment>`
   (mechanism observable, both >=25% legs, confounds; exit 1 =
   UNRESOLVED with reasons printed).
4. Write bench/eipb/phase5/report/H3_RESULTS.md: undo_len first/final
   per arm (mechanism), type-c p50 w1/w40 + growth per arm (both
   magnitude legs with percentages), confound table (foreign run +
   window peak, ops, gcs_delta totals, memlimit_kb final, load1 mean
   + LOAD1_FLAG if any, duty fractions), integrity cross-checks.
   Any report of the Treatment arm MUST carry the contract section 2
   sentence: it destroys undo history, is an attribution
   manipulation, NEVER a recommended configuration.
5. Archive raw logs (`git add -f bench/results/eipb_h3_A_*.log
   bench/results/eipb_h3.log`), update EIPB.md section 6, commit
   results separately from tooling, per project pattern.
6. Routing after the verdict, per contract section 6: SUPPORTED
   closes the attribution round (H4 not automatic); DISCONFIRMED or
   UNRESOLVED -> H4 only by a new authorization.  R3 stays gated.

## Interim sealed-arm observations (2026-12-06, treatment win07)

Read-only, recorded while treatment is still running.  These are
NOT decision inputs -- the contract decides at w40 after both
arms finish.  Recorded so the sealed control arm's readings have
a timestamped provenance separate from the final verdict.

Control arm SEALED (status CLEAN rc=0, teardown exit-clean):

- ops (meta) 54607; foreign_cpu_frac_run 0.0077 (gate 0.30)
- type-c p50: win01 5.9085 ms -> win40 112.3986 ms, growth 19.02x
  (drift reproduced in control; cf. T4 build A ~19x)
- undo_len: win01 2369 -> win40 26412, non-decreasing in all
  40 windows (plateau at 26412 across win38-win40)
- win40: consistency PASS_OPS_MATCH, duty PACING_LIMITED,
  gcs_delta 792, memlimit_kb 57440, load1 sample 5.01
- integrity (analyzer recompute, diagnostic run): ok=True,
  40 windows checked, max |p50 diff| 0.0 ms, teardown clean

Treatment arm interim (arm still running, win07 closed):

- win01 undo_len 0, state NIL (suppression operating);
  measure cost 0.24 ms
- foreign_cpu_frac windows win02-win07: max 0.0178 (gate 0.30)
- type-c p50 win07 23.6132 vs control win07 26.1252 (~10%
  lower at win07) -- recorded as an observation only; the
  contract's magnitude legs are w40/w1 growth and absolute
  w40, neither of which exists yet.  No verdict inference.
