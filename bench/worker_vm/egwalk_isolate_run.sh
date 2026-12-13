#!/bin/bash
# Section 113: subprocess-isolated patch validation.
#
# Untrusted patch producers run in a child Emacs process;
# parent watchdog kills runaway children at a deadline.
# WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_isolate.el" 2>/dev/null
