#!/usr/bin/env bash
#
# Performance test: generates a program of 500 modules with 100 functions of 10 console.log lines
# each, compiles it with the jsn compiler given as the first argument with --parallel 1 and with
# the default count, and checks that the default count takes at most a target share of the time
# one worker takes, so loading in parallel pays off on a machine with more than one CPU.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-parallel-scaling.sh <compiler>" >&2
  echo "Compiles a generated program with one worker and with the default count with <compiler>" >&2
  echo "and checks the default count is faster by its target." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start parallel-scaling

cpu_count=$(nproc)
if [ "$cpu_count" -lt 2 ]; then
  echo "FAIL: This test needs at least 2 CPUs, and this machine has $cpu_count." >&2
  exit 1
fi
time_share_target=0.80

#
# Two CPUs that are two threads of one core share that core, so the log says which kind of CPUs
# the machine has, where lscpu can tell.
#
if command -v lscpu > /dev/null; then
  threads_per_core=$(lscpu | awk -F: '/^Thread\(s\) per core/ { gsub(/ /, "", $2); print $2 }')
  echo "This machine has $cpu_count CPUs, ${threads_per_core:-an unknown number of} threads per core."
fi

perf_generate_program "$perf_work_directory" 500 100 10
perf_measure "$1" --parallel 1 "$perf_work_directory/main.js" "$perf_work_directory/one"
one_worker_seconds=$perf_seconds
perf_measure "$1" "$perf_work_directory/main.js" "$perf_work_directory/default"
default_seconds=$perf_seconds
time_share=$(awk -v part="$default_seconds" -v whole="$one_worker_seconds" \
  'BEGIN { printf "%.2f", part / whole }')
echo "One worker took $one_worker_seconds s and the default count $default_seconds s" \
  "on $cpu_count CPUs."
perf_check "The time at the default count" "$time_share" "$time_share_target" \
  "times the one-worker time"
perf_test_finish \
  "The default count took $time_share times the one-worker time on $cpu_count CPUs."
