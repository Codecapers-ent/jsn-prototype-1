#!/usr/bin/env bash
#
# Smoke test: compiles examples/many-modules/main.js with the jsn compiler given as the first
# argument, runs the executable and checks that each part, and the module every part shares, print
# in order. It then compiles the example again with several --parallel counts and checks that
# every compile writes exactly the same executable, whatever order the files finished loading in.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-many-modules.sh <compiler>" >&2
  echo "Compiles examples/many-modules/main.js with <compiler>, runs it, checks its output and" >&2
  echo "checks that every --parallel count gives the same executable." >&2
  exit 2
fi
compiler=$1
example=examples/many-modules/main.js

expected_output=""
for part in 01 02 03 04 05 06 07 08 09 10 11 12; do
  expected_output+="part $part"$'\n'"shared by every part"$'\n'
done

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$compiler" "$example" "$expected_output"

#
# One loads a file at a time, 3 and 10 make the queue wait, and 256 starts more workers than
# there are files. Each count runs several times, so the files finish in different orders.
#
repository_root=$(cd "$(dirname "$0")/.." && pwd)
for parallel in 1 3 10 256; do
  for run in 1 2 3; do
    executable="$smoke_test_work_directory/parallel-$parallel-run-$run"
    if ! "$compiler" --parallel "$parallel" "$repository_root/$example" "$executable"; then
      echo "FAIL: The compiler could not compile $example with --parallel $parallel." >&2
      exit 1
    fi
    if ! cmp -s "$smoke_test_executable" "$executable"; then
      echo "FAIL: Compiling $example with --parallel $parallel (run $run) wrote a different" \
        "executable from the default." >&2
      exit 1
    fi
  done
done

echo "PASS: $example compiled, printed every part in order, and every --parallel count wrote the same executable."
