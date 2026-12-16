#!/usr/bin/env bash
#
# Smoke test: compiles each .ts file in examples/typescript/parameter-properties and its subfolders with the jsn
# compiler given as the first argument and runs the executable, and runs the JavaScript that
# TypeScript's transpileModule makes from it with node v26, which refuses parameter properties since it only
# erases types. The executable must give exactly node's standard output, standard error, order
# of lines with both streams in one file, and exit codes, also when every write to standard
# output fails.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-typescript-parameter-properties.sh <compiler>" >&2
  echo "Compiles each example in examples/typescript/parameter-properties with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"

#
# Each example is a TypeScript file. node runs the JavaScript TypeScript makes from it, which
# needs TypeScript in tmp/node-tools.
#
smoke_test_find_arguments=(-name '*.ts')
smoke_test_require_typescript || exit 1
run_example_folder_smoke_tests "$1" examples/typescript/parameter-properties
