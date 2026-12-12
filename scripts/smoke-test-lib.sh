#!/usr/bin/env bash
#
# Shared steps for the smoke tests of the examples. A smoke test sources this file and calls
# run_example_smoke_test with the compiler, the entry module of an example and the exact output
# the example prints. The function compiles the example, runs the executable, checks its output
# and exit code, then runs it with standard output on /dev/full and checks it exits with code 1,
# because a write there fails.
#

#
# Compiles and runs one example and checks what it does. Prints PASS and returns when every check
# passes, and prints FAIL with the reason and exits with code 1 otherwise.
#
#   $1  the path of the jsn compiler to test
#   $2  the entry module of the example, relative to the repository root
#   $3  the exact output the executable must print, line feeds included
#
run_example_smoke_test() {
  local compiler=$1
  local example=$2
  local expected_output=$3

  local repository_root
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  mkdir -p "$repository_root/tmp"
  smoke_test_work_directory=$(mktemp -d "$repository_root/tmp/smoke-test.XXXXXX")
  trap 'rm -rf "$smoke_test_work_directory"' EXIT
  local executable="$smoke_test_work_directory/program"

  if ! "$compiler" "$repository_root/$example" "$executable"; then
    echo "FAIL: The compiler could not compile $example." >&2
    exit 1
  fi
  if [ ! -x "$executable" ]; then
    echo "FAIL: The compiler wrote no executable file at $executable." >&2
    exit 1
  fi

  local exit_code
  set +e
  "$executable" > "$smoke_test_work_directory/output.txt"
  exit_code=$?
  set -e
  if [ "$exit_code" -ne 0 ]; then
    echo "FAIL: The executable for $example exited with code $exit_code instead of 0." >&2
    exit 1
  fi
  printf '%s' "$expected_output" > "$smoke_test_work_directory/expected.txt"
  if ! cmp -s "$smoke_test_work_directory/expected.txt" "$smoke_test_work_directory/output.txt"; then
    echo "FAIL: The executable for $example printed the wrong output. The differences:" >&2
    diff "$smoke_test_work_directory/expected.txt" "$smoke_test_work_directory/output.txt" >&2 || true
    exit 1
  fi

  local full_exit_code
  set +e
  "$executable" > /dev/full
  full_exit_code=$?
  set -e
  if [ "$full_exit_code" -ne 1 ]; then
    echo "FAIL: Writing to /dev/full gave exit code $full_exit_code instead of 1 for $example." >&2
    exit 1
  fi

  echo "PASS: $example compiled, printed what it should and exited with code 0."
}
