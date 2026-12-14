#!/bin/bash
# Section 151: isolated-VM pool reuse (channel round-trip
# per task vs spawn-per-task in section 150).
# Env: CRDT_POOL (8), CRDT_TASKS (200), CRDT_LINES (200),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_POOL=${CRDT_POOL:-8} CRDT_TASKS=${CRDT_TASKS:-200} \
  CRDT_LINES=${CRDT_LINES:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_vmpool.el" 2>/dev/null
