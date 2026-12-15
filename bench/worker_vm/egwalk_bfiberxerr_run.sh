#!/bin/bash
# Section 250: cross-VM bfiber error recovery in both
# directions (iso-created resumed in main, and vice
# versa; section 193 path in the resuming VM).
# Env: WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_bfiberxerr.el" 2>/dev/null
