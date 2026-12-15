#!/bin/bash
# Section 303: live first-definition publication
# (defvar/defconst publish, plain sets mirror,
# pre-bound vars stay isolated, setq-first flushes
# at exit per section 284).
# Env: WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_isopublive.el" 2>/dev/null
