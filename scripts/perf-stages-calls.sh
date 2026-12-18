#!/usr/bin/env bash
#
# Performance test: generates a program of 1,000 modules with 100 exported functions of 10 calls
# each, a million calls to functions in other modules, compiles it with the jsn compiler given as
# the first argument and --timings, and checks the time of each stage of the compile against its
# target for the platform it runs on, and the peak memory against its target, so resolving and
# generating calls keep up with a large program on every platform.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-stages-calls.sh <compiler>" >&2
  echo "Compiles a generated program of a million cross-module calls with <compiler> and checks" >&2
  echo "the time of each stage against its target." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start stages-calls

#
# The target in seconds for each stage on each platform. docs/performance.md explains them.
#
stage_targets="
platform          load  resolve  layout  generate  free  write
x86_64-linux      0.30  0.12     0.05    0.05      0.05  0.10
aarch64-linux     0.20  0.10     0.05    0.05      0.05  0.10
x86_64-macos      0.40  0.18     0.05    0.08      0.05  0.10
aarch64-macos     0.20  0.06     0.05    0.05      0.05  0.10
x86_64-windows    0.35  0.12     0.05    0.05      0.05  0.10
"
memory_target_kib=$((256 * 1024))

#
# The modules to generate. On aarch64 a call reaches 128 MiB at most, and a million calls make an
# executable of about 200 MB, so aarch64 compiles half of the program: 500 modules, half a million
# calls. docs/scope.md lists the limit.
#
case "$(uname -m)" in
  aarch64 | arm64) module_count=500 ;;
  *) module_count=1000 ;;
esac

perf_generate_call_program "$perf_work_directory" "$module_count" 100 10
perf_measure_stages "$1" "$perf_work_directory/main.js" "$perf_work_directory/program"
perf_check_stages "$stage_targets"
perf_check "Peak memory" "$perf_peak_kib" "$memory_target_kib" KiB
perf_test_finish \
  "Every stage of a million-call compile met its target on $perf_platform."
