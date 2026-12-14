#!/usr/bin/env bash
#
# Runs combinators.js, built with a jsn whose console reports each standard output write on
# standard error, 400 times in fresh processes, and prints the write reports of every run whose
# standard output differs from node's.
#
set -uo pipefail
work=tmp/diag
mkdir -p "$work"
example=examples/async/promise-combinators/combinators.js
zig-out/bin/jsn "$example" "$work/c.exe" || exit 1
root=$(pwd)
(cd "$(dirname "$example")" && node combinators.js < /dev/null > "$root/$work/node.out" 2> /dev/null)
worker() {
  local id=$1 i
  for i in $(seq 1 100); do
    (cd "$(dirname "$example")" && "$root/$work/c.exe" < /dev/null > "$root/$work/out.$id.$i" 2> "$root/$work/err.$id.$i")
    echo "exit $?" >> "$root/$work/err.$id.$i"
  done
}
for id in 1 2 3 4; do worker "$id" & done
wait
bad=0
for out in "$work"/out.*; do
  if ! cmp -s "$work/node.out" "$out"; then
    bad=$((bad + 1))
    if [ "$bad" -le 4 ]; then
      echo "=== $out"
      diff "$work/node.out" "$out"
      echo "--- its write reports:"
      cat "${out/out./err.}"
    fi
  fi
done
echo "differing runs: $bad of 400"
echo "--- every report that is not ok=true:"
cat "$work"/err.* | grep -v "ok=true" | sort | uniq -c
