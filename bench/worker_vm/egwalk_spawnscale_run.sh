#!/bin/bash
# Section 168: isolated spawn cost vs BLV registry size.
# Env: CRDT_ITERS (200),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_ITERS=${CRDT_ITERS:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_spawnscale.el" 2>/dev/null
