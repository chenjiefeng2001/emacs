#!/bin/bash
# Section 52: C walk (crdt--walk-merge-sorted) vs Elisp indexed walk.
#
# Same op set, three merges in one process: section 48 list walk,
# section 50 indexed Elisp walk, section 52 C walk.  The C result
# must be byte-identical to the indexed walk's.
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
  -l "$HERE/egwalk_c.el" 2>/dev/null
