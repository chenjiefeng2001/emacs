#!/bin/bash
# Section 95: capability gates on raw publish paths.
#
# set-buffer-published-snapshot and buffer-snapshot-replace
# now require `publish' (closing the section 94 bypass);
# nil caps keeps every prior bench unaffected.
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
  -l "$HERE/egwalk_cap2.el" 2>/dev/null
