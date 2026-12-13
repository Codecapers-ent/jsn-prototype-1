#!/usr/bin/env bash
#
# Performance test: generates a program whose entry module imports 5,000 small modules, compiles
# it with the jsn compiler given as the first argument and checks the compile time and peak memory
# against their targets, so the cost of each file (opening it, queueing it, resolving its imports)
# stays small.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-many-modules.sh <compiler>" >&2
  echo "Compiles a generated program of 5,000 small modules with <compiler> and checks its time" >&2
  echo "and memory targets." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start many-modules

module_count=5000
time_target_seconds=0.25
memory_target_kib=$((32 * 1024))

perf_generate_program "$perf_work_directory" "$module_count" 1 1
perf_measure "$1" "$perf_work_directory/main.js" "$perf_work_directory/program"
perf_check "Compile time" "$perf_seconds" "$time_target_seconds" s
perf_check "Peak memory" "$perf_peak_kib" "$memory_target_kib" KiB
perf_test_finish \
  "$module_count modules compiled in $perf_seconds s with a peak of $perf_peak_kib KiB."
