#!/bin/bash
# Section 69: paper delivery with effect-index streaming.
#
# Section 67's bench; publish emits effect ops onto the rope
# during replay.  Env: CRDT_LINES (600), CRDT_OPS (1000/replica),
# CRDT_BATCH (200), WVM_EMACS (default ~/emacs-worker/src/emacs).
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
  -l "$HERE/egwalk_pstream.el" 2>/dev/null
