#!/usr/bin/env bash
#
# Runs the smoke tests: every example is run with node v26 and compiled with jsn, and the
# executable must behave exactly like node: the same standard output, standard error, order of
# lines across the two, and exit codes. With no example given it runs every smoke test script
# (scripts/test-*.sh but the unit, coverage, performance and overview ones) at once, prints PASS or
# FAIL for each and a summary, and prints the output of each failed one. Given examples or folders,
# it checks just those, one by one, with a diff for each difference. Each smoke test script runs
# with bash, so a script that lost its executable bit in a push still runs its examples.
#

set -euo pipefail

if [ "$#" -lt 1 ]; then
  echo "Usage: scripts/test-smoke.sh <compiler> [<example-or-folder>...]" >&2
  echo "Checks that each example compiled with <compiler> behaves exactly like it does under" >&2
  echo "node v26. With no <example-or-folder>, runs every smoke test script; otherwise checks" >&2
  echo "the given .js files and every .js file in the given folders." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
shift

source "$repository_root/scripts/smoke-test-lib.sh"

if [ "$#" -gt 0 ]; then
  run_example_smoke_tests "$compiler" "$@"
  exit 0
fi

smoke_test_require_node || exit 1
mkdir -p "$repository_root/tmp"
log_directory=$(mktemp -d "$repository_root/tmp/smoke-logs.XXXXXX")

scripts=()
for script in "$repository_root"/scripts/test-*.sh; do
  case "$(basename "$script")" in
    test-smoke.sh | test-examples.sh | test-unit.sh | test-coverage.sh | test-performance.sh | test-everything.sh) ;;
    *) scripts+=("$script") ;;
  esac
done

if [ ! -f "$compiler" ]; then
  echo "FAIL: There is no compiler at $compiler. Build it with zig build and pass zig-out/bin/jsn." >&2
  exit 1
fi
if [ ! -f "${ACORN_DIRECTORY:-$repository_root/tmp/node-tools}/node_modules/acorn/package.json" ]; then
  echo "FAIL: The syntax tests need acorn. Run scripts/install-acorn.sh once, then run this again." >&2
  exit 1
fi

#
# The scripts run in parallel, as many at once as the machine has processors, each with its own
# log. Running all of them at once would make examples run out of time on a small machine.
#
job_count=$(getconf _NPROCESSORS_ONLN 2> /dev/null || sysctl -n hw.ncpu 2> /dev/null || echo 4)
printf '%s\n' "${scripts[@]}" | xargs -P "$job_count" -I {} bash -c \
  'name=$(basename "$1" .sh); if bash "$1" "$2" > "$3/$name.log" 2>&1; then echo 0; else echo 1; fi \
    > "$3/$name.status"' _ {} "$compiler" "$log_directory"

failed_scripts=()
for script in "${scripts[@]}"; do
  name=$(basename "$script" .sh)
  if [ "$(cat "$log_directory/$name.status" 2> /dev/null)" = "0" ]; then
    echo "PASS: $name"
  else
    echo "FAIL: $name"
    failed_scripts+=("$name")
  fi
done

for name in ${failed_scripts[@]+"${failed_scripts[@]}"}; do
  echo
  echo "--- $name (log: $log_directory/$name.log)"
  grep -v '^PASS: ' "$log_directory/$name.log" || true
done

passed_example_count=$(cat "$log_directory"/*.log | grep -c '^PASS: examples/' || true)
failed_example_count=$(cat "$log_directory"/*.log | grep -c '^FAIL: examples/' || true)
echo
echo "Examples: $passed_example_count behaved like node, $failed_example_count did not."
echo "Scripts: $((${#scripts[@]} - ${#failed_scripts[@]})) of ${#scripts[@]} passed."
echo "Logs: $log_directory"
if [ "${#failed_scripts[@]}" -ne 0 ]; then
  echo "FAIL: ${#failed_scripts[@]} smoke test scripts failed." >&2
  exit 1
fi
echo "PASS: Every smoke test passed."
