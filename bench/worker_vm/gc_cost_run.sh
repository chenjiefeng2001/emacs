#!/bin/bash
# Section 36.3 phases and section 40.5's generation arm, one process
# per generation chain.  `gc_cost.el` runs its six phases; the default
# chain reproduces the 36.3 table, and a 4 MB generation shows the
# condemned bytes falling while the scan counters stay put (40.5).
#
# Env: WVM_EMACS (default ~/emacs-worker/src/emacs).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "GCC_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

for g in "16000 0.5" "4000 0.5"; do
  echo "== gens=$g =="
  EMACS_IGC_GENS="$g" taskset -c 4 "$EMACS" -Q --batch \
    -L "$HERE" -l "$HERE/gc_cost.el" 2>/dev/null | grep -a '^GCC|'
done
echo "GCC_DONE"
