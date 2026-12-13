#!/usr/bin/env bash
#
# Shared steps for the performance tests. A performance test sources this file, calls
# perf_test_start, generates or picks a program, measures compiles of it with perf_measure and
# checks each measurement against its target with perf_check. perf_test_finish then prints PASS
# or FAIL. Each target is in the test script itself and in docs/performance.md.
#

#
# How many times perf_measure compiles a program. It reports the middle wall time of the runs, so
# one slow run on a busy machine does not fail a test.
#
perf_run_count=3

#
# Makes a new temporary directory under tmp/ for one performance test, removed when the script
# ends, and sets perf_work_directory to it. Checks GNU time is there, because perf_measure needs
# it. Prints FAIL and exits with code 1 when it is not.
#
#   $1  the name of the test, used in the directory's name
#
perf_test_start() {
  local name=$1

  perf_gnu_time=/usr/bin/time
  if [ ! -x "$perf_gnu_time" ]; then
    echo "FAIL: The performance tests need GNU time at $perf_gnu_time." >&2
    exit 1
  fi
  perf_repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  mkdir -p "$perf_repository_root/tmp"
  perf_work_directory=$(mktemp -d "$perf_repository_root/tmp/perf-$name.XXXXXX")
  trap 'rm -rf "$perf_work_directory"' EXIT
  perf_failed=0
}

#
# Writes a generated program into a directory: main.js imports one exported function from each of
# the modules m0.js, m1.js and so on and calls each in turn. Each module's exported function calls
# its first private function, and each private function logs its lines and then calls the next,
# so every function runs and the program prints every line.
#
#   $1  the directory to write into, which must exist
#   $2  the number of imported modules
#   $3  the number of private functions in each module
#   $4  the number of console.log lines in each private function
#
perf_generate_program() {
  local directory=$1
  local module_count=$2
  local function_count=$3
  local log_count=$4

  awk -v directory="$directory" -v module_count="$module_count" \
    -v function_count="$function_count" -v log_count="$log_count" '
    BEGIN {
      main = directory "/main.js"
      for (m = 0; m < module_count; m++) {
        printf "import { e%d } from \"./m%d.js\"\n", m, m > main
      }
      print "function main() {" > main
      for (m = 0; m < module_count; m++) {
        printf "  e%d()\n", m > main
      }
      print "}" > main
      print "main()" > main
      close(main)
      for (m = 0; m < module_count; m++) {
        module = directory "/m" m ".js"
        printf "export function e%d() {\n  f0()\n}\n", m > module
        for (f = 0; f < function_count; f++) {
          printf "function f%d() {\n", f > module
          for (l = 0; l < log_count; l++) {
            printf "  console.log(\"module %d function %d line %d\")\n", m, f, l > module
          }
          if (f + 1 < function_count) {
            printf "  f%d()\n", f + 1 > module
          }
          print "}" > module
        }
        close(module)
      }
    }'
}

#
# Compiles a program perf_run_count times under GNU time and sets perf_seconds to the middle wall
# time and perf_peak_kib to the largest peak memory of the runs. Prints FAIL and exits with code 1
# when a compile fails.
#
#   $@  the arguments to give the compiler, starting with the compiler itself
#
perf_measure() {
  local times_file="$perf_work_directory/times.txt"
  local measurement_file="$perf_work_directory/measurement.txt"
  : > "$times_file"
  perf_peak_kib=0
  local run
  for run in $(seq 1 "$perf_run_count"); do
    if ! "$perf_gnu_time" -f '%e %M' -o "$measurement_file" "$@"; then
      echo "FAIL: The compile failed: $*" >&2
      exit 1
    fi
    local seconds peak_kib
    read -r seconds peak_kib < <(tail -n 1 "$measurement_file")
    echo "$seconds" >> "$times_file"
    if [ "$peak_kib" -gt "$perf_peak_kib" ]; then
      perf_peak_kib=$peak_kib
    fi
  done
  perf_seconds=$(sort -n "$times_file" | sed -n "$(((perf_run_count + 1) / 2))p")
}

#
# Checks one measurement against its target and prints a line saying whether it met it. A missed
# target makes perf_test_finish fail the test, after the test has checked every target.
#
#   $1  what was measured, for the message, such as "compile time"
#   $2  the measurement
#   $3  the target the measurement must not be above
#   $4  the unit of both, for the message, such as "s" or "KiB"
#
perf_check() {
  local label=$1
  local measured=$2
  local target=$3
  local unit=$4

  if awk -v measured="$measured" -v target="$target" 'BEGIN { exit !(measured <= target) }'; then
    echo "MET: $label was $measured $unit, target $target $unit."
  else
    echo "MISSED: $label was $measured $unit, above the target of $target $unit." >&2
    perf_failed=1
  fi
}

#
# Prints PASS with `summary` when every target was met, and prints FAIL and exits with code 1
# otherwise.
#
#   $1  what the test checked, for the PASS line
#
perf_test_finish() {
  local summary=$1

  if [ "$perf_failed" -ne 0 ]; then
    echo "FAIL: A performance target was missed." >&2
    exit 1
  fi
  echo "PASS: $summary"
}
