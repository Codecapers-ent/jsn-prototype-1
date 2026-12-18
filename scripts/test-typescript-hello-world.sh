#!/usr/bin/env bash
#
# Smoke test: runs the .ts file in examples/typescript/hello-world with node v26, which erases
# TypeScript's types itself, compiles it with the jsn compiler given as the first argument and
# runs the executable. The executable must give exactly node's standard output, standard error,
# order of lines with both streams in one file, and exit codes, also when every write to
# standard output fails. The example is a hello-world program in a folder whose package.json
# gives no "type", so its format is decided from its syntax, as a plain .ts file's is.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-typescript-hello-world.sh <compiler>" >&2
  echo "Compiles the example in examples/typescript/hello-world with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"

#
# The example is a TypeScript file, which node v26 runs once it has erased the types.
#
smoke_test_find_arguments=(-name '*.ts')
run_example_folder_smoke_tests "$1" examples/typescript/hello-world
