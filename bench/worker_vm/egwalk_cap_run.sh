#!/bin/bash
# Section 94: per-VM capability masks in C.
#
# crdt-vm-capabilities (per-VM DEFVAR_LISP): nil =
# unrestricted; non-nil whitelist gates publish/deliver.
# Isolated thread VM inherits then owns its slot.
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
  -l "$HERE/egwalk_cap.el" 2>/dev/null
