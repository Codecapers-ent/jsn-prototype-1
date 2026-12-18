#!/usr/bin/env bash
#
# Smoke test: runs each .js file in examples/builtins/regexp and its subfolders with node v26,
# compiles it with the jsn compiler given as the first argument and runs the executable. The
# executable must give exactly node's standard output, standard error, order of lines with both
# streams in one file, and exit codes, also when every write to standard output fails. The examples
# cover RegExp exec and test, the flags, named groups, lookbehind, the u and v flags, sticky
# matching, lastIndex, RegExp.escape, modifiers, escaped and shared group
# names, and repeats over inputs of a million characters.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-builtins-regexp.sh <compiler>" >&2
  echo "Compiles each example in examples/builtins/regexp with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/builtins/regexp
