#!/bin/bash
# Section 53: waiter-indexed delivery with C-walk batch feeding.
#
# Section 51's loop with batch merges delegated to the section 52
# C primitive.  Same convergence checks against the one-shot walk.
#
# Env: CRDT_LINES (default 600), CRDT_OPS (default 1000),
#      CRDT_BATCH (default 200), WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-600} CRDT_OPS=${CRDT_OPS:-1000} \
CRDT_BATCH=${CRDT_BATCH:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_cfeed.el" 2>/dev/null
