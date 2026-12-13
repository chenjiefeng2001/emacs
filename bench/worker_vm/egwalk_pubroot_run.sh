#!/bin/bash
# Section 91: buffer-snapshot returns the published root
# (forked) when recorded, live text otherwise.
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
  -l "$HERE/egwalk_pubroot.el" 2>/dev/null
