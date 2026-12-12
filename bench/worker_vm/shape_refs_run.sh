#!/bin/bash
# Section 40.5: the per-collection scan does not follow the shape of
# the decoded value, nor the generation capacity.  Decodes the section
# 37 document 6000 times in five shapes, once per generation chain.
#
# Env: EBP_N (default 6000), WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "EBP_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

for g in "16000 0.5" "4000 0.5"; do
  echo "== gens=$g =="
  EMACS_IGC_GENS="$g" EBP_N=${EBP_N:-6000} taskset -c 4 "$EMACS" -Q --batch \
    -L "$HERE" -l "$HERE/shape_refs.el" 2>/dev/null | grep -a '^EBP|'
done
echo "EBP_DONE"
