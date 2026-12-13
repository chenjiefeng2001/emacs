#!/bin/bash
# Section 66: paper-semantics delivery (adopted canonical).
#
# Shuffled waiter-indexed delivery over paper ops; batch
# publish via C replay-items + publish runs.  Env:
# CRDT_LINES (600), CRDT_OPS (1000/replica), CRDT_BATCH (200),
# WVM_EMACS (default ~/emacs-worker/src/emacs).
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
  -l "$HERE/egwalk_pdeliver.el" 2>/dev/null
