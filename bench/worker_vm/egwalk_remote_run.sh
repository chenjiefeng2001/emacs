#!/bin/bash
# Section 85: scene delta protocol + Merkle sync sizing.
#
# Loopback simulation: client scene maintained by row patches
# (asserted equal every frame, byte accounting vs full
# frames); Merkle transfer sizing for 1-line / 10-line /
# rename-all remote branches.  No network implemented.
# Env: CRDT_LINES (600),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-600} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_remote.el" 2>/dev/null
