#!/bin/bash
# Section 87: error-path allocation leak probe.
#
# 100 quit-injected pdeliver + replay calls each; VmRSS
# before/after.  Flat delta expected (MPS build reclaims
# transiently regardless; the fix makes freeing
# deterministic on all builds).
# WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_leak.el" 2>/dev/null
