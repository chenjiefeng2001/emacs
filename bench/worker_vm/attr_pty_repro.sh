#!/bin/bash
# Run attr_pty_repro.el under a pty and print one line per run.
#
# The tail only appears in interactive Emacs (a frame exists, the heap has
# been grown by the display and command loop); the same file under
# --batch is clean.  See WORKER_VM.md section 11.3.
#
# Usage: attr_pty_repro.sh [repeats]
# Env:   WVM_EMACS  emacs binary (default ~/emacs-worker/src/emacs)
#        PD_*       passed through to attr_pty_repro.el
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}
REPEATS=${1:-3}
LOG=${PD_LOG:-$HERE/../results/attr_pty_repro_$$.log}
: > "$LOG"

if ! test -x "$EMACS"; then
  echo "attr_pty_repro: not executable: $EMACS" >&2
  exit 2
fi

for i in $(seq 1 "$REPEATS"); do
  PD_LOG="$LOG" TERM=xterm-256color timeout 300 \
    script -qec "$EMACS -nw -Q --no-site-file -l $HERE/attr_pty_repro.el" \
    /dev/null >/dev/null 2>&1
  echo "--- run $i rc=$?" >> "$LOG"
done

grep -aE '^(ENV|PRIME|BEFORE|RESULT|---)' "$LOG" | cut -c1-300
echo "raw log: $LOG"
