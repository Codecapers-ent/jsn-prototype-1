#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/builtins/constructor-properties and its subfolders with
# node v26, compiles it with the jsn compiler given as the first argument and runs the executable.
# The executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The examples
# cover the length, name and prototype property flags of every global constructor, of %TypedArray%
# and of the generator and async function constructors, and the length and name of prototype
# methods.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-builtins-constructor-properties.sh <compiler>" >&2
  echo "Compiles each example in examples/builtins/constructor-properties with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/builtins/constructor-properties
