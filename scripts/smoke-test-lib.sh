#!/usr/bin/env bash
#
# Shared steps for the smoke tests of the examples. A smoke test sources this file. Most call
# run_example_smoke_test with the compiler, the entry module of an example and the exact output
# the example prints. A test whose example needs other checks calls the smaller steps
# smoke_test_compile, smoke_test_check_write_failure and smoke_test_run_until_stack_overflow
# itself.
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
# Runs the executable from smoke_test_compile with a standard output that every write fails on,
# and checks it exits with code 1. On Linux that is /dev/full. macOS has no /dev/full, and Git
# Bash's /dev/full exists only for programs built for Git Bash, so on macOS and Windows it is a
# file opened only for reading. Prints FAIL with the reason and exits with code 1 otherwise.
#
#   $1  the entry module of the example, for the message
#
smoke_test_check_write_failure() {
  local example=$1

  local failure_exit_code
  set +e
  case "$(uname -s)" in
    Darwin* | MINGW* | MSYS*)
      local read_only_file="$smoke_test_work_directory/read-only.txt"
      : > "$read_only_file"
      "$smoke_test_executable" 1< "$read_only_file"
      failure_exit_code=$?
      ;;
    *)
      "$smoke_test_executable" > /dev/full
      failure_exit_code=$?
      ;;
  esac
  set -e
  if [ "$failure_exit_code" -ne 1 ]; then
    echo "FAIL: A failed write to standard output gave exit code $failure_exit_code instead of 1 for $example." >&2
    exit 1
  fi
}

#
# Runs the executable from smoke_test_compile with its standard output in a file and a 1 MiB
# stack, for an example that recurses until its stack overflows. Sets smoke_test_exit_code to its
# exit code and smoke_test_stack_overflow_exit_codes to the exit codes, separated by spaces, the
# platform gives a process its stack overflow ends, so the test can compare them. The shell's own crash notice goes to
# /dev/null, since the crash is what the test expects.
#
#   $1  the file to write the executable's standard output to
#
smoke_test_run_until_stack_overflow() {
  local output_file=$1

  set +e
  case "$(uname -s)" in
    MINGW* | MSYS*)
      #
      # The executable reserves a 1 MiB stack itself, so it runs with no limit from the shell.
      # Windows ends it with STATUS_STACK_OVERFLOW (0xC00000FD). The MSYS2 runtime under Git Bash
      # turns an NTSTATUS of 0xC0000000 or above into an exit code in pinfo::status_exit, in
      # winsup/cygwin/pinfo.cc: STATUS_ACCESS_VIOLATION becomes SIGSEGV, and a status it does not
      # name, STATUS_STACK_OVERFLOW among them, becomes exit code 127. When the overflow comes
      # inside WriteFile, which can move the stack pointer past the guard page at the end of the
      # stack in one step, Windows ends the process with STATUS_ACCESS_VIOLATION instead, which
      # becomes exit code 139, so a run gives either code.
      #
      { "$smoke_test_executable" > "$output_file"; } 2> /dev/null
      smoke_test_exit_code=$?
      smoke_test_stack_overflow_exit_codes="127 139"
      ;;
    *)
      #
      # The limit keeps the run short and the same on every machine, whatever limit the shell
      # has. The kernel ends the process with SIGSEGV, which the shell reports as 128 + 11.
      #
      { (ulimit -s 1024 && exec "$smoke_test_executable") > "$output_file"; } 2> /dev/null
      smoke_test_exit_code=$?
      smoke_test_stack_overflow_exit_codes="139"
      ;;
  esac
  set -e
}

#
# Compiles and runs one example and checks that it prints exactly the expected output, exits with
# code 0, and exits with code 1 when a write to standard output fails. Prints PASS and returns when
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

  smoke_test_check_write_failure "$example"

  echo "PASS: $example compiled, printed what it should and exited with code 0."
}

#
# Compiles and runs every example in one folder of examples/language and checks each one. An
# example is a .js file with a .out file of the same name beside it, which holds the exact output
# its executable must print. The other .js files, without a .out file, are modules the examples
# import. An example that ends with an uncaught exception has a .exit-code file beside it with the
# exit code it must end with; every other example must exit with code 0. An example that exits
# with code 0 must also exit with code 1 when a write to standard output fails. Prints PASS or
# FAIL for each example, goes on to the next one after a failure, and exits with code 1 at the end
# when any example failed or the folder holds no example.
#
#   $1  the path of the jsn compiler to test
#   $2  the folder of examples, relative to the repository root
#
run_example_folder_smoke_tests() {
  local compiler=$1
  local folder=$2

  local repository_root
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  mkdir -p "$repository_root/tmp"
  smoke_test_work_directory=$(mktemp -d "$repository_root/tmp/smoke-test.XXXXXX")
  trap 'rm -rf "$smoke_test_work_directory"' EXIT

  #
  # The C locale sorts the paths the same way on every platform, so the examples run and print
  # in the same order everywhere.
  #
  local expected_outputs=()
  local expected_output_file
  while IFS= read -r expected_output_file; do
    expected_outputs+=("$expected_output_file")
  done < <(cd "$repository_root" && find "$folder" -name '*.out' | LC_ALL=C sort)
  if [ "${#expected_outputs[@]}" -eq 0 ]; then
    echo "FAIL: $folder holds no example: no .out file was found." >&2
    exit 1
  fi

  local example_count=0
  local failure_count=0
  local output_file="$smoke_test_work_directory/output.txt"
  local error_file="$smoke_test_work_directory/error.txt"
  for expected_output_file in "${expected_outputs[@]}"; do
    local example="${expected_output_file%.out}.js"
    local exit_code_file="${expected_output_file%.out}.exit-code"
    example_count=$((example_count + 1))
    smoke_test_executable="$smoke_test_work_directory/program-$example_count"

    if ! "$compiler" "$repository_root/$example" "$smoke_test_executable"; then
      echo "FAIL: The compiler could not compile $example." >&2
      failure_count=$((failure_count + 1))
      continue
    fi
    if [ ! -x "$smoke_test_executable" ]; then
      echo "FAIL: The compiler wrote no executable file for $example." >&2
      failure_count=$((failure_count + 1))
      continue
    fi

    local expected_exit_code=0
    if [ -f "$repository_root/$exit_code_file" ]; then
      expected_exit_code=$(tr -d ' \r\n' < "$repository_root/$exit_code_file")
    fi
    local exit_code
    set +e
    "$smoke_test_executable" > "$output_file" 2> "$error_file"
    exit_code=$?
    set -e

    if [ "$exit_code" -ne "$expected_exit_code" ]; then
      echo "FAIL: The executable for $example exited with code $exit_code" \
        "instead of $expected_exit_code. Its standard error:" >&2
      head -n 20 "$error_file" >&2
      failure_count=$((failure_count + 1))
      continue
    fi
    if ! cmp -s "$repository_root/$expected_output_file" "$output_file"; then
      echo "FAIL: The executable for $example printed the wrong output. The differences:" >&2
      diff "$repository_root/$expected_output_file" "$output_file" >&2 || true
      failure_count=$((failure_count + 1))
      continue
    fi

    #
    # smoke_test_check_write_failure exits when the check fails, so it runs in a subshell, which
    # returns its exit code and leaves this loop running.
    #
    if [ "$expected_exit_code" -eq 0 ] && ! (smoke_test_check_write_failure "$example"); then
      failure_count=$((failure_count + 1))
      continue
    fi

    echo "PASS: $example printed what it should and exited with code $expected_exit_code."
  done

  if [ "$failure_count" -ne 0 ]; then
    echo "FAIL: $failure_count of the $example_count examples in $folder failed." >&2
    exit 1
  fi
  echo "PASS: Every example in $folder compiled, printed what it should and exited as it should."
}
