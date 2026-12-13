#!/bin/bash
# Section 76: per-character burst baseline (RLE investigation).
#
# Inserts are bursts of 1-8 single-char ops; delivery via
# crdt--pdeliver checked against the oneshot replay.
# CRDT_EXPORT / CRDT_EXPORT_ONESHOT enable the bun check.
# Env: CRDT_LINES (600), CRDT_OPS (1000 burst steps/replica),
#      CRDT_BATCH (200), WVM_EMACS (default ~/emacs-worker/src/emacs).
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
  -l "$HERE/egwalk_burst.el" 2>/dev/null
