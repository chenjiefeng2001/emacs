#!/bin/bash
# Section 65: hybrid probe (paper framework + section 48 scan).
#
# Adaptation of section 63's port with the integrate scan
# replaced; convergence across traversal orders and equality
# with the section 48 canonical result both checked.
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
  -l "$HERE/egwalk_hybrid.el" 2>/dev/null
