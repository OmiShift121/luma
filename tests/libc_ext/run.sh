#!/bin/sh
# Run every harness suite in parallel. Usage: run.sh [iterations] [seed]
here=$(cd "$(dirname "$0")" && pwd); out=${LCX_OUT:-/tmp/lcx}; n=${1:-20000}; seed=${2:-1}
sh "$here/build.sh" "$out" || exit 1
all="mem search str digest alloc allocmt hardening time numeric misc fmt"
for s in $all; do
  (timeout 300 "$out/harness" $s $n $seed > "$out/$s.log" 2>&1; echo $? > "$out/$s.rc") &
done
wait
fail=0
for s in $all; do
  rc=$(cat "$out/$s.rc")
  if [ "$rc" = 0 ]; then head -1 "$out/$s.log"; else echo "== $s exit $rc"; head -${LCX_LINES:-10} "$out/$s.log"; fail=1; fi
done
exit $fail
