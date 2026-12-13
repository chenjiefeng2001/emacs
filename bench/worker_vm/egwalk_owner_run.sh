#!/bin/bash
# Section 89: C-level owner_vm_/published_snap_ fields.
#
# Defaults, set/get, GC survival of the published root
# (mark_buffer tracing), invalid-value rejection, reclaim.
# Fields only -- no scheduling enforcement (global lock).
# Env: CRDT_LINES (200),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-200} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_owner.el" 2>/dev/null
