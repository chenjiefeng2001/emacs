#!/bin/bash
# Section 166: empty-step cost, Elisp vs C scheduler
# (isolates the Ffuncall wrapper from CPS work atoms).
# Env: CRDT_STEPS (20000), CRDT_FILES (8),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_STEPS=${CRDT_STEPS:-20000} CRDT_FILES=${CRDT_FILES:-8} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_fiberempty.el" 2>/dev/null
