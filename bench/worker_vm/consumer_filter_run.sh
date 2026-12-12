#!/bin/bash
# Section 42: does a filtered consumer keep the collection off the UI?
#
# The worker decodes a 67 KB document (240 items) and returns either
# the raw body (PW_RETURN=raw) or only the pairs a handler keeps
# (PW_RETURN=compact).  For raw, the client drops it, parses it in full
# and keeps (name . kind) pairs, or scans the text for those pairs
# without building the graph.  For compact it builds the pairs
# directly.  Every consumer keeps the same form, so the difference is
# the materialisation itself.
#
# Env: PW_N (default 1024), PW_W (default 8),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
N=${PW_N:-1024}
W=${PW_W:-8}
ITEMS=${PW_ITEMS:-240}
DETAIL=${PW_DETAIL:-220}

if ! test -x "$EMACS"; then
  echo "PW_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

run () {
  tag=$1
  consume=$2
  ret=$3
  sock=$(mktemp -u /tmp/pw-XXXXXX.sock)
  PW_MODE=serve PW_SOCK="$sock" PW_RETURN="$ret" \
    PW_ITEMS="$ITEMS" PW_DETAIL="$DETAIL" \
    taskset -c 4 "$EMACS" -Q --batch \
    -l "$HERE/worker_proc.el" >/dev/null 2>&1 &
  srv=$!
  for _ in $(seq 1 200); do
    [ -S "$sock" ] && break
    sleep 0.02
  done
  PW_MODE=client PW_SOCK="$sock" PW_N="$N" PW_W="$W" \
    PW_ITEMS="$ITEMS" PW_DETAIL="$DETAIL" PC_CONSUME="$consume" \
    taskset -c 5 "$EMACS" -Q --batch \
    -l "$HERE/worker_proc.el" 2>/dev/null | sed -e "s/^/[$tag] /"
  kill "$srv" 2>/dev/null
  wait "$srv" 2>/dev/null
  rm -f "$sock"
}

for r in 1 2; do
  run "drop-r$r" "" raw
  run "full-r$r" full raw
  run "filtered-r$r" filtered raw
  run "compact-r$r" compact compact
done
echo "PW_DONE"
