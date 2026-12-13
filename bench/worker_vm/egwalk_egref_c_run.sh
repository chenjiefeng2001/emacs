#!/bin/bash
# Section 64: Eg-walker reference replay, C substrate.
#
# Section 63's bench plus crdt--egwalk-replay checked byte-equal
# against the Elisp port on every traversal order, timed
# separately.  See egwalk_egref_run.sh for env.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-600} CRDT_OPS=${CRDT_OPS:-1000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_egref_c.el" 2>/dev/null
