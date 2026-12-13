#!/usr/bin/env bash
#
# Smoke test that jsn does not support eval: compiles examples/errors/eval-not-supported with the
# jsn compiler given as the first argument and checks that
#   - direct-eval.js, a direct call `eval(...)`, fails to compile with exit code 1 and prints,
#     byte for byte, the line in direct-eval.error on standard error, and
#   - indirect-eval.js compiles, and its executable, run from the example folder, prints exactly
#     indirect-eval.expected (the EvalError the global eval function throws) and exits with 0.
# The expected output is jsn's own, not node's: node runs eval. It runs from the repository root
# with relative paths, so the path in the error is the same on every platform.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-errors-eval-not-supported.sh <compiler>" >&2
  echo "Checks the compile error for a direct eval and the EvalError of the global eval" >&2
  echo "function with <compiler>." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cd "$(dirname "$0")/.."
folder=examples/errors/eval-not-supported
mkdir -p tmp
work_directory=$(mktemp -d tmp/test-errors-eval-not-supported.XXXXXX)
trap 'rm -rf "$work_directory"' EXIT

failed_count=0

set +e
"$compiler" "$folder/direct-eval.js" "$work_directory/direct-eval" > "$work_directory/direct-eval.stdout" 2> "$work_directory/direct-eval.error"
exit_code=$?
set -e
if [ "$exit_code" -ne 1 ]; then
  echo "FAIL: compiling $folder/direct-eval.js exited with code $exit_code instead of 1." >&2
  failed_count=$((failed_count + 1))
elif ! cmp -s "$folder/direct-eval.error" "$work_directory/direct-eval.error"; then
  echo "FAIL: compiling $folder/direct-eval.js printed another error than $folder/direct-eval.error. The differences:" >&2
  diff "$folder/direct-eval.error" "$work_directory/direct-eval.error" >&2 || true
  failed_count=$((failed_count + 1))
fi

executable="$(pwd)/$work_directory/indirect-eval"
if ! "$compiler" "$folder/indirect-eval.js" "$executable"; then
  echo "FAIL: $folder/indirect-eval.js did not compile." >&2
  failed_count=$((failed_count + 1))
else
  set +e
  (cd "$folder" && "$executable") > "$work_directory/indirect-eval.out"
  exit_code=$?
  set -e
  if [ "$exit_code" -ne 0 ]; then
    echo "FAIL: $folder/indirect-eval.js exited with code $exit_code instead of 0." >&2
    failed_count=$((failed_count + 1))
  elif ! cmp -s "$folder/indirect-eval.expected" "$work_directory/indirect-eval.out"; then
    echo "FAIL: $folder/indirect-eval.js printed other output than $folder/indirect-eval.expected. The differences:" >&2
    diff "$folder/indirect-eval.expected" "$work_directory/indirect-eval.out" >&2 || true
    failed_count=$((failed_count + 1))
  fi
fi

if [ "$failed_count" -ne 0 ]; then
  echo "FAIL: $failed_count of the 2 eval-not-supported checks failed." >&2
  exit 1
fi
echo "PASS: A direct eval is a compile error and the global eval function throws an EvalError."
