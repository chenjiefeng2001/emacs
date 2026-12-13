#!/bin/bash
# Section 92: buffer-publish-edits validated publish helper.
#
# First publish from live base, chained publish from the
# recorded root, bad-hunk rejection with root unchanged,
# live text untouched, GC survival.
# Env: CRDT_LINES (200),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_pubedit.el" 2>/dev/null
