#!/bin/bash
# Section 84: structured concurrency + capability sandbox
# + module patch contract prototypes (Elisp discipline;
# no C enforcement, no process/Wasm isolation claimed).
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
  -l "$HERE/egwalk_scope.el" 2>/dev/null
