#!/bin/bash
# Section 185: bytecode-fiber cancellation latency
# (body-side cell check per hunk; compare section 122).
# Env: CRDT_FILES (8), CRDT_LINES (200), CRDT_ROUNDS (30),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_FILES=${CRDT_FILES:-8} CRDT_LINES=${CRDT_LINES:-200} \
  CRDT_ROUNDS=${CRDT_ROUNDS:-30} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_bfiberlat.el" 2>/dev/null
