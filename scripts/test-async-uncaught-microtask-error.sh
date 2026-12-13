#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/async/uncaught-microtask-error with the jsn compiler given as the
# first argument, runs the executable and checks it against node v22 running the same example
# live: the same standard output, standard error, both streams in one file and exit code, also
# when every write to standard output fails. The examples cover an error thrown in a queueMicrotask callback that nothing catches, which ends the program with exit code 1 before any timer runs.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-async-uncaught-microtask-error.sh <compiler>" >&2
  echo "Compiles each example in examples/async/uncaught-microtask-error with <compiler>, runs it" >&2
  echo "and checks it against node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/async/uncaught-microtask-error
