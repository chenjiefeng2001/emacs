#!/bin/bash
# Section 55: Merkle leaf-hash handshake over snapshot ropes.
#
# Fork-root edits vs copy-seeded edits: count leaves whose hash is
# absent from the base set and the char volume sync would move.
#
# Env: MSK_LINES (default 600), WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "MSK_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

MSK_LINES=${MSK_LINES:-600} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/merkle_sync.el" 2>/dev/null
