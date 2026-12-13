#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/async/async-iteration with the jsn compiler given
# as the first argument, runs the executable and checks that it prints exactly what node printed
# for the example and exits with the same code. The examples cover async generators driven with
# next, return and throw, for await over generators, arrays of promises and custom async iterables,
# and loops left early that close their iterator.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-async-iteration.sh <compiler>" >&2
  echo "Compiles each example in examples/async/async-iteration with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/async-iteration
