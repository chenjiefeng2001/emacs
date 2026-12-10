#!/bin/bash
# Run bench/worker_vm/wire_proc_check.el in two separate Emacs processes.
# This is the process-boundary counterpart of the in-process carrier
# checks; see WORKER_VM.md section 19.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
DIR=$(mktemp -d)
trap 'rm -rf "$DIR"' EXIT

if ! test -x "$EMACS"; then
  echo "WIRE_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

WPC_MODE=produce WPC_DIR="$DIR" \
  "$EMACS" -Q --batch -l "$HERE/wire_proc_check.el" || exit $?
WPC_MODE=consume WPC_DIR="$DIR" \
  "$EMACS" -Q --batch -l "$HERE/wire_proc_check.el"
rc=$?
echo "WIRE_DONE|rc=$rc"
exit $rc
