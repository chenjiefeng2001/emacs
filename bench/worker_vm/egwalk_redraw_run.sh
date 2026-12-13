#!/bin/bash
# Section 81: snapshot publishing + redraw throttle prototype.
#
# Sequential effect stream folded into a snapshot lineage;
# live buffer driven per-effect (A), throttled-sequential
# (B), or throttled-materialize (C); publish-boundary text
# and cursor checks at every checkpoint.
# Env: CRDT_LINES (60), CRDT_EFFECTS (400),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-60} CRDT_EFFECTS=${CRDT_EFFECTS:-400} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_redraw.el" 2>/dev/null
