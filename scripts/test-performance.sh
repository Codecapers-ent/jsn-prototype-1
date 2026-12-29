#!/usr/bin/env bash
#
# Runs every performance test, one at a time so they do not slow each other down, with the jsn
# compiler given as the first argument, saves each one's output to a log and writes the overview
# of the results with scripts/write-test-overview.sh. The performance tests are the
# scripts/perf-*.sh scripts other than perf-test-lib.sh. Each test runs with bash, so a script
# that lost its executable bit in a push still runs. Exits with code 1, after printing the log
# of each failed test, when any test misses a target or fails. Any further arguments name tests to
# leave out, such as perf-parallel-scaling, which CI leaves out.
#
# Build the compiler for these tests with -Doptimize=ReleaseSafe, the one build that is not
# debug, as docs/performance.md says, into tmp/release-safe.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target performance-tests "$0" "$@"
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"

if [ "$#" -lt 2 ]; then
  echo "Usage: scripts/test-performance.sh <compiler> <log-directory> [<test-to-skip>...]" >&2
  echo "Runs every performance test with <compiler> and writes the logs to <log-directory>," >&2
  echo "leaving out each <test-to-skip>, such as perf-parallel-scaling." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
log_directory=$(cd "$2" && pwd)
results_file="$log_directory/performance.results"
shift 2
skipped_tests=" $* "

: > "$results_file"
failed=0
for script in "$repository_root"/scripts/perf-*.sh; do
  name=$(basename "$script" .sh)
  if [ "$name" = perf-test-lib ]; then
    continue
  fi
  if [[ "$skipped_tests" == *" $name "* ]]; then
    echo "--- $name skipped"
    continue
  fi
  if bash "$script" "$compiler" > "$log_directory/$name.log" 2>&1; then
    printf 'PASS\t\t%s\n' "$name" >> "$results_file"
  else
    printf 'FAIL\t\t%s (see %s.log)\n' "$name" "$name" >> "$results_file"
    failed=1
  fi
  echo "--- $name.log"
  cat "$log_directory/$name.log"
done

bash "$repository_root/scripts/write-test-overview.sh" "Performance tests" \
  "Each program compiled by the optimized compiler and checked against its targets." \
  "$results_file"
echo "Logs: $log_directory"
if [ "$failed" -ne 0 ]; then
  echo "FAIL: A performance test missed a target." >&2
  exit 1
fi
echo "PASS: Every performance test met its targets."
# The hook holds the tests to CI's targets, times 20 and memory times 1.5 (scripts/test-everything.sh),
# so looser targets or a test left out record nothing.
baseline_partial=""
if [ -n "${skipped_tests// /}" ]; then
  baseline_partial="it left out$skipped_tests"
elif awk -v time="${PERF_TIME_FACTOR:-1}" -v memory="${PERF_MEMORY_FACTOR:-1}" 'BEGIN { exit !(time > 20 || memory > 1.5) }'; then
  baseline_partial="its targets were looser than the hook's"
fi
record_baseline performance-tests "$compiler" "${baseline_partial% }"
