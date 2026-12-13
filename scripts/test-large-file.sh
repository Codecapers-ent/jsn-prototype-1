#!/usr/bin/env bash
#
# Smoke test: generates a program of two modules, each 64 MiB, almost all of it whitespace between
# its statements, compiles it with the jsn compiler given as the first argument under the measure
# command beside it and checks that the compiler's peak memory stayed under 32 MiB, half the size
# of either file. The compiler streams each file and keeps only names and messages, so a file
# larger than the memory it uses still compiles. It then runs the executable and checks its output
# and exit codes, including the failure exit through smoke_test_check_write_failure in
# scripts/smoke-test-lib.sh.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-large-file.sh <compiler>" >&2
  echo "Compiles a generated program of two 64 MiB files with <compiler> and checks its output" >&2
  echo "and the compiler's peak memory." >&2
  exit 2
fi
compiler=$1
measure="$(dirname "$compiler")/measure"
if [ ! -x "$measure" ]; then
  echo "FAIL: This test needs measure at $measure, which zig build builds beside the compiler, to measure the compiler's peak memory." >&2
  exit 1
fi

repository_root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$repository_root/tmp"
work_directory=$(mktemp -d "$repository_root/tmp/test-large-file.XXXXXX")
trap 'rm -rf "$work_directory"' EXIT

padding_size=$((64 * 1024 * 1024))
memory_limit_kib=$((32 * 1024))

#
# Writes padding_size bytes of whitespace: lines of 1023 spaces, each ending in a line feed, so
# the compiler counts many lines and long columns.
#
write_padding() {
  yes "$(printf '%1023s' '')" | head -c "$padding_size" || true
}

{
  echo 'import { far } from "./far.js"'
  write_padding
  echo 'function main() {'
  echo '  console.log("start of main.js")'
  write_padding
  echo '  far()'
  echo '  console.log("end of main.js")'
  echo '}'
  echo 'main()'
} > "$work_directory/main.js"
{
  echo 'export function far() {'
  write_padding
  echo '  console.log("far.js, past 64 MiB of whitespace")'
  echo '}'
} > "$work_directory/far.js"

executable="$work_directory/program"
if ! "$measure" "$work_directory/measurement.txt" \
  "$compiler" "$work_directory/main.js" "$executable"; then
  echo "FAIL: The compiler could not compile the generated program." >&2
  exit 1
fi
read -r _ peak_kib < "$work_directory/measurement.txt"
if [ "$peak_kib" -ge "$memory_limit_kib" ]; then
  echo "FAIL: The compiler's peak memory was $peak_kib KiB, not under $memory_limit_kib KiB." >&2
  exit 1
fi

set +e
"$executable" > "$work_directory/output.txt"
exit_code=$?
set -e
if [ "$exit_code" -ne 0 ]; then
  echo "FAIL: The executable exited with code $exit_code instead of 0." >&2
  exit 1
fi
printf 'start of main.js\nfar.js, past 64 MiB of whitespace\nend of main.js\n' \
  > "$work_directory/expected.txt"
if ! cmp -s "$work_directory/expected.txt" "$work_directory/output.txt"; then
  echo "FAIL: The executable printed the wrong output. The differences:" >&2
  diff "$work_directory/expected.txt" "$work_directory/output.txt" >&2 || true
  exit 1
fi

source "$repository_root/scripts/smoke-test-lib.sh"
smoke_test_work_directory=$work_directory
smoke_test_executable=$executable
smoke_test_check_write_failure "the generated program"

echo "PASS: Two 64 MiB files compiled with a peak of $peak_kib KiB, and the executable printed what it should."
