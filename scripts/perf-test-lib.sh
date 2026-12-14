#!/usr/bin/env bash
#
# Shared steps for the performance tests. A performance test sources this file, calls
# perf_test_start, generates or picks a program, measures compiles of it with perf_measure, or
# with perf_measure_stages to time each stage, and checks each measurement against its target
# with perf_check or perf_check_stages. perf_test_finish then prints PASS or FAIL. Each target is
# in the test script itself and in docs/performance.md.
#

#
# How many times perf_measure compiles a program. It reports the middle wall time of the runs, so
# one slow run on a busy machine does not fail a test.
#
perf_run_count=3

#
# How much looser the targets are in CI, where GitHub sets CI to true. The shared runners of
# GitHub Actions run the compiler several times slower than a quiet machine, and their timings
# vary from run to run, so CI multiplies each time target by perf_time_factor and each memory
# target by perf_memory_factor. A local run keeps the targets as they are. PERF_TIME_FACTOR and
# PERF_MEMORY_FACTOR set either factor anywhere.
#
if [ "${CI:-}" = "true" ]; then
  perf_time_factor=${PERF_TIME_FACTOR:-20}
  perf_memory_factor=${PERF_MEMORY_FACTOR:-1.5}
else
  perf_time_factor=${PERF_TIME_FACTOR:-1}
  perf_memory_factor=${PERF_MEMORY_FACTOR:-1}
fi

#
# Makes a new temporary directory under tmp/ for one performance test, removed when the script
# ends, and sets perf_work_directory to it.
#
#   $1  the name of the test, used in the directory's name
#
perf_test_start() {
  local name=$1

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
# Writes a generated program of cross-module calls into a directory: main.js imports the first
# function of each of the modules m0.js, m1.js and so on and calls each in turn. Each module
# m<m>.js exports the functions m<m>f0, m<m>f1 and so on, and each of them calls functions of the
# next module, which the module imports, spread so every function of the next module is called.
# The last module calls the first. The first function of each module also logs one line. The
# program is for compiling, not running: its calls go round the modules for ever.
#
#   $1  the directory to write into, which must exist
#   $2  the number of modules
#   $3  the number of functions in each module
#   $4  the number of calls in each function
#
perf_generate_call_program() {
  local directory=$1
  local module_count=$2
  local function_count=$3
  local call_count=$4

  awk -v directory="$directory" -v module_count="$module_count" \
    -v function_count="$function_count" -v call_count="$call_count" '
    BEGIN {
      main = directory "/main.js"
      for (m = 0; m < module_count; m++) {
        printf "import { m%df0 } from \"./m%d.js\"\n", m, m > main
      }
      print "function main() {" > main
      for (m = 0; m < module_count; m++) {
        printf "  m%df0()\n", m > main
      }
      print "}" > main
      print "main()" > main
      close(main)
      for (m = 0; m < module_count; m++) {
        module = directory "/m" m ".js"
        next_module = (m + 1) % module_count
        printf "import { " > module
        for (f = 0; f < function_count; f++) {
          printf "%sm%df%d", (f > 0 ? ", " : ""), next_module, f > module
        }
        printf " } from \"./m%d.js\"\n", next_module > module
        for (f = 0; f < function_count; f++) {
          printf "export function m%df%d() {\n", m, f > module
          if (f == 0) {
            printf "  console.log(\"module %d\")\n", m > module
          }
          for (c = 0; c < call_count; c++) {
            printf "  m%df%d()\n", next_module, (f * call_count + c) % function_count > module
          }
          print "}" > module
        }
        close(module)
      }
    }'
}

#
# Compiles a program perf_run_count times under the measure command beside the compiler, which
# zig build builds, and sets perf_seconds to the middle wall time and perf_peak_kib to the largest
# peak memory of the runs. Prints FAIL and exits with code 1 when measure is missing or a compile
# fails.
#
#   $@  the arguments to give the compiler, starting with the compiler itself
#
perf_measure() {
  local measure
  measure="$(dirname "$1")/measure"
  if [ ! -x "$measure" ]; then
    echo "FAIL: The performance tests need measure at $measure, which zig build builds beside the compiler." >&2
    exit 1
  fi
  local times_file="$perf_work_directory/times.txt"
  local measurement_file="$perf_work_directory/measurement.txt"
  : > "$times_file"
  perf_peak_kib=0
  local run
  for run in $(seq 1 "$perf_run_count"); do
    if ! "$measure" "$measurement_file" "$@"; then
      echo "FAIL: The compile failed: $*" >&2
      exit 1
    fi
    local seconds peak_kib
    read -r seconds peak_kib < "$measurement_file"
    echo "$seconds" >> "$times_file"
    if [ "$peak_kib" -gt "$perf_peak_kib" ]; then
      perf_peak_kib=$peak_kib
    fi
  done
  perf_seconds=$(sort -n "$times_file" | sed -n "$(((perf_run_count + 1) / 2))p")
}

#
# The stages of a compile that jsn --timings reports, in the order it reports them.
#
perf_stage_names="load resolve layout generate free write"

#
# Compiles a program perf_run_count times with --timings under the measure command beside the
# compiler, like perf_measure, and sets perf_seconds and perf_peak_kib the same way. It also sets
# perf_platform to the platform the compiler wrote for, which is the one it runs on, and for each
# stage in perf_stage_names sets perf_stage_seconds_<stage> to the middle time of the stage across
# the runs. Prints FAIL and exits with code 1 when measure is missing or a compile fails.
#
#   $@  the arguments to give the compiler, starting with the compiler itself, without --timings
#
perf_measure_stages() {
  local measure
  measure="$(dirname "$1")/measure"
  if [ ! -x "$measure" ]; then
    echo "FAIL: The performance tests need measure at $measure, which zig build builds beside the compiler." >&2
    exit 1
  fi
  local times_file="$perf_work_directory/times.txt"
  local measurement_file="$perf_work_directory/measurement.txt"
  local timings_file="$perf_work_directory/timings.txt"
  local stages_file="$perf_work_directory/stages.txt"
  : > "$times_file"
  : > "$stages_file"
  perf_peak_kib=0
  local run
  for run in $(seq 1 "$perf_run_count"); do
    if ! "$measure" "$measurement_file" "$1" --timings "${@:2}" 2> "$timings_file"; then
      cat "$timings_file" >&2
      echo "FAIL: The compile failed: $1 --timings ${*:2}" >&2
      exit 1
    fi
    cat "$timings_file" >> "$stages_file"
    local seconds peak_kib
    read -r seconds peak_kib < "$measurement_file"
    echo "$seconds" >> "$times_file"
    if [ "$peak_kib" -gt "$perf_peak_kib" ]; then
      perf_peak_kib=$peak_kib
    fi
  done
  local middle=$(((perf_run_count + 1) / 2))
  perf_seconds=$(sort -n "$times_file" | sed -n "${middle}p")
  perf_platform=$(sed -n 's/^Timings in seconds, compiling for \(.*\):$/\1/p' "$timings_file")
  local stage stage_seconds
  for stage in $perf_stage_names; do
    stage_seconds=$(awk -v stage="$stage" '$1 == stage { print $2 }' "$stages_file" |
      sort -n | sed -n "${middle}p")
    printf -v "perf_stage_seconds_$stage" '%s' "$stage_seconds"
  done
  echo "Stage times on $perf_platform, the middle of $perf_run_count compiles:"
  for stage in $perf_stage_names; do
    local name="perf_stage_seconds_$stage"
    echo "  $stage ${!name} s"
  done
}

#
# Checks the time of each stage that perf_measure_stages measured against the targets for the
# platform it ran on, with perf_check. The targets are a table with one line per platform: its
# name, then the target in seconds of each stage in the order of perf_stage_names. A platform with
# no line in the table misses.
#
#   $1  the table of targets
#
perf_check_stages() {
  local table=$1

  local row
  row=$(awk -v platform="$perf_platform" '$1 == platform' <<< "$table")
  if [ -z "$row" ]; then
    echo "MISSED: There are no stage targets for the platform '$perf_platform'." >&2
    perf_failed=1
    return
  fi
  local targets
  read -r -a targets <<< "$row"
  local index=1
  local stage
  for stage in $perf_stage_names; do
    local name="perf_stage_seconds_$stage"
    perf_check "The $stage stage's time on $perf_platform" "${!name}" "${targets[$index]}" s
    index=$((index + 1))
  done
}

#
# Checks one measurement against its target and prints a line saying whether it met it. A missed
# target makes perf_test_finish fail the test, after the test has checked every target.
#
#   $1  what was measured, for the message, such as "compile time"
#   $2  the measurement
#   $3  the target the measurement must not be above, before the CI factor of its unit
#   $4  the unit of both, for the message, such as "s" or "KiB": a target in s is multiplied by
#       perf_time_factor and one in KiB by perf_memory_factor
#
perf_check() {
  local label=$1
  local measured=$2
  local target=$3
  local unit=$4

  local factor=1
  if [ "$unit" = "s" ]; then
    factor=$perf_time_factor
  elif [ "$unit" = "KiB" ]; then
    factor=$perf_memory_factor
  fi
  local note=""
  if [ "$factor" != "1" ]; then
    note=" ($target $unit times $factor in CI)"
    target=$(awk -v target="$target" -v factor="$factor" 'BEGIN { printf "%.10g", target * factor }')
  fi

  if awk -v measured="$measured" -v target="$target" 'BEGIN { exit !(measured <= target) }'; then
    echo "MET: $label was $measured $unit, target $target $unit$note."
  else
    echo "MISSED: $label was $measured $unit, above the target of $target $unit$note." >&2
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
