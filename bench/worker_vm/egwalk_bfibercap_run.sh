#!/bin/bash
# Section 213: bfiber registry cap (64) scaling --
# create cost and forced-GC root-scan cost vs live
# fibers, overflow error, create/free churn.
# Env: WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_bfibercap.el" 2>/dev/null
