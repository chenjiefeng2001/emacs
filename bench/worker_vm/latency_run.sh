#!/bin/bash
# worker-VM idle-latency stress runner.
#
# Usage: latency_run.sh [mode|all] [workers] [duration-secs] [chunk-secs] [period-secs]
#   mode: none | coop | hog | all        (default all)
#   duration-secs is an integer (the timeout is derived from it).
#   period-secs defaults to 0.05: the metric is timer due-time lateness,
#   and periods at or below the host select granularity (a 10 ms jiffy
#   under WSL2) can lock into a double-jiffy mode.  50 ms keeps the
#   measurement floor low.
#
# Runs inside a pty (`script -qec ... emacs -nw`) because the metric is
# the event loop's timer wakeup latency, which needs a real waiting
# event loop.  Writes one log with WVM| rows; see latency_core.el.
#
# Contract: WORKER_VM.md section 8 (P99 < 16 ms, nearest-rank p99).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
CORE=$HERE/latency_core.el
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
LOG=${WVM_LOG:-$REPO/bench/results/wvm_latency.log}
MODE=${1:-all}
WORKERS=${2:-4}
DURATION=${3:-6}
CHUNK=${4:-0.002}
PERIOD=${5:-0.05}
ISOLATED=${WVM_ISOLATED:-1}
YIELD_GAP=${WVM_YIELD_GAP:-0}   # milliseconds

if ! test -r "$CORE"; then
  echo "WVM_RUN_ABORT|harness-not-readable|$CORE" >&2
  exit 2
fi
if ! test -x "$EMACS"; then
  echo "WVM_RUN_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

: > "$LOG"
{
  echo "WVM_RUN_BEGIN|$(date +%s)|mode=$MODE|workers=$WORKERS|duration=$DURATION|chunk=$CHUNK|period=$PERIOD|isolated=$ISOLATED|yield_gap_ms=$YIELD_GAP"
  echo "WVM_RUN_ENV|host=$(uname -srm)"
  echo "WVM_RUN_ENV|cpu=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo)"
  echo "WVM_RUN_ENV|nproc=$(nproc)"
  echo "WVM_RUN_ENV|git_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo n/a)"
  echo "WVM_RUN_ENV|binary=$EMACS"
  echo "WVM_RUN_ENV|loadavg_at_start=$(cut -d' ' -f1-3 /proc/loadavg)"
  echo "WVM_RUN_ENV|version=$("$EMACS" --batch -Q --no-site-file --eval '(princ emacs-version)' 2>/dev/null)"
} >> "$LOG"

run_mode () {
  local mode=$1 before after rc
  before=$(grep -ac '^WVM|' "$LOG" || true)
  echo "WVM_BLOCK|$mode|begin|$(date +%s)" >> "$LOG"
  TERM=xterm-256color \
    WVM_BUILD="${WVM_BUILD:-worker-vm}" WVM_LOG="$LOG" WVM_MODE="$mode" \
    WVM_WORKERS="$WORKERS" WVM_DURATION="$DURATION" WVM_CHUNK="$CHUNK" \
    WVM_PERIOD="$PERIOD" WVM_ISOLATED="$ISOLATED" WVM_YIELD_GAP="$YIELD_GAP" \
    WVM_RAW="${WVM_RAW:-}" \
    timeout $(( DURATION + 60 )) script -qec \
    "$EMACS -nw -Q --no-site-file -l $CORE" \
    /dev/null >/dev/null 2>&1
  rc=$?
  after=$(grep -ac '^WVM|' "$LOG" || true)
  echo "WVM_BLOCK|$mode|end|$(date +%s)|rc=$rc|rows=$(( after - before ))" >> "$LOG"
}

if [ "$MODE" = all ]; then
  for m in none coop hog; do run_mode "$m"; done
else
  run_mode "$MODE"
fi

echo "WVM_RUN_DONE|$(date +%s)" >> "$LOG"
echo DONE
grep -a 'WVM_RUN_ABORT' "$LOG" && exit 1 || true
