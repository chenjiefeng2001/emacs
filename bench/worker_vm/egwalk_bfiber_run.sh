#!/bin/bash
# Section 180: bytecode fiber prototype (private bc
# arenas, dispatch-loop yield, GC-stressed resumes).
# Env: CRDT_STEPS (10000),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_STEPS=${CRDT_STEPS:-10000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_bfiber.el" 2>/dev/null
