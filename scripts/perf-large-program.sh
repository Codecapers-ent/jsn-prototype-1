#!/usr/bin/env bash
#
# Performance test: generates a program of 1,000 modules with 100 functions of 10 console.log
# lines each, about 50 MiB of source and a million statements, compiles it with the jsn
# compiler given as the first argument at the default --parallel count and checks the
# compile time and peak memory against their targets, so every stage keeps up with a large
# program.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-large-program.sh <compiler>" >&2
  echo "Compiles a generated program of a million statements with <compiler> and checks its time" >&2
  echo "and memory targets." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start large-program

time_target_seconds=1.0
memory_target_kib=$((256 * 1024))

perf_generate_program "$perf_work_directory" 1000 100 10
perf_measure "$1" "$perf_work_directory/main.js" "$perf_work_directory/program"
perf_check "Compile time" "$perf_seconds" "$time_target_seconds" s
perf_check "Peak memory" "$perf_peak_kib" "$memory_target_kib" KiB
perf_test_finish \
  "A million statements compiled in $perf_seconds s with a peak of $perf_peak_kib KiB."
