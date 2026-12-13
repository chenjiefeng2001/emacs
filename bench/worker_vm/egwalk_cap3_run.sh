#!/bin/bash
# Section 96: capability gates on remaining CRDT entry points.
#
# publish-gated: walk-merge-sorted, publish-runs,
# repair-insert, publish-batch.  deliver-gated: deliver,
# egwalk-replay, egwalk-replay-items.  Nil caps = open.
# WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_cap3.el" 2>/dev/null
