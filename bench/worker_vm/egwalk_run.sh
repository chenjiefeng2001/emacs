#!/bin/bash
# Section 48: Eg-walker-style merge (left+right origins) vs RGA sibling order.
#
# Ops now carry right origins captured at insert time.  Merge walks
# events in canonical causal order, skipping concurrent inserts
# whose right origin lies beyond the new item's own.  Scenario S5
# is the interleaving case sibling order gets wrong.
#
# Env: CRDT_LINES (default 600), CRDT_OPS (default 1000),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-600} CRDT_OPS=${CRDT_OPS:-1000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_publish.el" 2>/dev/null
