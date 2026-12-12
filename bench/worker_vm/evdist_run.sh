#!/bin/bash
# Section 40: per-collection cost in the real eglot burst, and the
# heap parameters of section 36 re-tested in the decode mode.
#
# `eglot_burst.el' reports window averages, which mix the collector's
# two modes (section 39.5).  With EB_EVDIST=1 it reads `igc--scan-totals'
# after every JSON message, so each completed collection is charged to
# the reply that produced it; `igc--scan-totals' does not drain the
# message queue, so the reading itself runs no finalizer and adds no
# garbage.  The gc line still gives the wall span of each collection
# from the MPS messages.
#
# Env: EB_ROUNDS (default 1), EB_SIZES (default 1024), WVM_EMACS.
# Every arm is a fresh process on core 4.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
EMACS=${WVM_EMACS:-$HOME/emacs-worker/src/emacs}

if ! test -x "$EMACS"; then
  echo "ED_ABORT|emacs-not-executable|$EMACS" >&2
  exit 2
fi

gen=""
commit=""
run () {
  tag=$1
  out=$(mktemp)
  (
    if [ -n "$gen" ]; then
      export EMACS_IGC_GENS="$gen"
    else
      unset EMACS_IGC_GENS
    fi
    if [ -n "$commit" ]; then
      export EB_COMMIT="$commit"
    else
      unset EB_COMMIT
    fi
    EB_ROUNDS=${EB_ROUNDS:-1} EB_SIZES=${EB_SIZES:-1024} \
      EB_IGC=1 EB_EVDIST=1 \
      taskset -c 4 "$EMACS" -Q --batch -L "$HERE" -l "$HERE/eglot_burst.el"
  ) >"$out" 2>/dev/null
  grep -a -E 'EGB\|.*\|(evdist|gc)\|' "$out" | sed -e "s/^/[$tag] /"
  rm -f "$out"
}

for r in 1 2; do
  gen="";            commit="";          run "default-r$r"
  gen="";            commit="536870912"; run "commit512-r$r"
  gen="4000 0.5";    commit="";          run "gen4-r$r"
  gen="";            commit="268435456"; run "commit256-r$r"
  gen="8000 0.5";    commit="";          run "gen8-r$r"
  gen="2000 0.8 8000 0.5 32000 0.2"; commit=""; run "gen3-r$r"
done
echo "ED_DONE"
