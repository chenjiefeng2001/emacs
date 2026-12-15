#!/bin/bash
# Section 246: process cap mask publish side
# (set-buffer-owner-vm gated; env publish vs deliver,
# main + isolated thread probes in restricted child).
# Env: WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_isocapmaskpub.el" 2>/dev/null
