#!/bin/bash
# Section 116: persistent patch-validation service.
#
# One long-lived child Emacs validates 20 patches over a
# stdin/stdout line protocol; crash + respawn supervised.
# WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_isosvc.el" 2>/dev/null
