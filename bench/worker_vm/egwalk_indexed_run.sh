#!/bin/bash
# Section 50: indexed-sequence walk + incremental convergence probe.
#
# The walk's scan becomes pointer steps over an id->cell indexed
# list (same canonical result, measured against section 48's
# merge).  The probe enumerates every causal linear extension of
# the S5 interleaving ops under three tie rules.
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
  -l "$HERE/egwalk_indexed.el" 2>/dev/null
