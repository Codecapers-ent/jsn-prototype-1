#!/usr/bin/env bash
#
# Performance test: compiles examples/hello.js with the jsn compiler given as the first argument
# and checks the compile time and peak memory against their targets, so the cost of starting the
# compiler and its workers stays small.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-hello.sh <compiler>" >&2
  echo "Compiles examples/hello.js with <compiler> and checks its time and memory targets." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start hello

time_target_seconds=0.05
#
# 12 MiB leaves room for the Windows runner, which counts about 5 MiB more than Linux for the same
# compile of hello.js. The compiler copies the runtime library's machine code from its file as it
# writes the executable, so the library's size adds little.
#
memory_target_kib=$((12 * 1024))

perf_measure "$1" "$perf_repository_root/examples/hello.js" "$perf_work_directory/program"
perf_check "Compile time" "$perf_seconds" "$time_target_seconds" s
perf_check "Peak memory" "$perf_peak_kib" "$memory_target_kib" KiB
perf_test_finish "hello.js compiled in $perf_seconds s with a peak of $perf_peak_kib KiB."
