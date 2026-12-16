#!/usr/bin/env bash
#
# Smoke test: runs each .ts file in examples/typescript/arrow-functions and its subfolders with node
# v26, which erases TypeScript's types itself, compiles it with the jsn compiler given as the first
# argument and runs the executable. The executable must give exactly node's standard output,
# standard error, order of lines with both streams in one file, and exit codes, also when every
# write to standard output fails. The examples cover arrow functions with typed and optional
# parameters, return types, type parameters and async arrow functions.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-typescript-arrow-functions.sh <compiler>" >&2
  echo "Compiles each example in examples/typescript/arrow-functions with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"

#
# Each example is a TypeScript file, which node v26 runs as an ES module once it has erased the
# types.
#
smoke_test_find_arguments=(-name '*.ts')
run_example_folder_smoke_tests "$1" examples/typescript/arrow-functions
