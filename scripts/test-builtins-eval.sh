#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/builtins/eval with the jsn compiler given as the
# first argument, runs the executable and checks that it prints exactly what node printed for the
# example and exits with the same code. The examples cover the Function constructor and the
# constructors of async and generator functions. eval is not supported (see
# scripts/test-errors-eval-not-supported.sh).
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-builtins-eval.sh <compiler>" >&2
  echo "Compiles each example in examples/builtins/eval with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/builtins/eval
