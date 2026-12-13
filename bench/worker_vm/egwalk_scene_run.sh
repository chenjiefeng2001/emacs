#!/bin/bash
# Section 83: frozen-frame scene layout decoupling prototype.
#
# Capture costs (bare fork vs full tuple), scene builds from
# frozen tuples (sequential vs threaded), row diff, isolation
# under live mutation.  No GPU/display backend in this env.
# Env: CRDT_FILES (4), CRDT_LINES (600),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_FILES=${CRDT_FILES:-4} CRDT_LINES=${CRDT_LINES:-600} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_scene.el" 2>/dev/null
