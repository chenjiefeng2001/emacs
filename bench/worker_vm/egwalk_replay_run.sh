#!/bin/bash
# Section 57: deterministic replay of a recorded delivery.
#
# Each seed runs the section 53 delivery twice with recording;
# the per-batch (applied . sha256-of-published-text) sequences
# must be identical, and both runs converge to the one-shot walk.
#
# Env: CRDT_LINES (default 600), CRDT_OPS (default 1000),
#      CRDT_BATCH (default 200), WVM_EMACS (default ~/emacs-worker/src/emacs).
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
  -l "$HERE/egwalk_replay.el" 2>/dev/null
