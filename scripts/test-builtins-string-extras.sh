#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/builtins/string-extras with the jsn compiler given
# as the first argument, runs the executable and checks that it prints exactly what node printed for
# the example and exits with the same code. The examples cover the String methods that the string
# folder does not: toLocaleLowerCase, toLocaleUpperCase, the Annex B HTML methods, trimLeft and
# trimRight.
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
