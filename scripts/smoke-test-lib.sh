#!/usr/bin/env bash
#
# Shared steps for the smoke tests of the examples. A smoke test sources this file. Most call
# run_example_smoke_test with the compiler, the entry module of an example and the exact output
# the example prints. A test whose example needs other checks calls the smaller steps
# smoke_test_compile and smoke_test_check_dev_full itself.
#

#
# Compiles one example into a new temporary directory under tmp/, which is removed when the
# script ends. Sets smoke_test_work_directory to that directory and smoke_test_executable to the
# executable. Prints FAIL with the reason and exits with code 1 when the compile fails.
#
#   $1  the path of the jsn compiler to test
#   $2  the entry module of the example, relative to the repository root
#
smoke_test_compile() {
  local compiler=$1
  local example=$2

  local repository_root
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  mkdir -p "$repository_root/tmp"
  smoke_test_work_directory=$(mktemp -d "$repository_root/tmp/smoke-test.XXXXXX")
  trap 'rm -rf "$smoke_test_work_directory"' EXIT
  smoke_test_executable="$smoke_test_work_directory/program"

  if ! "$compiler" "$repository_root/$example" "$smoke_test_executable"; then
    echo "FAIL: The compiler could not compile $example." >&2
    exit 1
  fi
  if [ ! -x "$smoke_test_executable" ]; then
    echo "FAIL: The compiler wrote no executable file at $smoke_test_executable." >&2
    exit 1
  fi
}

#
# Runs the executable from smoke_test_compile with standard output on /dev/full and checks it
# exits with code 1, because its first write fails there. Prints FAIL with the reason and exits
# with code 1 otherwise.
#
#   $1  the entry module of the example, for the message
#
smoke_test_check_dev_full() {
  local example=$1

  local full_exit_code
  set +e
  "$smoke_test_executable" > /dev/full
  full_exit_code=$?
  set -e
  if [ "$full_exit_code" -ne 1 ]; then
    echo "FAIL: Writing to /dev/full gave exit code $full_exit_code instead of 1 for $example." >&2
    exit 1
  fi
}

#
# Compiles and runs one example and checks that it prints exactly the expected output, exits with
# code 0, and exits with code 1 when standard output is /dev/full. Prints PASS and returns when
# every check passes, and prints FAIL with the reason and exits with code 1 otherwise.
#
#   $1  the path of the jsn compiler to test
#   $2  the entry module of the example, relative to the repository root
#   $3  the exact output the executable must print, line feeds included
#
run_example_smoke_test() {
  local compiler=$1
  local example=$2
  local expected_output=$3

  smoke_test_compile "$compiler" "$example"

  local exit_code
  set +e
  "$smoke_test_executable" > "$smoke_test_work_directory/output.txt"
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

  smoke_test_check_dev_full "$example"

  echo "PASS: $example compiled, printed what it should and exited with code 0."
}
