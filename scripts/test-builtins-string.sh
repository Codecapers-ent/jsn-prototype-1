#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/builtins/string with the jsn compiler given as the
# first argument, runs the executable and checks that it prints exactly what node printed for the
# example and exits with the same code. The examples cover every String.prototype method, String.raw
# and tagged templates, String.fromCodePoint, normalization, well-formed strings and iteration by
# code point.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-builtins-string.sh <compiler>" >&2
  echo "Compiles each example in examples/builtins/string with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/builtins/string
