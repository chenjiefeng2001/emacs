#!/bin/bash
# Minimal decode worker in a separate process (WORKER_VM.md section 39).
#
# The worker loads nothing but this file and json.c's Lisp interface,
# decodes one 4.9 KB document per request, and answers with its own
# decode CPU plus a digest.  The client stands in for the UI: it sends
# 8-byte requests and never sees the decoded data, so its allocation
# per reply is a few floats.  Compare with the in-process worker in
# sections 34 and 35.
#
# Env: PW_N (default 8192), PW_W (window, default 8),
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

run () {
  tag=$1
  preload=$2
  core=$3
  sock=$(mktemp -u /tmp/pw-XXXXXX.sock)
  PW_MODE=serve PW_SOCK="$sock" taskset -c 4 "$EMACS" -Q --batch \
    -l "$HERE/worker_proc.el" >/dev/null 2>&1 &
  srv=$!
  for _ in $(seq 1 200); do
    [ -S "$sock" ] && break
    sleep 0.02
  done
  PW_MODE=client PW_SOCK="$sock" PW_N="$N" PW_W="$W" PW_PRELOAD="$preload" \
    taskset -c "$core" "$EMACS" -Q --batch \
    -l "$HERE/worker_proc.el" 2>/dev/null | sed -e "s/^/[$tag] /"
  kill "$srv" 2>/dev/null
  wait "$srv" 2>/dev/null
  rm -f "$sock"
}

for r in 1 2; do
  run "2cpu-r$r" "" 5
  run "2cpu-eglot-r$r" eglot 5
  run "1cpu-r$r" "" 4
done
echo "PW_DONE"
