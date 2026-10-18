#!/usr/bin/env python3
"""H3 host-readiness probe.

Before spending EIPB_H3_SECS x 2 arms of rig time, check whether the
host is quiet enough for the pair to have a chance of passing section
3.3.  The acceptance smoke produced a pair at foreign_cpu_frac 0.606 --
61% of the whole host busy with something unrelated -- which the gate
correctly rejected.  Four hours spent now would likely buy nothing.

This samples the SAME quantities the gate uses, so the answer is
directly comparable to the 0.30 / 0.15 thresholds, but with no emacs
running: it measures the foreign load the rig would be exposed to.

Usage:
    eipb_h3_hostcheck.py [--minutes 3] [--json]

Exit code 0 means the host looks quiet enough to attempt a pair;
1 means ADVISORY -- a pair started now would probably be rejected.
This is advisory only: it samples for minutes, while an arm runs for
hours, so it cannot guarantee a clean pair.  It exists to avoid
starting a doomed 4 h run, not to certify one.
"""

from __future__ import annotations

import argparse
import json
import sys
import time

# Same scale as H3_PREREGISTRATION.md section 3.3.
FOREIGN_ABS_MAX = 0.30
FOREIGN_DIFF_MAX = 0.15


def host_snapshot():
    """(busy_jiffies, total_jiffies) from the aggregate /proc/stat line."""
    with open("/proc/stat", encoding="ascii") as fh:
        for line in fh:
            if line.startswith("cpu "):
                f = [int(x) for x in line.split()[1:]]
                total = sum(f)
                idle = f[3] + (f[4] if len(f) > 4 else 0)  # idle + iowait
                return total - idle, total
    raise RuntimeError("no aggregate cpu line in /proc/stat")


def nproc():
    try:
        with open("/proc/cpuinfo", encoding="ascii") as fh:
            return max(1, sum(1 for l in fh if l.startswith("processor")))
    except OSError:
        return 1


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--minutes", type=float, default=3.0)
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)

    n = nproc()
    samples = []
    b0, t0 = host_snapshot()
    t_start = time.time()
    l1_0 = float(open("/proc/loadavg").read().split()[0])

    while (time.time() - t_start) / 60.0 < args.minutes:
        time.sleep(min(30.0, args.minutes * 60.0 / 3.0))
        b1, t1 = host_snapshot()
        dt = t1 - t0
        if dt <= 0:
            continue
        frac = (b1 - b0) / dt
        samples.append(frac)
        print(f"  sample {len(samples):2d}  host_busy_frac={frac:.4f} "
              f"(~{frac * n:.2f} of {n} cores)  load1={open('/proc/loadavg').read().split()[0]}")
        b0, t0 = b1, t1

    l1_1 = float(open("/proc/loadavg").read().split()[0])
    if not samples:
        print("no samples collected")
        return 1
    worst = max(samples)
    mean = sum(samples) / len(samples)
    spread = worst - min(samples)
    verdict = "QUIET_ENOUGH" if (worst < FOREIGN_ABS_MAX * 0.5
                                 and spread < FOREIGN_DIFF_MAX
                                 and max(l1_0, l1_1) <= n / 2.0) else "ADVISORY"
    out = {"verdict": verdict, "nproc": n, "samples": len(samples),
           "host_busy_mean": mean, "host_busy_worst": worst,
           "spread": spread, "load1_start": l1_0, "load1_end": l1_1,
           "thresholds": {"foreign_abs_max": FOREIGN_ABS_MAX,
                          "foreign_diff_max": FOREIGN_DIFF_MAX}}
    if args.json:
        print(json.dumps(out, indent=2))
    else:
        print(f"HOST_CHECK|{verdict}|worst={worst:.4f}|mean={mean:.4f}"
              f"|spread={spread:.4f}|nproc={n}|load1={l1_0:.2f}->{l1_1:.2f}")
        if verdict != "QUIET_ENOUGH":
            print("  ADVISORY: a pair started now would probably be rejected by")
            print("  section 3.3.  This is a sample over minutes, not a guarantee")
            print("  over a 2 h arm -- it is here to avoid a doomed 4 h run.")
    return 0 if verdict == "QUIET_ENOUGH" else 1


if __name__ == "__main__":
    sys.exit(main())