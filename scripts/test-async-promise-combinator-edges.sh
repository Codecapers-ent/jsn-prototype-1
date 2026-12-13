#!/usr/bin/env bash
#
# Smoke test: checks each example in examples/async/promise-combinator-edges against node, live.
# node v24 runs the example, the jsn compiler given as the first argument compiles it and the
# executable runs, and the two must give the same standard output, standard error, both streams in
# one file and exit code, also when every write to standard output fails. The examples cover the
# combinators over thenables and over iterables that fail.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-promise-combinator-edges.sh <compiler>" >&2
  echo "Compiles each example in examples/async/promise-combinator-edges with <compiler>," >&2
  echo "runs it and checks that it behaves exactly like node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/promise-combinator-edges
