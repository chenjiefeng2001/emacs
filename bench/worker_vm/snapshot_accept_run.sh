#!/bin/bash
# v2.0 `buffer-snapshot' acceptance timing.  Writes WVM| rows.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
CORE=$HERE/snapshot_accept.el
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
LOG=${SA_LOG:-$REPO/bench/results/wvm_snapshot_accept.log}
SIZES=${SA_SIZES:-1000 10000 100000}
BLOCKS=${SA_BLOCKS:-100}
CALLS=${SA_CALLS:-200}
EDITS=${SA_EDITS:-100}

: > "$LOG"
{
  echo "WVM_RUN_BEGIN|$(date +%s)|kind=snapshot-accept|sizes=$SIZES|blocks=$BLOCKS|calls=$CALLS|edits=$EDITS"
  echo "WVM_RUN_ENV|host=$(uname -srm)"
  echo "WVM_RUN_ENV|git_head=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo n/a)"
  echo "WVM_RUN_ENV|binary=$EMACS"
} >> "$LOG"

SA_LOG="$LOG" SA_SIZES="$SIZES" SA_BLOCKS="$BLOCKS" SA_CALLS="$CALLS" \
  SA_EDITS="$EDITS" timeout 300 "$EMACS" -Q --batch -l "$CORE" >/dev/null 2>&1
rc=$?
echo "WVM_RUN_DONE|rc=$rc|$(date +%s)" >> "$LOG"
echo "DONE rc=$rc"
grep -a '^WVM|' "$LOG"
