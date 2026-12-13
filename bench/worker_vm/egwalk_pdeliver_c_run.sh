#!/bin/bash
# Section 67: paper delivery in C (crdt--pdeliver).
#
# Section 66's bench with the waiter loop in C.  Env:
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
  -l "$HERE/egwalk_pdeliver_c.el" 2>/dev/null
