#!/bin/bash
# Section 80: streaming protocol + adversarial 4-peer test.
#
# Four peers, partial gossip, partition rounds 5-9, heal,
# transport duplicates, generic watermark pruning; then
# batch sweep, reversed arrival, per-publish checkpoints,
# duplicate-order delivery against the C pdeliver.
# CRDT_EXPORT / CRDT_EXPORT_ONESHOT enable the bun check
# (agent-generic parent counts, section 80 format).
# Env: CRDT_LINES (60), CRDT_OPS (400 total edits),
#      CRDT_BATCH (200), WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-60} CRDT_OPS=${CRDT_OPS:-400} \
CRDT_BATCH=${CRDT_BATCH:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_stream.el" 2>/dev/null
