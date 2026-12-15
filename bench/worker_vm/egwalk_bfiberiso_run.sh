#!/bin/bash
# Section 248: bfibers inside isolated VMs (internal
# completion + cross-VM resume by the main thread).
# Env: WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_bfiberiso.el" 2>/dev/null
