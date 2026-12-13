#!/usr/bin/env bash
#
# Smoke test: runs each example in examples/async/top-level-for-await with node v22 and compiles it
# with the jsn compiler given as the first argument, runs the executable and checks that it behaves
# exactly like node: the same standard output, standard error, order of lines across the two, and
# exit codes. The examples cover a for await loop at the top level of a module, over an async
# generator and over an array of promises, and a module that imports it and runs only after the loop
# has ended.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-top-level-for-await.sh <compiler>" >&2
  echo "Compiles each example in examples/async/top-level-for-await with <compiler>," >&2
  echo "runs it and checks that it behaves exactly like node v22." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/top-level-for-await
