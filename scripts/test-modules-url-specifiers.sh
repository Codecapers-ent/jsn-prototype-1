#!/usr/bin/env bash
#
# Smoke test: runs each example in examples/modules/url-specifiers with node v26 and compiles
# it with the jsn compiler given as the first argument, runs the executable and checks that it
# behaves exactly like node: the same standard output, standard error, order of lines across the
# two, and exit codes. The examples cover modules named by URLs: relative URLs with percent escapes,
# file: URLs and data: URLs.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-modules-url-specifiers.sh <compiler>" >&2
  echo "Compiles each example in examples/modules/url-specifiers with <compiler>," >&2
  echo "runs it and checks that it behaves exactly like node v26." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/modules/url-specifiers
