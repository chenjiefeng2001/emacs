#!/usr/bin/env python3
"""H3 post-run finisher -- one command after the formal pair ends.

Runs the two existing tools as black boxes, in order, exactly as a
human would:

  1. eipb_h3_pair.py     section 3.3 validity (fresh re-read of the
                         two raw arm logs; the runner's own verdict
                         row is cross-checked, not trusted).
  2. eipb_h3_analyze.py  section 5 decision (mechanism / magnitude /
                         confounds / integrity), --json captured.

Writes under --out-dir (default bench/results/):
  eipb_h3_pair_verdict.txt   pair tool stdout, verbatim
  eipb_h3_analysis.json      analyzer stdout, verbatim
  eipb_h3_finish.md          GENERATED DRAFT tables for
                             report/H3_RESULTS.md -- a draft, not the
                             report; a human writes the verdict prose.

Refuses to run while the pair is incomplete (no EIPB5_H3_RUN_DONE in
the runner log) unless --allow-incomplete is given (diagnosis /
smoke testing only; the draft is then headed INCOMPLETE).

This script is NOT invoked by eipb_h3_run.sh and must never run
concurrently with it beyond reading finished logs.

Exit code: 0 SUPPORTED/DISCONFIRMED, 1 UNRESOLVED (mirrors the
analyzer), 2 refused / tool failure.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
RESULTS = os.path.join(REPO, "bench", "results")
PAIR = os.path.join(HERE, "eipb_h3_pair.py")
ANALYZE = os.path.join(HERE, "eipb_h3_analyze.py")

LIMITATION = ("DECLARED LIMITATION (contract section 2): the Treatment "
              "arm destroys undo history. It is an attribution "
              "manipulation in the T2-Q2 precedent and is NEVER a "
              "recommended configuration, a default, or a product fix.")


def run_tool(tool, extra):
    proc = subprocess.run([sys.executable, tool] + extra,
                          capture_output=True, text=True)
    return proc.returncode, proc.stdout, proc.stderr


def fmt(v):
    return "n/a" if v is None else f"{v:g}" if isinstance(v, float) else str(v)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--control",
                    default=os.path.join(RESULTS, "eipb_h3_A_control.log"))
    ap.add_argument("--treatment",
                    default=os.path.join(RESULTS, "eipb_h3_A_treatment.log"))
    ap.add_argument("--runner-log",
                    default=os.path.join(RESULTS, "eipb_h3.log"))
    ap.add_argument("--out-dir", default=RESULTS)
    ap.add_argument("--allow-incomplete", action="store_true",
                    help="diagnosis/smoke only: run on partial logs")
    args = ap.parse_args(argv)

    complete = False
    if os.path.exists(args.runner_log):
        with open(args.runner_log, encoding="utf-8", errors="replace") as fh:
            complete = "EIPB5_H3_RUN_DONE" in fh.read()
    if not complete and not args.allow_incomplete:
        print("REFUSED: pair not complete (no EIPB5_H3_RUN_DONE in %s). "
              "Use --allow-incomplete only for diagnosis."
              % args.runner_log)
        return 2

    for p in (args.control, args.treatment):
        if not os.path.exists(p):
            print(f"REFUSED: arm log missing: {p}")
            return 2

    os.makedirs(args.out_dir, exist_ok=True)

    pair_rc, pair_out, pair_err = run_tool(PAIR, [args.control, args.treatment])
    if pair_err:
        print(f"pair tool stderr:\n{pair_err}", file=sys.stderr)
    with open(os.path.join(args.out_dir, "eipb_h3_pair_verdict.txt"), "w") as fh:
        fh.write(pair_out)

    ana_rc, ana_out, ana_err = run_tool(ANALYZE,
                                        [args.control, args.treatment, "--json"])
    if ana_err:
        print(f"analyzer stderr:\n{ana_err}", file=sys.stderr)
    if ana_rc not in (0, 1) or not ana_out.strip().startswith("{"):
        print(f"REFUSED: analyzer failed rc={ana_rc}\n{ana_out}\n{ana_err}")
        return 2
    with open(os.path.join(args.out_dir, "eipb_h3_analysis.json"), "w") as fh:
        fh.write(ana_out)
    res = json.loads(ana_out)

    ctl, trt = res["control"], res["treatment"]
    lines = []
    lines.append("# H3 finish draft -- GENERATED, not the report")
    lines.append("")
    lines.append(f"- complete: {complete}")
    lines.append(f"- pair verdict (fresh re-read): "
                 f"{'PAIR_VALID' if pair_rc == 0 else 'INVALID_PAIR'}")
    lines.append(f"- section-5 verdict: **{res['verdict']}**")
    lines.append(f"- {LIMITATION}")
    lines.append("")
    lines.append("## Arm summary")
    lines.append("")
    lines.append("| arm | ops | windows | undo_len w1 | undo_len w40 | "
                 "undo growth | type-c p50 w1 | type-c p50 w40 | growth | "
                 "gcs_delta total | memlimit_kb final | load1 mean | "
                 "duty pacing frac |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    for name, a in (("control", ctl), ("treatment", trt)):
        lines.append(
            f"| {name} | {fmt(a['ops'])} | {a['windows']} | "
            f"{fmt(a['undo_len_first'])} | {fmt(a['undo_len_final'])} | "
            f"{fmt(a['undo_len_growth'])} | {fmt(a['typing_p50_w1'])} | "
            f"{fmt(a['typing_p50_w40'])} | {fmt(a['typing_growth_w40_w1'])} | "
            f"{fmt(a['gcs_delta_total'])} | {fmt(a['memlimit_kb_final'])} | "
            f"{fmt(a['load1_mean'])} | {fmt(a['duty_pacing_limited_frac'])} |")
    lines.append("")
    lines.append("## Section-5 checks")
    lines.append("")
    lines.append(f"- mechanism_suppressed: {res['mechanism_suppressed']}")
    lines.append(f"- drift_reproduced_in_control: "
                 f"{res['drift_reproduced_in_control']}")
    lines.append(f"- magnitude_both_legs_at_least_25pct: "
                 f"{res['magnitude_both_legs_at_least_25pct']}")
    lines.append(f"- pair_valid: {res['pair_valid']}")
    for k, v in res["checks"].items():
        lines.append(f"- {k}: {v}")
    lines.append(f"- confounds: {json.dumps(res['confounds'])}")
    lines.append("")
    lines.append("## Integrity")
    lines.append("")
    for name in ("control", "treatment"):
        ig = res["integrity"][name]
        lines.append(f"- {name}: ok={ig['ok']} "
                     f"windows_checked={ig['windows_checked']} "
                     f"max_abs_p50_diff_ms={ig['max_abs_p50_diff_ms']} "
                     f"teardown_clean={ig['teardown_clean']} "
                     f"fatal={ig['fatal']} "
                     f"missing_emitted_p50={ig['windows_missing_emitted_p50']}")
    lines.append("")
    if res["unresolved_reasons"]:
        lines.append("## UNRESOLVED reasons")
        lines.append("")
        for r in res["unresolved_reasons"]:
            lines.append(f"- {r}")
        lines.append("")
    lines.append("## Routing (contract section 6)")
    lines.append("")
    if res["verdict"] == "SUPPORTED":
        lines.append("- SUPPORTED: attribution round closes; H4 not run "
                     "automatically.")
    elif res["verdict"] == "DISCONFIRMED":
        lines.append("- DISCONFIRMED: H4 only by a new authorization, "
                     "with a specific cache named in advance.")
    else:
        lines.append("- UNRESOLVED: if the pair is INVALID, stop here "
                     "(section 6 forbids extending to a second build); "
                     "H4 only by a new authorization.")
    lines.append("- R3 stays gated regardless.")
    lines.append("")

    draft = os.path.join(args.out_dir, "eipb_h3_finish.md")
    with open(draft, "w") as fh:
        fh.write("\n".join(lines))

    print(pair_out.strip())
    print(f"H3_FINISH|verdict={res['verdict']}|complete={complete}")
    print(f"draft: {draft}")
    print(f"raw:   {os.path.join(args.out_dir, 'eipb_h3_pair_verdict.txt')}")
    print(f"raw:   {os.path.join(args.out_dir, 'eipb_h3_analysis.json')}")
    return 0 if res["verdict"] != "UNRESOLVED" else 1


if __name__ == "__main__":
    sys.exit(main())
