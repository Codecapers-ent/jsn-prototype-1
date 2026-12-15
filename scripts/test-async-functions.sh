#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/async-functions and its subfolders with node v26,
# compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The examples
# cover async functions in every form, the values await takes, the order of awaits against other
# jobs, errors and the promise states they lead to, async functions in loops and recursion, async
# generators, and a program that ends at an unhandled rejection.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-functions.sh <compiler>" >&2
  echo "Compiles each example in examples/async-functions with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async-functions
