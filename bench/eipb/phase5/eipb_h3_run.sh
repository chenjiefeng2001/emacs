#!/bin/bash
# EIPB H3 runner -- paired Control/Treatment long-soak experiment.
#
# Implements the execution frozen in
# phase5/report/H3_PREREGISTRATION.md sections 3.3, 5 and 6.  One build
# first; each build runs both arms, each arm in its own independent
# emacs session with its own log, and the pair is then judged by
# eipb_h3_pair.py, which applies the frozen thresholds.
#
# Arm order is ROTATED between pairs, so a host-level drift that grows
# during the evening cannot align itself with one arm.  The realized
# order is written to the run log for exactly that reason.
#
# Cost: EIPB_H3_SECS per arm, default 7200 (2 h) => 4 h for the first
# build.  Set EIPB_H3_SECS small for a dry run.
#
# Usage: eipb_h3_run.sh
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
CORE=$REPO/bench/eipb/phase4/eipb_soak_core.el
PAIR=$HERE/eipb_h3_pair.py
RESULTS=$REPO/bench/results
LOG=${EIPB_H3_LOG:-$RESULTS/eipb_h3.log}
SECS=${EIPB_H3_SECS:-7200}
WIN=${EIPB_H3_WIN:-180}
GRACE=${EIPB_H3_GRACE:-$(( SECS + 900 ))}
BUILDS=${EIPB_H3_BUILDS:-A}

if ! test -r "$CORE"; then
  echo "EIPB5-H3-ABORT|harness-not-readable|$CORE" >&2
  exit 2
fi
if ! test -r "$PAIR"; then
  echo "EIPB5-H3-ABORT|pair-tool-not-readable|$PAIR" >&2
  exit 2
fi
mkdir -p "$RESULTS"

CLK=$(getconf CLK_TCK 2>/dev/null || echo 100)
dir_of () {
  case $1 in
    A) echo "$HOME/enca-p0-a" ;;
    B) echo "$HOME/enca-p0-b" ;;
    C) echo "$HOME/enca-p0-c" ;;
    D) echo "$HOME/enca-p11" ;;
  esac
}

if [ -z "${EIPB_H3_KEEP_LOG:-}" ]; then : > "$LOG"; fi
{
  echo "EIPB5_H3_RUN_BEGIN|$(date +%s)|secs_per_arm=$SECS|win_s=$WIN|builds=$BUILDS"
  echo "EIPB5_H3_RUN_ENV|host=$(uname -srm)"
  echo "EIPB5_H3_RUN_ENV|cpu=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo)"
  echo "EIPB5_H3_RUN_ENV|nproc=$(nproc)|clk_tck=$CLK"
  echo "EIPB5_H3_RUN_ENV|git_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo n/a)"
  echo "EIPB5_H3_RUN_ENV|core_sha256=$(sha256sum "$CORE" | cut -d' ' -f1)"
  echo "EIPB5_H3_RUN_ENV|pair_sha256=$(sha256sum "$PAIR" | cut -d' ' -f1)"
  echo "EIPB5_H3_RUN_ENV|loadavg_at_start=$(cut -d' ' -f1-3 /proc/loadavg)"
} >> "$LOG"

# One arm: one independent emacs session, own log.  control never
# touches buffer-undo-list; treatment clears it between cycles.
run_arm () { # <build-label> <arm> <pair-index>
  local label=$1 arm=$2 pidx=$3 dir out rc
  dir=$(dir_of "$label")
  out=$RESULTS/eipb_h3_${label}_${arm}.log
  if ! test -x "$dir/src/emacs"; then
    echo "EIPB5_H3|$label|$arm|block|msg|missing-build:$dir" >> "$LOG"
    return 0
  fi
  : > "$out"
  echo "EIPB5_H3_RUN_ARM_BEGIN|$label|$arm|pair=$pidx|$(date +%s)|log=$out" >> "$LOG"
  TERM=xterm-256color EIPB_BUILD="$label" EIPB_LOG="$out" \
    EIPB_SOAK_SECS="$SECS" EIPB_SOAK_WIN="$WIN" \
    EIPB_UNDO_ARM="$arm" CLK_TCK="$CLK" \
    timeout "$GRACE" script -qec \
    "$dir/src/emacs -nw -Q --no-site-file -l $CORE" \
    /dev/null >/dev/null 2>&1
  rc=$?
  pkill -f "$dir/src/emacs.*eipb_soak_core" 2>/dev/null && sleep 1 || true
  if grep -aq "^EIPB4|$label|teardown|msg|exit-clean" "$out" \
     && ! grep -aq "^EIPB4|$label|FATAL" "$out"; then
    echo "EIPB5_H3|$label|$arm|status|CLEAN|rc=$rc" >> "$LOG"
  else
    echo "EIPB5_H3|$label|$arm|status|NO_CLEAN_TEARDOWN|rc=$rc" >> "$LOG"
  fi
}

# Judge one pair with the frozen rules.  A gating failure stops the run
# per section 6: the contract forbids extending past an INVALID first
# pair, so a second build must not start on a bad pair.
judge_pair () { # <build-label> <pair-index>
  local label=$1 pidx=$2
  local ctl=$RESULTS/eipb_h3_${label}_control.log
  local trt=$RESULTS/eipb_h3_${label}_treatment.log
  local verdict rc
  verdict=$(python3 "$PAIR" "$ctl" "$trt" 2>&1)
  rc=$?
  echo "EIPB5_H3_PAIR_BEGIN|$label|pair=$pidx|$(date +%s)" >> "$LOG"
  printf '%s\n' "$verdict" | sed "s/^/EIPB5_H3_PAIR|/" >> "$LOG"
  if [ "$rc" -ne 0 ]; then
    echo "EIPB5_H3_PAIR|$label|verdict|INVALID_PAIR" >> "$LOG"
    echo "EIPB5_H3_STOP|$label|reason|INVALID_PAIR|contract-6" >> "$LOG"
    return 1
  fi
  echo "EIPB5_H3_PAIR|$label|verdict|PAIR_VALID" >> "$LOG"
  return 0
}

pidx=0
for lbl in $BUILDS; do
  pidx=$(( pidx + 1 ))
  # Rotate arm order between pairs so host drift cannot align with an arm.
  if [ $(( pidx % 2 )) -eq 1 ]; then order="control treatment"; else order="treatment control"; fi
  echo "EIPB5_H3_ROTATION|pair=$pidx|build=$lbl|order=$(echo $order | tr -d ' ')" >> "$LOG"
  for arm in $order; do
    run_arm "$lbl" "$arm" "$pidx"
  done
  if ! judge_pair "$lbl" "$pidx"; then
    echo "STOPPED: first pair INVALID; contract section 6 forbids extending." >&2
    break
  fi
done

echo "EIPB5_H3_RUN_DONE|$(date +%s)" >> "$LOG"
echo DONE
grep -aE 'EIPB5_H3_PAIR\|.*verdict|EIPB5_H3_STOP|status\|' "$LOG" | head -20 || true
echo "verdicts and raw logs under: $RESULTS/eipb_h3_*"