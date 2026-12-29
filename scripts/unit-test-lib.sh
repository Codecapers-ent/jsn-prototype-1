#!/usr/bin/env bash
#
# The running of the unit test binaries that scripts/test-unit.sh and scripts/test-coverage.sh
# share, so a run under kcov checks every test as the plain run does: each binary runs in the
# background with its output saved to a log, its exit code is kept, and each test's line is read
# into a results file, one category per test file, for scripts/write-test-overview.sh. A binary
# that fails, by a failed test, a leak the test allocator finds, a crash or any other exit code but
# 0, fails the run, and when its log names no failed test, the results say which binary failed.
#
# The caller sets log_directory, results_file and exit_code=0, sources this file, calls
# start_unit_tests for each binary, then finish_unit_tests for each in the same order.
#

#
# Starts one test binary in the background, its output saved to <log_directory>/<binary>.log.
#
#   $1   the binary's name in zig-out/bin
#   $2.. a command to run it under, such as kcov and its arguments, or nothing to run it plainly
#
start_unit_tests() {
  local binary=$1 binary_log="$log_directory/$1.log"
  shift
  (
    set +e
    "$@" "zig-out/bin/$binary" 2>&1 | tee "$binary_log"
    echo "${PIPESTATUS[0]}" > "$binary_log.exit"
  ) &
  echo "$!" > "$binary_log.pid"
}

#
# Waits for one binary, adds its log to <log_directory>/unit-tests.log and its tests to the
# results file, and sets exit_code when it failed.
#
#   $1  the binary's name in zig-out/bin
#   $2  the folder its test files are in, for the results' categories
#
finish_unit_tests() {
  local binary=$1 folder=$2 binary_log="$log_directory/$1.log" binary_exit_code
  wait "$(cat "$binary_log.pid")" || true
  rm -f "$binary_log.pid"
  binary_exit_code=$(cat "$binary_log.exit" 2> /dev/null || echo 1)
  rm -f "$binary_log.exit"
  cat "$binary_log" >> "$log_directory/unit-tests.log"
  # A test that fails with a message prints the message after its name and FAIL on a line of its
  # own, so a test line that ends in neither OK, SKIP nor FAIL waits for that FAIL line.
  awk '
      match($0, /^[0-9]+\/[0-9]+ .+\.test\.test\..+\.\.\./) {
        line = substr($0, 1, RLENGTH - 3)
        sub(/^[0-9]+\/[0-9]+ /, "", line)
        rest = substr($0, RLENGTH + 1)
        split(line, parts, /\.test\.test\./)
        if (rest ~ /^(OK|SKIP|FAIL)/) {
          status = rest; sub(/ .*/, "", status)
          printf "%s\t%s\t%s\n", status, parts[1], parts[2]
          pending = ""
        } else {
          pending = parts[1] "\t" parts[2]
        }
        next
      }
      /^FAIL \(/ && pending != "" { printf "FAIL\t%s\n", pending; pending = "" }
    ' "$binary_log" \
    | awk -F '\t' -v folder="$folder" 'BEGIN { OFS = "\t" } {
        status = "FAIL"
        if ($1 == "OK" || $1 == "SKIP") { status = "PASS" }
        category = $2
        gsub(/\./, "/", category)
        print status, folder "/" category ".test.zig", $3
      }' >> "$results_file"
  if [ "$binary_exit_code" -ne 0 ]; then
    exit_code=$binary_exit_code
    if ! grep -q "^FAIL" "$results_file"; then
      printf 'FAIL\t\t%s exited with code %d (see the log)\n' "$binary" "$binary_exit_code" \
        >> "$results_file"
    fi
  fi
}
