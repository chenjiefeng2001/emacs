#!/bin/bash
# Section 49: waiter-indexed delivery feeding the Eg-walk.
#
# Union log delivered shuffled; ops wait in an index keyed by
# missing dependency id (no rescans).  Batches publish the §48
# walk's prefix into fork roots; an incremental-insert arm tests
# whether delivery-order application converges to the canonical
# walk result.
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
  -l "$HERE/egwalk_deliver.el" 2>/dev/null
