#!/usr/bin/env bash
#
# Shared steps for the smoke tests that check both console streams of the examples. A smoke test
# sources this file and calls run_console_streams_smoke_tests with the compiler and a folder of
# examples. The examples in smoke-test-lib.sh are checked on standard output alone; these are
# checked on standard output, on standard error and on the order of the lines of both.
#

source "$(dirname "${BASH_SOURCE[0]}")/smoke-test-lib.sh"

#
# Checks that a file the executable wrote holds exactly the expected bytes. Prints FAIL with the
# differences and returns 1 otherwise.
#
#   $1  the expected file, relative to the repository root
#   $2  the file the executable wrote
#   $3  what the file holds, for the message, such as "standard output"
#   $4  the entry module of the example, for the message
#
console_streams_compare() {
  local expected_file=$1
  local actual_file=$2
  local description=$3
  local example=$4

  if ! cmp -s "$expected_file" "$actual_file"; then
    echo "FAIL: The executable for $example wrote the wrong $description. The differences:" >&2
    diff "$expected_file" "$actual_file" >&2 || true
    return 1
  fi
}

#
# Compiles and runs one example twice and checks both of its console streams. Returns 1 after
# printing FAIL with the reason when a check fails.
#
#   $1  the path of the jsn compiler to test
#   $2  the entry module of the example, relative to the repository root
#   $3  the exit code the executable must end with
#
console_streams_check_example() {
  local compiler=$1
  local example=$2
  local expected_exit_code=$3

  local repository_root
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  local base="${example%.js}"

  #
  # smoke_test_compile exits when the compile fails, so it runs in a subshell, which returns its
  # exit code to this function. The subshell removes its temporary directory when it ends, so the
  # executable is copied out of it first.
  #
  local executable="$console_streams_work_directory/program-$console_streams_example_count"
  if ! (smoke_test_compile "$compiler" "$example" && cp "$smoke_test_executable" "$executable"); then
    return 1
  fi

  #
  # The first run writes each stream to its own file. The second run writes both streams to one
  # file, opened once, so the lines land in the order the executable wrote them.
  #
  local output_file="$console_streams_work_directory/output.txt"
  local error_file="$console_streams_work_directory/error.txt"
  local all_file="$console_streams_work_directory/all.txt"
  local exit_code
  local all_exit_code
  set +e
  "$executable" > "$output_file" 2> "$error_file"
  exit_code=$?
  "$executable" > "$all_file" 2>&1
  all_exit_code=$?
  set -e

  if [ "$exit_code" -ne "$expected_exit_code" ]; then
    echo "FAIL: The executable for $example exited with code $exit_code" \
      "instead of $expected_exit_code. Its standard error:" >&2
    head -n 20 "$error_file" >&2
    return 1
  fi
  if [ "$all_exit_code" -ne "$expected_exit_code" ]; then
    echo "FAIL: The executable for $example exited with code $all_exit_code instead of" \
      "$expected_exit_code when both streams went to one file." >&2
    return 1
  fi
  console_streams_compare "$repository_root/$base.out" "$output_file" "standard output" "$example" \
    || return 1
  console_streams_compare "$repository_root/$base.err" "$error_file" "standard error" "$example" \
    || return 1
  console_streams_compare "$repository_root/$base.all" "$all_file" \
    "lines, or wrote them in the wrong order, when both streams went to one file" "$example" \
    || return 1
}

#
# Compiles and runs every example in a folder and checks both of its console streams. An example
# is a .js file with a .all file of the same name beside it, which holds what node wrote to
# standard output and standard error together in one file, and with a .out file and a .err file
# beside it, which hold what node wrote to each stream alone. Each executable runs once with each
# stream in its own file and once with both streams in one file, and each file must match byte for
# byte. An example that ends with an uncaught exception has a .exit-code file beside it with the
# exit code it must end with; every other example must exit with code 0. Prints PASS or FAIL for
# each example, goes on to the next one after a failure, and exits with code 1 at the end when any
# example failed or the folder holds no example.
#
#   $1  the path of the jsn compiler to test
#   $2  the folder of examples, relative to the repository root
#
run_console_streams_smoke_tests() {
  local compiler=$1
  local folder=$2

  local repository_root
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  mkdir -p "$repository_root/tmp"
  console_streams_work_directory=$(mktemp -d "$repository_root/tmp/console-streams.XXXXXX")
  trap 'rm -rf "$console_streams_work_directory"' EXIT

  #
  # The C locale sorts the paths the same way on every platform, so the examples run and print
  # in the same order everywhere.
  #
  local combined_output_files=()
  local combined_output_file
  while IFS= read -r combined_output_file; do
    combined_output_files+=("$combined_output_file")
  done < <(cd "$repository_root" && find "$folder" -name '*.all' | LC_ALL=C sort)
  if [ "${#combined_output_files[@]}" -eq 0 ]; then
    echo "FAIL: $folder holds no example: no .all file was found." >&2
    exit 1
  fi

  console_streams_example_count=0
  local failure_count=0
  for combined_output_file in "${combined_output_files[@]}"; do
    local base="${combined_output_file%.all}"
    local example="$base.js"
    console_streams_example_count=$((console_streams_example_count + 1))

    local missing_file=""
    local file
    for file in "$example" "$base.out" "$base.err"; do
      if [ -z "$missing_file" ] && [ ! -f "$repository_root/$file" ]; then
        missing_file=$file
      fi
    done
    if [ -n "$missing_file" ]; then
      echo "FAIL: $combined_output_file has no $missing_file beside it." >&2
      failure_count=$((failure_count + 1))
      continue
    fi

    local expected_exit_code=0
    if [ -f "$repository_root/$base.exit-code" ]; then
      expected_exit_code=$(tr -d ' \r\n' < "$repository_root/$base.exit-code")
    fi

    if ! console_streams_check_example "$compiler" "$example" "$expected_exit_code"; then
      failure_count=$((failure_count + 1))
      continue
    fi
    echo "PASS: $example wrote what it should to both streams, in order," \
      "and exited with code $expected_exit_code."
  done

  if [ "$failure_count" -ne 0 ]; then
    echo "FAIL: $failure_count of the $console_streams_example_count examples in $folder failed." >&2
    exit 1
  fi
  echo "PASS: Every example in $folder wrote what it should to both streams and exited as it should."
}
