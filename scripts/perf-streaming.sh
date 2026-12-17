#!/usr/bin/env bash
#
# Performance test: generates one 256 MiB entry module, almost all of it lines of spaces between
# its statements, compiles it with the jsn compiler given as the first argument and checks the
# compile time and peak memory against their targets, so the tokenizer reads quickly through a
# small buffer however large the file is.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-streaming.sh <compiler>" >&2
  echo "Compiles a generated 256 MiB file with <compiler> and checks its time and memory" >&2
  echo "targets." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start streaming

padding_size=$((256 * 1024 * 1024))
time_target_seconds=1.0
# 12 MiB: the read buffer and the compile's own memory, plus the runtime library file of about
# 3 MiB that the compiler reads before the parse and keeps until the linker has placed it.
memory_target_kib=$((12 * 1024))

{
  echo 'function main() {'
  yes "$(printf '%1023s' '')" | head -c "$padding_size" || true
  echo '  console.log("past 256 MiB of whitespace")'
  echo '}'
  echo 'main()'
} > "$perf_work_directory/main.js"
perf_measure "$1" "$perf_work_directory/main.js" "$perf_work_directory/program"
perf_check "Compile time" "$perf_seconds" "$time_target_seconds" s
perf_check "Peak memory" "$perf_peak_kib" "$memory_target_kib" KiB
perf_test_finish "A 256 MiB file compiled in $perf_seconds s with a peak of $perf_peak_kib KiB."
