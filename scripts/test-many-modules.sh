#!/usr/bin/env bash
#
# Smoke test: runs examples/many-modules/main.js under node, compiles it with the jsn compiler given
# as the first argument, runs the executable and checks that it behaves exactly like node. The
# entry imports twelve parts, which all share one module. It then compiles the example again with
# several --parallel counts and checks that every compile writes exactly the same executable,
# whatever order the files finished loading in.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-many-modules.sh <compiler>" >&2
  echo "Runs examples/many-modules/main.js under node, compiles it with <compiler>, checks that" >&2
  echo "the executable behaves exactly like node and that every --parallel count gives the same" >&2
  echo "executable." >&2
  exit 2
fi
example=examples/many-modules/main.js

source "$(dirname "$0")/smoke-test-lib.sh"
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
run_example_smoke_test "$compiler" "$example"

#
# run_example_smoke_test leaves the working directory at the repository root and keeps its
# temporary directory until the script ends. The default compile is the reference the others must
# match byte for byte.
#
reference="$smoke_test_work_directory/parallel-default"
if ! "$compiler" "$example" "$reference"; then
  echo "FAIL: The compiler could not compile $example." >&2
  exit 1
fi

#
# One loads a file at a time, 3 and 10 make the queue wait, and 256 starts more workers than
# there are files. Each count runs several times, so the files finish in different orders.
#
for parallel in 1 3 10 256; do
  for run in 1 2 3; do
    executable="$smoke_test_work_directory/parallel-$parallel-run-$run"
    if ! "$compiler" --parallel "$parallel" "$example" "$executable"; then
      echo "FAIL: The compiler could not compile $example with --parallel $parallel." >&2
      exit 1
    fi
    if ! cmp -s "$reference" "$executable"; then
      echo "FAIL: Compiling $example with --parallel $parallel (run $run) wrote a different" \
        "executable from the default." >&2
      exit 1
    fi
  done
done

echo "PASS: $example behaved exactly like node, and every --parallel count wrote the same" \
  "executable."
