#!/usr/bin/env bash
#
# Runs the smoke test of every example, as many at once as the machine has processors, with the
# jsn compiler given as the first argument, saves each one's output to a log and writes the
# overview of the results with scripts/write-test-overview.sh. The smoke tests are the
# scripts/test-*.sh scripts other than this one, test-unit.sh, test-coverage.sh,
# test-performance.sh and test-smoke.sh, which checks the examples it is given and would run every
# smoke test a second time. Each smoke test runs with bash, so a script that lost its executable
# bit in a push still runs its examples. Exits with code 1, after printing the log of each failed
# smoke test, when any smoke test fails. Any further arguments name
# smoke tests to leave out, such as test-targets, which CI leaves out.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target smoke-tests "$0" "$@"
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"

if [ "$#" -lt 2 ]; then
  echo "Usage: scripts/test-examples.sh <compiler> <log-directory> [<test-to-skip>...]" >&2
  echo "Runs every example's smoke test with <compiler> and writes the logs to <log-directory>," >&2
  echo "leaving out each <test-to-skip>, such as test-targets." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
log_directory=$(cd "$2" && pwd)
results_file="$log_directory/examples.results"
shift 2
skipped_tests=" $* "

smoke_tests=()
for script in "$repository_root"/scripts/test-*.sh; do
  case "$(basename "$script")" in
    test-examples.sh | test-unit.sh | test-coverage.sh | test-performance.sh | test-smoke.sh | test-everything.sh) ;;
    *)
      if [[ "$skipped_tests" == *" $(basename "$script" .sh) "* ]]; then
        echo "--- $(basename "$script" .sh) skipped"
      else
        smoke_tests+=("$script")
      fi
      ;;
  esac
done

#
# Each smoke test works in its own temporary directory, so they can run side by side. They run as
# many at once as the machine has processors, as scripts/test-smoke.sh runs them: starting all of
# them at once puts over a hundred compiles and runs on a runner with a few processors, and an
# example can then stall for hundreds of milliseconds between two timers, so its timers fire in
# another order than under node and its output differs. Each one writes its exit code to
# <name>.status next to its log.
#
for script in "${smoke_tests[@]}"; do
  rm -f "$log_directory/$(basename "$script" .sh).status"
done
job_count=$(getconf _NPROCESSORS_ONLN 2> /dev/null || sysctl -n hw.ncpu 2> /dev/null || echo 4)
printf '%s\n' "${smoke_tests[@]}" | xargs -P "$job_count" -I {} bash -c \
  'name=$(basename "$1" .sh); status=0; bash "$1" "$2" > "$3/$name.log" 2>&1 || status=$?; \
    echo "$status" > "$3/$name.status"' _ {} "$compiler" "$log_directory"

: > "$results_file"
failed=0
for index in "${!smoke_tests[@]}"; do
  name=$(basename "${smoke_tests[$index]}" .sh)
  status=$(cat "$log_directory/$name.status" 2> /dev/null || echo 1)
  #
  # A smoke test that failed without writing a line never ran its examples: Git Bash on Windows
  # can fail to start a script when many start at once. It runs once more, alone.
  #
  if [ "$status" -ne 0 ] && [ ! -s "$log_directory/$name.log" ]; then
    echo "--- $name failed with exit code $status and an empty log, so it runs once more" >&2
    status=0
    bash "${smoke_tests[$index]}" "$compiler" > "$log_directory/$name.log" 2>&1 || status=$?
  fi
  if [ "$status" -eq 0 ]; then
    printf 'PASS\t\t%s\n' "$name" >> "$results_file"
  else
    printf 'FAIL\t\t%s (see %s.log)\n' "$name" "$name" >> "$results_file"
    echo "--- $name.log" >&2
    cat "$log_directory/$name.log" >&2
    failed=1
  fi
done

bash "$repository_root/scripts/write-test-overview.sh" "Smoke tests" \
  "Each example compiled, run and checked for its exact output and exit codes." "$results_file"
echo "Logs: $log_directory"
if [ "$failed" -ne 0 ]; then
  echo "FAIL: A smoke test failed." >&2
  exit 1
fi
echo "PASS: Every smoke test passed."
baseline_partial=""
if [ -n "${skipped_tests// /}" ]; then
  baseline_partial="it left out$skipped_tests"
fi
record_baseline smoke-tests "$compiler" "${baseline_partial% }"
