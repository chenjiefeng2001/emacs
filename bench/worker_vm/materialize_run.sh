#!/bin/bash
# Section 41: the client's own allocation decides whether the collection
# comes back.  Section 39's client allocated nothing per reply, so it
# could not collect.  Here the client builds and drops a graph per ack,
# as an eglot handler does with a reply, and reports its collections.
#
# Env: PW_N (default 8192), PW_W (default 8),
#      WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
N=${PW_N:-8192}
W=${PW_W:-8}

if ! test -x "$EMACS"; then
  echo "PW_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

ALLOCS=${PC_ALLOCS:-"0 4096 65536 800000"}

run () {
  tag=$1
  alloc=$2
  sock=$(mktemp -u /tmp/pw-XXXXXX.sock)
  PW_MODE=serve PW_SOCK="$sock" taskset -c 4 "$EMACS" -Q --batch \
    -l "$HERE/worker_proc.el" >/dev/null 2>&1 &
  srv=$!
  for _ in $(seq 1 200); do
    [ -S "$sock" ] && break
    sleep 0.02
  done
  PW_MODE=client PW_SOCK="$sock" PW_N="$N" PW_W="$W" PC_ALLOC="$alloc" \
    taskset -c 5 "$EMACS" -Q --batch \
    -l "$HERE/worker_proc.el" 2>/dev/null | sed -e "s/^/[$tag] /"
  kill "$srv" 2>/dev/null
  wait "$srv" 2>/dev/null
  rm -f "$sock"
}

for r in 1 2; do
  for a in $ALLOCS; do
    run "alloc$a-r$r" "$a"
  done
done
echo "PW_DONE"
