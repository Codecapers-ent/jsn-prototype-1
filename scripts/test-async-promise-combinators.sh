#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/async/promise-combinators with the jsn compiler
# given as the first argument, runs the executable and checks that it prints exactly what node
# printed for the example and exits with the same code. The examples cover Promise.all,
# Promise.allSettled, Promise.any and Promise.race over promises that settle on timers.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-promise-combinators.sh <compiler>" >&2
  echo "Compiles each example in examples/async/promise-combinators with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/promise-combinators
