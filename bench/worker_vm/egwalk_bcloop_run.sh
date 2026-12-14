#!/bin/bash
# Section 173: bytecode loop/call costs (interpreted vs
# compiled) as switch-budget inputs for bytecode fibers.
# Env: CRDT_N (2000000),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_N=${CRDT_N:-2000000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_bcloop.el" 2>/dev/null
