#!/bin/bash
# Section 56: subtree Merkle sync sizing (fork vs copy-seed).
#
# Env: MSK_LINES (default 6000), WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "MSK_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

MSK_LINES=${MSK_LINES:-6000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/merkle_tree.el" 2>/dev/null
