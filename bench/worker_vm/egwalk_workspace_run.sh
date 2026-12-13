#!/bin/bash
# Section 82: multi-buffer workspace transactions prototype.
#
# Owner handoff protocol (focused buffer denied to worker,
# reclaim discards branch) and speculative all-or-nothing
# transactions: fork all, rename-edit branches, validate,
# commit-materialize or roll back; failure + cancel injected.
# Env: CRDT_FILES (8), CRDT_LINES (200),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_FILES=${CRDT_FILES:-8} CRDT_LINES=${CRDT_LINES:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_workspace.el" 2>/dev/null
