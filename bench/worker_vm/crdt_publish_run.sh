#!/bin/bash
# Section 46: causal op-log merge published into a fork root.
#
# Two replicas edit concurrently from a shared base snapshot; the
# merge is a deterministic function of the op set.  Scenarios check
# the semantics; the timing arm merges 2 x CRDT_OPS ops over
# CRDT_LINES base lines and publishes via buffer-snapshot-replace.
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
  -l "$HERE/crdt_publish.el" 2>/dev/null
