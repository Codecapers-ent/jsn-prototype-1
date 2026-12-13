#!/usr/bin/env bash
#
# Smoke test of the parser: runs `<compiler> --parse` on every examples/syntax/*.js file and checks
# that it exits with code 0 and prints, byte for byte, the syntax tree in the .tree file beside it,
# which acorn's tree gives for the same file. It runs from the repository root with relative paths
# and compares bytes with cmp, so it runs the same under Git Bash on Windows.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-syntax.sh <compiler>" >&2
  echo "Parses every examples/syntax/*.js file with '<compiler> --parse' and checks its tree." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cd "$(dirname "$0")/.."
mkdir -p tmp
work_directory=$(mktemp -d tmp/test-syntax.XXXXXX)
trap 'rm -rf "$work_directory"' EXIT

failed_count=0
passed_count=0
for source in examples/syntax/*.js; do
  name=$(basename "$source" .js)
  expected="examples/syntax/$name.tree"
  output="$work_directory/$name.tree"
  errors="$work_directory/$name.errors"
  if [ ! -f "$expected" ]; then
    echo "FAIL: $source has no $expected to compare its tree with." >&2
    failed_count=$((failed_count + 1))
    continue
  fi
  set +e
  "$compiler" --parse "$source" > "$output" 2> "$errors"
  exit_code=$?
  set -e
  if [ "$exit_code" -ne 0 ]; then
    echo "FAIL: '--parse $source' exited with code $exit_code instead of 0. Its errors:" >&2
    cat "$errors" >&2
    failed_count=$((failed_count + 1))
    continue
  fi
  if ! cmp -s "$expected" "$output"; then
    echo "FAIL: '--parse $source' printed a tree other than $expected. The differences:" >&2
    diff "$expected" "$output" >&2 || true
    failed_count=$((failed_count + 1))
    continue
  fi
  passed_count=$((passed_count + 1))
done

if [ "$failed_count" -ne 0 ]; then
  echo "FAIL: $failed_count of the examples in examples/syntax printed the wrong tree or failed." >&2
  exit 1
fi
echo "PASS: Every one of the $passed_count examples in examples/syntax printed its tree."
