#!/bin/bash
# EIPB Phase 5 P5-1 runner: one tty emacs session per build, frozen
# segment harness, block order shuffled once per run (PHASE5.md
# section 2: "Multi-subject rig days use randomized order").
#
# Usage: eipb_p5_run.sh [blocks] [mode] [age-secs]
#   blocks  default 4            (A,B,C,D -- the enrolled emacs subjects)
#   mode    default suite        (suite | agepair)
#   age     default 7200         (only used by mode=agepair; this is
#                                 contract row W6: identical cells
#                                 re-run inside ONE session at t0 and
#                                 t+age)
#
# Sidecar RSS sampling every 60 s into bench/results/eipb_t51_rss.csv,
# same convention as the P4.1/P4.2 runners.
#
# EIPB_P51_ORDER overrides the shuffled order with an explicit list
# (smoke runs pin one build that way); the order actually used is
# always written to the log as EIPB5_ORDER.
# EIPB_P5_SCALE shrinks op counts for smoke runs only; the harness then
# labels the log SCALED-RUN-NOT-MATRIX-EVIDENCE.
#
# Rig state (uptime, load) is emitted per pass by the harness itself;
# this runner additionally records host CPU model, kernel and the
# repo git HEAD at run start, so a log can never be read without its
# rig context.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)      # HERE = <repo>/bench/eipb/phase5
CORE=$REPO/bench/eipb/phase5/eipb_p5_core.el
LOG=${EIPB_P51_LOG:-$REPO/bench/results/eipb_t51.log}
RSS=${EIPB_P51_RSS:-$REPO/bench/results/eipb_t51_rss.csv}
BLOCKS=${1:-4}
MODE=${2:-suite}
AGE=${3:-7200}
SCALE=${EIPB_P5_SCALE:-1}
# suite runs need minutes, agepair runs need the whole age plus slack.
# A wrong path or a missing harness must fail HERE, not leave an empty
# emacs sitting at a prompt until the grace period expires.
if [ "$MODE" = suite ]; then DEFAULT_GRACE=600; else DEFAULT_GRACE=$(( AGE + 900 )); fi
GRACE=${EIPB_P51_GRACE:-$DEFAULT_GRACE}

if ! test -r "$CORE"; then
  echo "EIPB5_RUN_ABORT|harness-not-readable|$CORE" >&2
  exit 2
fi

: > "$LOG"
: > "$RSS"

{
  echo "EIPB5_RUN_BEGIN|$(date +%s)|blocks=$BLOCKS|mode=$MODE|age=$AGE|scale=$SCALE"
  echo "EIPB5_RUN_ENV|host=$(uname -srm)"
  echo "EIPB5_RUN_ENV|cpu=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo)"
  echo "EIPB5_RUN_ENV|nproc=$(nproc)"
  echo "EIPB5_RUN_ENV|git_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo n/a)"
  echo "EIPB5_RUN_ENV|core_sha256=$(sha256sum "$CORE" 2>/dev/null | cut -d' ' -f1)"
  echo "EIPB5_RUN_ENV|loadavg_at_start=$(cut -d' ' -f1-3 /proc/loadavg)"
  echo "EIPB5_RUN_ENV|uptime_at_start=$(cut -d' ' -f1 /proc/uptime)"
} >> "$LOG"

dir_of () {
  case $1 in
    A) echo "$HOME/enca-p0-a" ;;
    B) echo "$HOME/enca-p0-b" ;;
    C) echo "$HOME/enca-p0-c" ;;
    D) echo "$HOME/enca-p11" ;;
  esac
}

run_block () { # <label>
  local label=$1 dir epid rc before after
  dir=$(dir_of "$label")
  if ! test -x "$dir/src/emacs"; then
    echo "EIPB5|$label|block|msg|missing-build:$dir" >> "$LOG"
    return 0
  fi
  before=$(grep -ac "^EIPB5|$label|" "$LOG" || true)
  {
    echo "EIPB5|$label|block|begin|$(date +%s)"
    echo "EIPB5|$label|block|dir|$dir"
    echo "EIPB5|$label|block|emacs_version|$("$dir/src/emacs" --batch -Q --no-site-file --eval '(princ emacs-version)' 2>/dev/null)"
  } >> "$LOG"
  TERM=xterm-256color EIPB_BUILD=$label EIPB_LOG=$LOG \
    EIPB_P5_MODE=$MODE EIPB_P5_AGE=$AGE EIPB_P5_SCALE=$SCALE \
    timeout "$GRACE" script -qec \
    "$dir/src/emacs -nw -Q --no-site-file -l $CORE" \
    /dev/null >/dev/null 2>&1 &
  local spid=$!
  # wait for the harness pid row, then sample RSS every 60 s
  sleep 20
  epid=$(awk -F'|' -v b=$label '$1=="EIPB5" && $2==b && $3=="meta" && $4=="emacs_pid"{v=$5} END{print v}' "$LOG")
  epid=${epid%%.*}   # defensive int-cast (pid must never be a float)
  if test -z "$epid" || ! kill -0 "$epid" 2>/dev/null; then
    # Match the emacs process itself, never the timeout/script wrapper
    # (its command line contains the emacs path too).
    epid=$(for p in $(pgrep -x emacs 2>/dev/null); do
             if tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null |
                grep -q eipb_p5_core; then echo "$p"; fi
           done | sed -n 1p)
  fi
  echo "EIPB5|$label|block|rss_pid|$epid" >> "$LOG"
  while kill -0 "$spid" 2>/dev/null; do
    if test -n "$epid" && kill -0 "$epid" 2>/dev/null; then
      rss=$(ps -o rss= -p "$epid" 2>/dev/null | tr -d ' ')
      test -n "$rss" && echo "$label,$(date +%s),$rss" >> "$RSS"
    fi
    sleep 60
  done
  wait "$spid"; rc=$?
  # orphan insurance: a timed-out session can leave emacs spinning and
  # contaminate every later block (97% CPU observed in the P4.1 smoke)
  pkill -f "$dir/src/emacs.*eipb_p5_core" 2>/dev/null && sleep 2 || true
  after=$(grep -ac "^EIPB5|$label|" "$LOG" || true)
  if grep -aq "^EIPB5|$label|teardown|msg|exit-clean" "$LOG"; then
    echo "EIPB5|$label|teardown|status|clean" >> "$LOG"
  else
    echo "EIPB5|$label|teardown|status|HANG_OR_CRASH_rc=$rc" >> "$LOG"
  fi
  echo "EIPB5|$label|block|end_lines|$(( after - before ))" >> "$LOG"
}

# shuf emits one label per line; collapse to one line so EIPB5_ORDER is
# a single well-formed row (a multi-line order splits into stray lines
# that are not valid wire rows).
order=${EIPB_P51_ORDER:-$(shuf -e A B C D | tr '\n' ' ')}
echo "EIPB5_ORDER|$(echo $order)" >> "$LOG"
count=0
for lbl in $order; do
  count=$(( count + 1 ))
  test "$count" -gt "$BLOCKS" && break
  run_block "$lbl"
done
echo "EIPB5_RUN_DONE|$(date +%s)" >> "$LOG"
echo DONE
grep -a 'FATAL\|HANG\|CELL ERROR\|CAPF_ERROR\|missing-build' "$LOG" | head -20 || true