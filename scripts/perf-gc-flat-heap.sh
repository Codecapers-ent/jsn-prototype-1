#!/usr/bin/env bash
#
# Performance test: compiles each long program in scripts/perf-gc-programs with the jsn compiler
# given as the first argument, runs it for a short and a four times longer number of rounds, and
# checks that it prints what node v26 prints, that the longer run's peak memory is no more than a
# little above the shorter one's, and that the longer run meets its time target. Each round makes
# values that nothing keeps once the round ends, so a value the collector never frees, or memory
# outside the heap that never goes with its object, shows as memory that grows with the rounds
# (docs/garbage-collection.md, "Testing the collector").
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/perf-gc-flat-heap.sh <compiler>" >&2
  echo "Compiles the long programs in scripts/perf-gc-programs with <compiler> and checks that" >&2
  echo "their memory stays flat as they run longer." >&2
  exit 2
fi
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start gc-flat-heap

short_rounds=20
long_rounds=80
# The longer run may peak this much above the shorter one: the heap collects once 8 MiB more than
# its live data was allocated, so a run's peak depends a little on where the last collection fell.
growth_target_kib=$((8 * 1024))
# Each long run takes under 2 s on the development machine with ReleaseSafe.
time_target_seconds=4

measure="$(dirname "$1")/measure"
if [ ! -x "$measure" ]; then
  echo "FAIL: The performance tests need measure at $measure, which zig build builds beside the compiler." >&2
  exit 1
fi
measurement_file="$perf_work_directory/measurement.txt"
summary=""
for program in "$perf_repository_root"/scripts/perf-gc-programs/*.js; do
  name=$(basename "$program" .js)
  executable="$perf_work_directory/$name"
  if ! "$1" "$program" "$executable" > "$perf_work_directory/$name.compile.txt" 2>&1; then
    echo "FAIL: $name.js did not compile:" >&2
    cat "$perf_work_directory/$name.compile.txt" >&2
    exit 1
  fi
  expected=$(node "$program" "$short_rounds")
  peaks=()
  seconds=0
  for rounds in "$short_rounds" "$long_rounds"; do
    if ! "$measure" "$measurement_file" "$executable" "$rounds" > "$perf_work_directory/$name.out" 2>&1; then
      echo "FAIL: $name.js ended with an error after $rounds rounds:" >&2
      cat "$perf_work_directory/$name.out" >&2
      exit 1
    fi
    if [ "$(cat "$perf_work_directory/$name.out")" != "$expected" ]; then
      echo "FAIL: $name.js printed other output than node's after $rounds rounds:" >&2
      diff <(echo "$expected") "$perf_work_directory/$name.out" >&2 || true
      exit 1
    fi
    read -r seconds peak_kib < "$measurement_file"
    peaks+=("$peak_kib")
  done
  growth_kib=$((peaks[1] - peaks[0]))
  perf_check "$name.js's peak memory growth from $short_rounds to $long_rounds rounds" "$growth_kib" "$growth_target_kib" KiB
  perf_check "$name.js's time for $long_rounds rounds" "$seconds" "$time_target_seconds" s
  summary="$summary $name ${peaks[0]}/${peaks[1]} KiB,"
done
perf_test_finish "Every long program's memory stayed flat (peak at $short_rounds/$long_rounds rounds:${summary%,})."
