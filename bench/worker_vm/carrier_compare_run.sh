#!/bin/bash
# Compare the entries, raw-table, printed-wire and binary-wire carriers in
# one session.  Paired runs matter because the host drifts; see
# WORKER_VM.md 11.6, 19 and 20.  Writes one log per (carrier, repeat)
# under bench/results.
#
#   LINES=20000 REPEATS=3 bash bench/worker_vm/carrier_compare_run.sh
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd)
RUN=$REPO/bench/worker_vm/syntax_snapshot_run.sh
OUTDIR=$REPO/bench/results
LINES=${LINES:-20000}
TEXT=${TEXT:-heavy}
REPEATS=${REPEATS:-3}
METRICS='props_count|wire|binary|wire_encode_ms|wire_decode_ms|wire_bytes|capture_props_ms|apply_props_ms|insert_ms|worker_total_ms|ui_n|ui_max_ms|ui_over16'

mkdir -p "$OUTDIR"
for i in $(seq 1 "$REPEATS"); do
  for v in entries raw wire binary; do
    rawenv=0; wireenv=0
    [ "$v" = raw ] && rawenv=1
    [ "$v" = wire ] && wireenv=1
    [ "$v" = binary ] && wireenv=binary
    log=$OUTDIR/wvm_wire_${v}_r${i}_$$.log
    SS_TEXT=$TEXT SS_LINES=$LINES SS_CARRY_PROPS=1 SS_SKIP_PARSE=1 \
      SS_APPLY_BATCH=100 SS_RAW_TABLE=$rawenv SS_WIRE=$wireenv SS_LOG=$log \
      bash "$RUN" >/dev/null 2>&1
    echo "== $v repeat $i lines=$LINES"
    awk -F'|' -v pat="^($METRICS)\$" \
      '$1=="WVM" && $4 ~ pat {printf "%s=%s ", $4, $5} END {print ""}' "$log"
  done
done
