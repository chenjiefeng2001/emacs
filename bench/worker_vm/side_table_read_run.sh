#!/bin/bash
# Same-session A/B for the text-property read API over the parser-side
# syntax table.
#
# Contract: WORKER_VM.md sections 15 and 16.  Correctness is checked by
# the ERT test
# buffer-snapshot-apply-syntax-properties-read-api-matches-intervals;
# this script only measures read time on two buffers carrying the same
# properties, one in the parser-side table and one in the interval tree.
#
# Env: WVM_EMACS, ST_LINES (default 20000), ST_ROUNDS (default 5),
#      ST_LOG (default bench/results/wvm_side_table_read.log).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
LOG=${ST_LOG:-$REPO/bench/results/wvm_side_table_read.log}

if [ ! -x "$EMACS" ]; then
  echo "side_table_read: no emacs at $EMACS" >&2
  exit 2
fi

: > "$LOG"
ST_LOG="$LOG" ST_LINES="${ST_LINES:-20000}" ST_ROUNDS="${ST_ROUNDS:-5}" \
  "$EMACS" -Q --batch -l "$HERE/side_table_read_bench.el"
rc=$?
echo "log=$LOG rc=$rc"
exit $rc
