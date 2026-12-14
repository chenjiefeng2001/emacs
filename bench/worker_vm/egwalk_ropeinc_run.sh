#!/bin/bash
# Section 123: incremental rope maintenance costs
# (cold rebuild / warm fork / edit+snapshot / fragmentation).
# Env: CRDT_ITERS (2000),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_ITERS=${CRDT_ITERS:-2000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_ropeinc.el" 2>/dev/null
