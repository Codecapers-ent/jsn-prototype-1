#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/builtins/math with the jsn compiler given as the
# first argument, runs the executable and checks that it prints exactly what node printed for the
# example and exits with the same code. The examples cover every Math function and constant, with
# exact results where the function is exact and ten decimals where it is not.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-builtins-math.sh <compiler>" >&2
  echo "Compiles each example in examples/builtins/math with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/builtins/math
