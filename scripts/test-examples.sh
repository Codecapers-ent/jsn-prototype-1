#!/usr/bin/env bash
#
# Runs the smoke test of every example, all at once, with the jsn compiler given as the first
# argument, saves each one's output to a log and writes the overview of the results with
# scripts/write-test-overview.sh. The smoke tests are the scripts/test-*.sh scripts other than
# this one, test-unit.sh, test-coverage.sh and test-performance.sh. Exits with code 1, after printing the log of each
# failed smoke test, when any smoke test fails.
#

set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "Usage: scripts/test-examples.sh <compiler> <log-directory>" >&2
  echo "Runs every example's smoke test with <compiler> and writes the logs to <log-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
log_directory=$(cd "$2" && pwd)
results_file="$log_directory/examples.results"

smoke_tests=()
for script in "$repository_root"/scripts/test-*.sh; do
  case "$(basename "$script")" in
    test-examples.sh | test-unit.sh | test-coverage.sh | test-performance.sh) ;;
    *) smoke_tests+=("$script") ;;
  esac
done

#
# Each smoke test works in its own temporary directory, so they all run at once.
#
process_ids=()
for script in "${smoke_tests[@]}"; do
  name=$(basename "$script" .sh)
  "$script" "$compiler" > "$log_directory/$name.log" 2>&1 &
  process_ids+=("$!")
done

: > "$results_file"
failed=0
for index in "${!smoke_tests[@]}"; do
  name=$(basename "${smoke_tests[$index]}" .sh)
  if wait "${process_ids[$index]}"; then
    printf 'PASS\t\t%s\n' "$name" >> "$results_file"
  else
    printf 'FAIL\t\t%s (see %s.log)\n' "$name" "$name" >> "$results_file"
    echo "--- $name.log" >&2
    cat "$log_directory/$name.log" >&2
    failed=1
  fi
done

"$repository_root/scripts/write-test-overview.sh" "Smoke tests" \
  "Each example compiled, run and checked for its exact output and exit codes." "$results_file"
echo "Logs: $log_directory"
if [ "$failed" -ne 0 ]; then
  echo "FAIL: A smoke test failed." >&2
  exit 1
fi
echo "PASS: Every smoke test passed."
