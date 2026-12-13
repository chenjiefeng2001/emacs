#!/bin/bash
# Section 78: watermark GC simulation.
#
# Dual-peer exchange (section 74) with stable-frontier
# pruning every 5 rounds: common delivered prefix folds
# into a new base snapshot, remaining ops renumbered.
# CRDT_EXPORT / CRDT_EXPORT_ONESHOT enable the bun check
# (shadow full oplog exported; oneshot from pruned replay).
# Env: CRDT_LINES (60), CRDT_OPS (100 total edits),
#      CRDT_BATCH (200), WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-60} CRDT_OPS=${CRDT_OPS:-100} \
CRDT_BATCH=${CRDT_BATCH:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_watermark.el" 2>/dev/null
