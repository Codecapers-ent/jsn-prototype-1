#!/usr/bin/env bash
#
# Smoke test of the parser's errors: runs `<compiler> --parse` on every
# examples/syntax-errors/*.js file, each of which holds one syntax error, and checks that it exits
# with code 1 and prints, byte for byte, the line in the .error file beside it on standard error:
# `examples/syntax-errors/<name>.js:<line>:<column>: <message>`. It runs from the repository root
# with relative paths, so the path in each message is the same on every platform, and compares
# bytes with cmp, so it runs the same under Git Bash on Windows.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-syntax-errors.sh <compiler>" >&2
  echo "Parses every examples/syntax-errors/*.js file with '<compiler> --parse' and checks its" >&2
  echo "error." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cd "$(dirname "$0")/.."
mkdir -p tmp
work_directory=$(mktemp -d tmp/test-syntax-errors.XXXXXX)
trap 'rm -rf "$work_directory"' EXIT

failed_count=0
passed_count=0
for source in examples/syntax-errors/*.js; do
  name=$(basename "$source" .js)
  expected="examples/syntax-errors/$name.error"
  errors="$work_directory/$name.error"
  if [ ! -f "$expected" ]; then
    echo "FAIL: $source has no $expected to compare its error with." >&2
    failed_count=$((failed_count + 1))
    continue
  fi
  set +e
  "$compiler" --parse "$source" > "$work_directory/$name.tree" 2> "$errors"
  exit_code=$?
  set -e
  if [ "$exit_code" -ne 1 ]; then
    echo "FAIL: '--parse $source' exited with code $exit_code instead of 1." >&2
    failed_count=$((failed_count + 1))
    continue
  fi
  if ! cmp -s "$expected" "$errors"; then
    echo "FAIL: '--parse $source' printed an error other than the one in $expected. The differences:" >&2
    diff "$expected" "$errors" >&2 || true
    failed_count=$((failed_count + 1))
    continue
  fi
  passed_count=$((passed_count + 1))
done

if [ "$failed_count" -ne 0 ]; then
  echo "FAIL: $failed_count of the examples in examples/syntax-errors gave the wrong error." >&2
  exit 1
fi
echo "PASS: Every one of the $passed_count examples in examples/syntax-errors gave its error."
