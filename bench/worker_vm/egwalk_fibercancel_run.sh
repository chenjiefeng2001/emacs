#!/bin/bash
# Section 145: group-cancel latency of the C fiber
# scheduler (cancel cell checked before every step).
# Env: CRDT_FILES (8), CRDT_LINES (200), CRDT_ROUNDS (20),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_FILES=${CRDT_FILES:-8} CRDT_LINES=${CRDT_LINES:-200} \
  CRDT_ROUNDS=${CRDT_ROUNDS:-20} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_fibercancel.el" 2>/dev/null
