#!/bin/bash
# Compare the three parse-loop variants on the same snapshot consumer:
#
#   base   -- the worker propertizes each chunk (default)
#   carry  -- main-thread syntax properties travel with the snapshot,
#             worker propertize function disabled (WORKER_VM.md 11.3 A)
#   noprop -- negative control: propertize function disabled, but the
#             properties are NOT carried (wrong for real text, shows the
#             floor of the parse loop)
#
# Usage: carry_props_sweep.sh [repeats]
# Env:   WVM_EMACS, SS_LOG (results dir), SS_LINES, SS_PARSE_CHUNK,
#        SS_TEXT (plain|heavy), SS_APPLY_BATCH
# Requires running under a pty, which syntax_snapshot_run.sh handles.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
REPEATS=${1:-3}
TEXT=${SS_TEXT:-plain}
OUT=${SS_SWEEP_LOG:-$HERE/../results/carry_props_sweep.log}
: > "$OUT"

runone () {
  local tag=$1; shift
  local prefix=""
  [ "$TEXT" != "plain" ] && prefix="${TEXT}_"
  local log=$HERE/../results/carry_props_${prefix}${tag}_$$_$(date +%s%N).log
  echo "=== $tag ===" | tee -a "$OUT"
  SS_TEXT="$TEXT" SS_LOG="$log" "$@" bash "$HERE/syntax_snapshot_run.sh" >/dev/null 2>&1
  grep -aE '^WVM\|[^|]*\|syntax-snapshot\|(props_carried|props_count|capture_props_ms|apply_batch|parse_ms|parse_chunk_max_ms|parse_gt5|parse_gt20|worker_total_ms|apply_props_ms|match|ui_p99_ms|ui_over16)\|' "$log" \
    | sed -E 's/^WVM\|[^|]*\|[^|]*\|//' | tr '\n' ' ' | tee -a "$OUT"
  echo | tee -a "$OUT"
  echo "log=$log" | tee -a "$OUT"
}

for i in $(seq 1 "$REPEATS"); do
  runone "base_r${i}"
  runone "carry_r${i}" env SS_CARRY_PROPS=1
  runone "noprop_r${i}" env SS_NO_PROPERTIZE=1
done
