#!/bin/bash
# Section 154: cross-VM snapshot/rope sync (isolated
# worker snapshots of the main buffer after main edits).
# Env: CRDT_LINES (2000),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-2000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_vmsnap.el" 2>/dev/null
