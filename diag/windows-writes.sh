#!/usr/bin/env bash
#
# Runs diag/race.js under jsn and node, four copies of each at once for load, and prints every
# run whose race outcome was wrong with its timer log.
#
set -uo pipefail
mkdir -p tmp/diag
zig-out/bin/jsn diag/race.js tmp/diag/race.exe || exit 1
for id in 1 2 3 4; do
  tmp/diag/race.exe > tmp/diag/jsn.$id 2>&1 &
  node diag/race.js > tmp/diag/node.$id 2>&1 &
done
wait
for id in 1 2 3 4; do
  echo "=== jsn $id"; cat tmp/diag/jsn.$id
  echo "=== node $id"; cat tmp/diag/node.$id
done
