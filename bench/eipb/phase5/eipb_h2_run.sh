#!/bin/bash
# EIPB H2 buffer-position sweep runner.
#
# Independent sessions, several per build, with the BUILD ORDER ROTATED
# between sessions so a host-level drift cannot align itself with one
# build.  This is the cheap form of drift-plan item G-c: sessions are
# short enough that full within-session interleaving would cost more
# rig time than it buys, so rotation between sessions is used instead,
# and the realized order is recorded for exactly that reason.
#
# Usage: eipb_h2_run.sh [sessions-per-build]
#   default 4 sessions per build, 4 builds => 16 independent sessions.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
CORE=$REPO/bench/eipb/phase5/eipb_h2_core.el
LOG=${EIPB_H2_LOG:-$REPO/bench/results/eipb_h2.log}
SESSIONS=${1:-4}
ROUNDS=${EIPB_H2_ROUNDS:-2}
BURSTS=${EIPB_H2_BURSTS:-5}
OPS=${EIPB_H2_OPS_PER_BURST:-10}
FLOOR=${EIPB_H2_FLOOR_S:-4.0}
POSITIONS=${EIPB_H2_POSITIONS:-0.01,0.25,0.5,0.75,0.99}
GRACE=${EIPB_H2_GRACE:-900}

if ! test -r "$CORE"; then
  echo "EIPB5-H2-ABORT|harness-not-readable|$CORE" >&2
  exit 2
fi

dir_of () {
  case $1 in
    A) echo "$HOME/enca-p0-a" ;;
    B) echo "$HOME/enca-p0-b" ;;
    C) echo "$HOME/enca-p0-c" ;;
    D) echo "$HOME/enca-p11" ;;
  esac
}

if [ -z "${EIPB_H2_KEEP_LOG:-}" ]; then : > "$LOG"; fi
{
  echo "EIPB5_H2_RUN_BEGIN|$(date +%s)|sessions_per_build=$SESSIONS|rounds=$ROUNDS|bursts=$BURSTS|ops_per_burst=$OPS|floor_s=$FLOOR"
  echo "EIPB5_H2_RUN_ENV|host=$(uname -srm)"
  echo "EIPB5_H2_RUN_ENV|cpu=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo)"
  echo "EIPB5_H2_RUN_ENV|git_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo n/a)"
  echo "EIPB5_H2_RUN_ENV|core_sha256=$(sha256sum "$CORE" | cut -d' ' -f1)"
  echo "EIPB5_H2_RUN_ENV|positions=$POSITIONS"
  echo "EIPB5_H2_RUN_ENV|loadavg_at_start=$(cut -d' ' -f1-3 /proc/loadavg)"
} >> "$LOG"

# One independent emacs session.  Exits non-zero on a missing build.
run_session () { # <label> <session-index>
  local label=$1 sess=$2 dir
  dir=$(dir_of "$label")
  if ! test -x "$dir/src/emacs"; then
    echo "EIPB5|$label|block|msg|session-$sess missing-build:$dir" >> "$LOG"
    return 0
  fi
  echo "EIPB5|$label|session|sess|$sess" >> "$LOG"
  TERM=xterm-256color EIPB_BUILD="$label" EIPB_LOG="$LOG" \
    EIPB_H2_SESSION="$sess" EIPB_H2_ROUNDS="$ROUNDS" \
    EIPB_H2_BURSTS="$BURSTS" EIPB_H2_OPS_PER_BURST="$OPS" \
    EIPB_H2_FLOOR_S="$FLOOR" EIPB_H2_POSITIONS="$POSITIONS" \
    timeout "$GRACE" script -qec \
    "$dir/src/emacs -nw -Q --no-site-file -l $CORE" \
    /dev/null >/dev/null 2>&1
  local rc=$?
  pkill -f "$dir/src/emacs.*eipb_h2_core" 2>/dev/null && sleep 1 || true
  if grep -aq "^EIPB5|$label|s${sess}/r.*|consistency|PASS_OPS_MATCH" "$LOG"; then
    if grep -aq "^EIPB5|$label|FATAL" "$LOG"; then
      echo "EIPB5|$label|session|status|$sess FATAL" >> "$LOG"
    else
      echo "EIPB5|$label|session|status|$sess CLEAN" >> "$LOG"
    fi
  else
    echo "EIPB5|$label|session|status|$sess NO_BLOCKS_rc=$rc" >> "$LOG"
  fi
}

# Rotation: session 1 in build order ABCD, session 2 in BCDA, and so
# on.  Every build therefore occupies a different rig slot across the
# session set, which is what the audit's position confound demands.
s=1
while [ "$s" -le "$SESSIONS" ]; do
  case $(( s % 4 )) in
    1) order="A B C D" ;;
    2) order="B C D A" ;;
    3) order="C D A B" ;;
    0) order="D A B C" ;;
  esac
  echo "EIPB5_H2_ROTATION|session=$s|order=$(echo $order | tr -d ' ')" >> "$LOG"
  for lbl in $order; do
    run_session "$lbl" "$s"
  done
  s=$(( s + 1 ))
done

echo "EIPB5_H2_RUN_DONE|$(date +%s)" >> "$LOG"
echo DONE
grep -aE 'FATAL|status\|[0-9]+ (NO_BLOCKS|FATAL)|missing-build' "$LOG" | head -10 || true