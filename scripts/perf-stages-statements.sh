#!/usr/bin/env bash
#
# Performance test: generates the program of perf-large-program.sh, 1,000 modules with 100
# functions of 10 console.log lines each, a million statements, compiles it with the jsn compiler
# given as the first argument and --timings, and checks the time of each stage of the compile
# against its target for the platform it runs on, and the peak memory against its target, so code
# generation and every other stage keep up with a large program on every platform.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-stages-statements.sh <compiler>" >&2
  echo "Compiles a generated program of a million statements with <compiler> and checks the time" >&2
  echo "of each stage against its target." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start stages-statements

#
# The target in seconds for each stage on each platform. docs/performance.md explains them.
#
stage_targets="
platform          load  resolve  layout  generate  free  write
x86_64-linux      0.60  0.20     0.10    0.30      0.20  0.30
aarch64-linux     0.60  0.20     0.10    0.30      0.20  0.30
x86_64-macos      1.50  0.50     0.25    0.75      0.50  1.00
aarch64-macos     0.60  0.20     0.10    0.30      0.20  0.30
x86_64-windows    1.50  0.50     0.25    0.75      0.50  1.00
aarch64-windows   1.50  0.50     0.25    0.75      0.50  1.00
"
memory_target_kib=$((256 * 1024))

perf_generate_program "$perf_work_directory" 1000 100 10
perf_measure_stages "$1" "$perf_work_directory/main.js" "$perf_work_directory/program"
perf_check_stages "$stage_targets"
perf_check "Peak memory" "$perf_peak_kib" "$memory_target_kib" KiB
perf_test_finish \
  "Every stage of a million-statement compile met its target on $perf_platform."
