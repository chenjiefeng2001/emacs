#!/bin/bash
# Section 44: speculative multi-buffer transactions (workspace fork).
#
# Forks K buffers by snapshot, edits them in isolated worker VMs,
# commits all-or-nothing, and checks discard/conflict arms against a
# direct-edit twin set.
#
# Env: WF_K (default 30), WF_ROUNDS (default 2),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "WF_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

WF_K=${WF_K:-30} WF_ROUNDS=${WF_ROUNDS:-2} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/workspace_fork.el" 2>/dev/null
