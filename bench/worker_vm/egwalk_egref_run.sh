#!/bin/bash
# Section 63: Eg-walker reference replay (EuroSys 2025 algorithm).
#
# Elisp port of josephg/eg-walker-reference: retreat/advance
# replay in any topological order.  S5 checked against the
# TypeScript reference result; randomized workloads checked
# for order-independent convergence.
#
# Env: CRDT_LINES (default 600), CRDT_OPS (default 1000),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-600} CRDT_OPS=${CRDT_OPS:-1000} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_egref.el" 2>/dev/null
