#!/bin/bash
# Section 74: dual-peer exchange simulation.
#
# Two peers edit from delivered views, exchange random halves
# of pending ops per round; per-round rope closure checked
# (pdeliver snapshot vs replay text over known ops).
# CRDT_EXPORT=<tsv> CRDT_EXPORT_ONESHOT=<txt> enable the bun
# cross-check (egwalk_bun_ref.ts).
# Env: CRDT_LINES (60), CRDT_OPS (100 total edits), CRDT_BATCH
# (200), WVM_EMACS (default ~/emacs-worker/src/emacs).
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
  -l "$HERE/egwalk_dualpeer.el" 2>/dev/null
