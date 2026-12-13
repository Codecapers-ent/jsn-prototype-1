#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/async/async-generator-edges with the jsn compiler given as the
# first argument, runs the executable and checks it against node v24 running the same example
# live: the same standard output, standard error, both streams in one file and exit code, also
# when every write to standard output fails. The examples cover async generator edges: a yielded rejected promise thrown back in at the yield, return() with a pending or rejected promise, and yield* passing return() and throw() on to a hand-written async iterator, with a TypeError when it has no throw method.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-async-generator-edges.sh <compiler>" >&2
  echo "Compiles each example in examples/async/async-generator-edges with <compiler>, runs it" >&2
  echo "and checks it against node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/async-generator-edges
