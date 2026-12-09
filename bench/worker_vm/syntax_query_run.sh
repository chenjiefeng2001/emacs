#!/bin/bash
# Per-call `syntax-ppss' latency on a snapshot-sized text.  Writes WVM| rows.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
CORE=$HERE/syntax_query.el
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
LOG=${SQ_LOG:-$REPO/bench/results/wvm_syntax_query.log}
LINES=${SQ_LINES:-100000}
SAMPLES=${SQ_SAMPLES:-1000}
SPAN=${SQ_SPAN:-4000}

: > "$LOG"
{
  echo "WVM_RUN_BEGIN|$(date +%s)|kind=syntax-query|lines=$LINES|samples=$SAMPLES|span=$SPAN"
  echo "WVM_RUN_ENV|host=$(uname -srm)"
  echo "WVM_RUN_ENV|git_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo n/a)"
  echo "WVM_RUN_ENV|binary=$EMACS"
} >> "$LOG"

SQ_LOG="$LOG" SQ_LINES="$LINES" SQ_SAMPLES="$SAMPLES" SQ_SPAN="$SPAN" \
  timeout 120 "$EMACS" -Q --batch -l "$CORE" >/dev/null 2>&1
rc=$?
echo "WVM_RUN_DONE|rc=$rc|$(date +%s)" >> "$LOG"
echo "DONE rc=$rc"
grep -a '^WVM|' "$LOG"
