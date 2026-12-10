#!/bin/bash
# Worker-VM stage-3 consumer bench: snapshot + isolated syntax parse.
#
# Writes WVM| rows to SS_LOG.  Runs under a pty because the UI metric is
# the event loop's timer wakeup lateness; see syntax_snapshot.el.
#
# Contract: WORKER_VM.md section 10.  The full 100k-line parse is reported,
# not used as a pass/fail gate; the UI timer gate remains p99 < 16 ms.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
CORE=$HERE/syntax_snapshot.el
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
LOG=${SS_LOG:-$REPO/bench/results/wvm_syntax_snapshot.log}
LINES=${SS_LINES:-100000}
MODE=${SS_MODE:-consumer}
PERIOD=${SS_PERIOD:-0.05}
INSERT_CHUNK=${SS_INSERT_CHUNK:-10000}
PARSE_CHUNK=${SS_PARSE_CHUNK:-2000}
YIELD_GAP=${SS_YIELD_GAP:-0}
UI_TIMER=${SS_UI_TIMER:-1}
IGC_PAUSE=${SS_IGC_PAUSE:-}
CARRY_PROPS=${SS_CARRY_PROPS:-0}
NO_PROPERTIZE=${SS_NO_PROPERTIZE:-0}
PLAIN_PARSE=${SS_PLAIN_PARSE:-0}
APPLY_BATCH=${SS_APPLY_BATCH:-100}
SKIP_PARSE=${SS_SKIP_PARSE:-0}
LOOKUP_OFF=${SS_LOOKUP_OFF:-0}
TEXT=${SS_TEXT:-plain}
RAW_TABLE=${SS_RAW_TABLE:-0}
WIRE=${SS_WIRE:-0}

if ! test -r "$CORE"; then
  echo "SS_RUN_ABORT|harness-not-readable|$CORE" >&2
  exit 2
fi
if ! test -x "$EMACS"; then
  echo "SS_RUN_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

: > "$LOG"
{
  echo "WVM_RUN_BEGIN|$(date +%s)|kind=syntax-snapshot|mode=$MODE|text=$TEXT|lines=$LINES|period=$PERIOD|insert_chunk=$INSERT_CHUNK|parse_chunk=$PARSE_CHUNK|yield_gap_ms=$YIELD_GAP|ui_timer=$UI_TIMER|carry_props=$CARRY_PROPS|raw_table=$RAW_TABLE|wire=$WIRE|apply_batch=$APPLY_BATCH|skip_parse=$SKIP_PARSE|lookup_off=$LOOKUP_OFF|no_propertize=$NO_PROPERTIZE|plain_parse=$PLAIN_PARSE"
  echo "WVM_RUN_ENV|host=$(uname -srm)"
  echo "WVM_RUN_ENV|cpu=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo)"
  echo "WVM_RUN_ENV|nproc=$(nproc)"
  echo "WVM_RUN_ENV|git_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo n/a)"
  echo "WVM_RUN_ENV|binary=$EMACS"
  echo "WVM_RUN_ENV|loadavg_at_start=$(cut -d' ' -f1-3 /proc/loadavg)"
} >> "$LOG"

TERM=xterm-256color \
  SS_LOG="$LOG" SS_MODE="$MODE" SS_LINES="$LINES" SS_PERIOD="$PERIOD" \
  SS_INSERT_CHUNK="$INSERT_CHUNK" SS_PARSE_CHUNK="$PARSE_CHUNK" \
  SS_YIELD_GAP="$YIELD_GAP" SS_UI_TIMER="$UI_TIMER" SS_IGC_PAUSE="$IGC_PAUSE" \
  SS_CARRY_PROPS="$CARRY_PROPS" SS_NO_PROPERTIZE="$NO_PROPERTIZE" \
  SS_APPLY_BATCH="$APPLY_BATCH" SS_TEXT="$TEXT" SS_PLAIN_PARSE="$PLAIN_PARSE" \
  SS_SKIP_PARSE="$SKIP_PARSE" SS_LOOKUP_OFF="$LOOKUP_OFF" \
  SS_RAW_TABLE="$RAW_TABLE" SS_WIRE="$WIRE" \
  timeout 300 script -qec "$EMACS -nw -Q --no-site-file -l $CORE" \
  /dev/null >/dev/null 2>&1
rc=$?
echo "WVM_RUN_DONE|rc=$rc|$(date +%s)" >> "$LOG"
echo "DONE rc=$rc"
grep -a '^WVM|' "$LOG"
