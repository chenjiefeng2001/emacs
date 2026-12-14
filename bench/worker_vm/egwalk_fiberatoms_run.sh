#!/bin/bash
# Section 157: CPS atom cost slope (us per extra atom
# per yield segment).
# Env: CRDT_STEPS (20000),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_STEPS=${CRDT_STEPS:-20000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_fiberatoms.el" 2>/dev/null
