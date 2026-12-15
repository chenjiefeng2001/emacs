#!/bin/bash
# Section 241: isolated-VM first-load defvar boundary
# (one process per scenario; load state is global).
# Env: WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

SCEN=iso-first taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_isofirstload.el" 2>/dev/null
SCEN=main-first taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_isofirstload.el" 2>/dev/null
