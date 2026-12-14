#!/bin/bash
# Section 150: isolation spawn costs (plain thread vs
# isolated VM thread vs subprocess).
# Env: CRDT_ITERS (200), CRDT_PROCS (20),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_ITERS=${CRDT_ITERS:-200} CRDT_PROCS=${CRDT_PROCS:-20} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_spawncost.el" 2>/dev/null
