#!/usr/bin/env bash
#
# Smoke test: compiles each example in examples/language/class-semantics with the jsn compiler given
# as the first argument, runs the executable and checks that it prints exactly what node printed for
# the example and exits with the same code. The examples cover how classes behave at the edges:
# writes through super, unusual extends clauses and how class fields are defined.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-language-class-semantics.sh <compiler>" >&2
  echo "Compiles each example in examples/language/class-semantics with <compiler>, runs it" >&2
  echo "and checks its output and exit code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/language/class-semantics
