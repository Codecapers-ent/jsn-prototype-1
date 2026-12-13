#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/builtins/string-extras and its subfolders with node
# v24, compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The examples
# cover the String methods that the string folder does not: toLocaleLowerCase, toLocaleUpperCase,
# the Annex B HTML methods, trimLeft and trimRight.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-builtins-string-extras.sh <compiler>" >&2
  echo "Compiles each example in examples/builtins/string-extras with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/builtins/string-extras
