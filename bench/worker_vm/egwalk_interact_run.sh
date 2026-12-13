#!/bin/bash
# Section 79: interaction semantics on a live buffer.
#
# Dual-peer exchange (section 74) with watermark pruning
# (section 78); each round peer A's new view is folded
# into a snapshot lineage (buffer-snapshot-replace),
# hunks are derived production-style via
# buffer-snapshot-diff-hunks and applied to a live UI
# buffer, checking point/marker relocation, undo
# isolation, and dirty-range computation.
# CRDT_EXPORT / CRDT_EXPORT_ONESHOT enable the bun check.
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
  -l "$HERE/egwalk_interact.el" 2>/dev/null
