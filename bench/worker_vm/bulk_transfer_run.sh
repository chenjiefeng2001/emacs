#!/bin/bash
# Same-session old-vs-new benchmark for the syntax-property carry.
#
# Contract: WORKER_VM.md sections 13 and 15.  Correctness is checked by
# carry_props_check.el; this script only measures capture and apply time
# for the original Lisp implementation, the C implementation, and the
# parser-side table install, on the same buffer in the same process.
#
# Env: WVM_EMACS, BT_LINES (default 20000), BT_ROUNDS (default 5),
#      BT_LOG (default bench/results/wvm_bulk_transfer.log).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
LOG=${BT_LOG:-$REPO/bench/results/wvm_bulk_transfer.log}

if [ ! -x "$EMACS" ]; then
  echo "bulk_transfer: no emacs at $EMACS" >&2
  exit 2
fi

: > "$LOG"
BT_LOG="$LOG" BT_LINES="${BT_LINES:-20000}" BT_ROUNDS="${BT_ROUNDS:-5}" \
  "$EMACS" -Q --batch -l "$HERE/bulk_transfer_bench.el"
rc=$?
echo "log=$LOG rc=$rc"
exit $rc
