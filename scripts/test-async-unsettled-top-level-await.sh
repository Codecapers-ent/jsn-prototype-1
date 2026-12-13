#!/usr/bin/env bash
#
# Smoke test: runs each example in examples/async/unsettled-top-level-await with node v24 and
# compiles it with the jsn compiler given as the first argument, runs the executable and checks that
# it behaves exactly like node: the same standard output, standard error, order of lines across the
# two, and exit codes. The examples cover a top-level await that never settles, in the entry module
# and in an imported module: the program ends with exit code 13 and node's warning on standard
# error.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-unsettled-top-level-await.sh <compiler>" >&2
  echo "Compiles each example in examples/async/unsettled-top-level-await with <compiler>," >&2
  echo "runs it and checks that it behaves exactly like node v24." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/unsettled-top-level-await
