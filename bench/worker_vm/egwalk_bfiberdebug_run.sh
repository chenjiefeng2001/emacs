#!/bin/bash
# Section 208: bfiber debugger-hook interaction.
# One process per scenario (debugger entry gate fires
# at most once per batch process).
# Env: WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

SCEN=A taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_bfiberdebug.el" 2>/dev/null
SCEN=B taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_bfiberdebug.el" 2>/dev/null
