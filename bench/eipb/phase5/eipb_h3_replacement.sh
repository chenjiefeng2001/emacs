#!/bin/bash
# EIPB H3 replacement treatment arm -- pair 1R.
#
# Runs ONLY the treatment arm (7200 s, build A) and judges it
# against the sealed pair-1 control arm.  authorized by
# report/H3_REPLACEMENT_AMENDMENT.md (2026-12-07) after the
# pair-1 treatment arm died with the WSL VM at win08
# (report/H3_ABORTED_PAIR1.md).  The standard runner
# (eipb_h3_run.sh) is intentionally untouched; this script
# mirrors its run_arm / judge_pair / log format exactly so
# eipb_h3_finish.py --runner-log <this log> works unchanged.
#
# Log lines use the EIPB5_H3_* spellings of the main runner,
# including the final EIPB5_H3_RUN_DONE row.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
CORE=$REPO/bench/eipb/phase4/eipb_soak_core.el
PAIR=$HERE/eipb_h3_pair.py
RESULTS=$REPO/bench/results
LOG=${EIPB_H3R_LOG:-$RESULTS/eipb_h3_replacement.log}
SECS=${EIPB_H3_SECS:-7200}
WIN=${EIPB_H3_WIN:-180}
GRACE=${EIPB_H3_GRACE:-$(( SECS + 900 ))}
LBL=A
DIR="$HOME/enca-p0-a"
CONTROL=$RESULTS/eipb_h3_${LBL}_control.log
TREATMENT=$RESULTS/eipb_h3_${LBL}_treatment.log

if ! test -r "$CORE"; then
  echo "EIPB5-H3-ABORT|harness-not-readable|$CORE" >&2
  exit 2
fi
if ! test -r "$PAIR"; then
  echo "EIPB5-H3-ABORT|pair-tool-not-readable|$PAIR" >&2
  exit 2
fi
if ! test -r "$CONTROL"; then
  echo "EIPB5-H3-ABORT|sealed-control-not-readable|$CONTROL" >&2
  exit 2
fi
if ! test -x "$DIR/src/emacs"; then
  echo "EIPB5-H3-ABORT|missing-build:$DIR" >&2
  exit 2
fi
mkdir -p "$RESULTS"

CLK=$(getconf CLK_TCK 2>/dev/null || echo 100)
if [ -z "${EIPB_H3R_KEEP_LOG:-}" ]; then : > "$LOG"; fi
{
  echo "EIPB5_H3_RUN_BEGIN|$(date +%s)|secs_per_arm=$SECS|win_s=$WIN|builds=$LBL|replacement=treatment-only"
  echo "EIPB5_H3_RUN_ENV|host=$(uname -srm)"
  echo "EIPB5_H3_RUN_ENV|cpu=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo)"
  echo "EIPB5_H3_RUN_ENV|nproc=$(nproc)|clk_tck=$CLK"
  echo "EIPB5_H3_RUN_ENV|git_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo n/a)"
  echo "EIPB5_H3_RUN_ENV|core_sha256=$(sha256sum "$CORE" | cut -d' ' -f1)"
  echo "EIPB5_H3_RUN_ENV|pair_sha256=$(sha256sum "$PAIR" | cut -d' ' -f1)"
  echo "EIPB5_H3_RUN_ENV|control_sha256=$(sha256sum "$CONTROL" | cut -d' ' -f1)"
  echo "EIPB5_H3_RUN_ENV|loadavg_at_start=$(cut -d' ' -f1-3 /proc/loadavg)"
} >> "$LOG"

echo "EIPB5_H3_ROTATION|pair=1R|build=$LBL|order=treatment-replacement-after-sealed-control" >> "$LOG"
echo "EIPB5_H3_RUN_ARM_BEGIN|$LBL|treatment|pair=1R|$(date +%s)|log=$TREATMENT" >> "$LOG"
: > "$TREATMENT"
TERM=xterm-256color EIPB_BUILD="$LBL" EIPB_LOG="$TREATMENT" \
  EIPB_SOAK_SECS="$SECS" EIPB_SOAK_WIN="$WIN" \
  EIPB_UNDO_ARM=treatment CLK_TCK="$CLK" \
  timeout "$GRACE" script -qec \
  "$DIR/src/emacs -nw -Q --no-site-file -l $CORE" \
  /dev/null >/dev/null 2>&1
rc=$?
pkill -f "$DIR/src/emacs.*eipb_soak_core" 2>/dev/null && sleep 1 || true
if grep -aq "^EIPB4|$LBL|teardown|msg|exit-clean" "$TREATMENT" \
   && ! grep -aq "^EIPB4|$LBL|FATAL" "$TREATMENT"; then
  echo "EIPB5_H3|$LBL|treatment|status|CLEAN|rc=$rc" >> "$LOG"
else
  echo "EIPB5_H3|$LBL|treatment|status|NO_CLEAN_TEARDOWN|rc=$rc" >> "$LOG"
fi

verdict=$(python3 "$PAIR" "$CONTROL" "$TREATMENT" 2>&1)
vrc=$?
echo "EIPB5_H3_PAIR_BEGIN|$LBL|pair=1R|$(date +%s)" >> "$LOG"
printf '%s\n' "$verdict" | sed "s/^/EIPB5_H3_PAIR|/" >> "$LOG"
if [ "$vrc" -ne 0 ]; then
  echo "EIPB5_H3_PAIR|$LBL|verdict|INVALID_PAIR" >> "$LOG"
  echo "EIPB5_H3_STOP|$LBL|reason|INVALID_PAIR|contract-6" >> "$LOG"
else
  echo "EIPB5_H3_PAIR|$LBL|verdict|PAIR_VALID" >> "$LOG"
fi

echo "EIPB5_H3_RUN_DONE|$(date +%s)" >> "$LOG"
echo DONE
grep -aE 'EIPB5_H3_PAIR\|.*verdict|EIPB5_H3_STOP|status\|' "$LOG" | head -20 || true
echo "verdicts and raw logs under: $RESULTS/eipb_h3_*"
