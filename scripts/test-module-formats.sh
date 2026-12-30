#!/usr/bin/env bash
#
# Smoke tests for the module formats: compiles each program in examples/module-formats with the
# given compiler, runs it and checks its output and exit code against node. See
# test-module-formats.md.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-module-formats.sh <compiler>" >&2
  echo "Compiles each program in examples/module-formats with <compiler>, runs it and checks" >&2
  echo "its output and exit code against node." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"

#
# Each program's entry module is a file named main.js, main.mjs, main.cjs or main.ts; every other
# file is a module it loads, and node_modules folders hold packages.
#
smoke_test_find_arguments=('(' -name 'main.*js' -o -name 'main.ts' ')' -not -path '*/node_modules/*')
run_example_folder_smoke_tests "$1" examples/module-formats
