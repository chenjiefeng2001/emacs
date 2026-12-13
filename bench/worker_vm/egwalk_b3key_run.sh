#!/bin/bash
# Section 111: keyed BLAKE3 node fingerprints (optional key).
#
# crdt-node-hash-key: 32-byte key selects keyed hashing,
# anything else is unkeyed (default).  Transfer counts are
# hash-function independent.
# Env: CRDT_LINES (600),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "CRDT_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

CRDT_LINES=${CRDT_LINES:-600} \
  taskset -c 4 "$EMACS" -Q --batch \
  -l "$HERE/egwalk_b3key.el" 2>/dev/null
