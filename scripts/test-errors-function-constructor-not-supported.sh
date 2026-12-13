#!/usr/bin/env bash
#
# Smoke test that jsn does not support the Function constructors: compiles
# examples/errors/function-constructor-not-supported/function-constructors.js with the jsn
# compiler given as the first argument, runs the executable from the example folder and checks
# that it prints exactly function-constructors.expected (an EvalError from Function,
# AsyncFunction, GeneratorFunction and AsyncGeneratorFunction for source text) and exits with 0.
# The expected output is jsn's own, not node's: node compiles source text at run time.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-errors-function-constructor-not-supported.sh <compiler>" >&2
  echo "Checks the EvalError of the Function constructors with <compiler>." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cd "$(dirname "$0")/.."
folder=examples/errors/function-constructor-not-supported
mkdir -p tmp
work_directory=$(mktemp -d tmp/test-errors-function-constructor-not-supported.XXXXXX)
trap 'rm -rf "$work_directory"' EXIT

executable="$(pwd)/$work_directory/function-constructors"
if ! "$compiler" "$folder/function-constructors.js" "$executable"; then
  echo "FAIL: $folder/function-constructors.js did not compile." >&2
  exit 1
fi
set +e
(cd "$folder" && "$executable") > "$work_directory/function-constructors.out"
exit_code=$?
set -e
if [ "$exit_code" -ne 0 ]; then
  echo "FAIL: $folder/function-constructors.js exited with code $exit_code instead of 0." >&2
  exit 1
fi
if ! cmp -s "$folder/function-constructors.expected" "$work_directory/function-constructors.out"; then
  echo "FAIL: $folder/function-constructors.js printed other output than $folder/function-constructors.expected. The differences:" >&2
  diff "$folder/function-constructors.expected" "$work_directory/function-constructors.out" >&2 || true
  exit 1
fi
echo "PASS: The Function constructors throw an EvalError for source text."
