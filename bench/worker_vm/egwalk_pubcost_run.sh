#!/bin/bash
# Section 266: buffer-publish-edits locality cost
# (1 localized hunk vs ~200 spread hunks vs chained).
# Env: CRDT_FILES (8), CRDT_LINES (2000),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_FILES=${CRDT_FILES:-8} CRDT_LINES=${CRDT_LINES:-2000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_pubcost.el" 2>/dev/null
