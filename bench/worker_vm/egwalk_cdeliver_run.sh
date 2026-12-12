#!/bin/bash
# Section 61: whole delivery loop in C (crdt--deliver).
#
# Section 60's loop with waiter-indexed arrive/apply/wake in one
# C call per seed; batch publishes happen inside that call.
# Same convergence checks against the one-shot walk.
#
# Env: CRDT_LINES (default 600), CRDT_OPS (default 1000),
#      CRDT_BATCH (default 200), WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-600} CRDT_OPS=${CRDT_OPS:-1000} \
CRDT_BATCH=${CRDT_BATCH:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_cdeliver.el" 2>/dev/null
