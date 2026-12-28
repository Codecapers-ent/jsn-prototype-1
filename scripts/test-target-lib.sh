#!/usr/bin/env bash
#
# Target times for the test suites. Each suite's script sources this file and calls
# run_within_target with the suite's name first thing, so the suite fails with an error when it
# runs past its target, whether the pre-commit hook, the workflow or a person started it. The
# targets are in scripts/test-targets.tsv, which the hook and the workflow both read; docs/testing.md
# explains them.
#

# The file of targets, or the file JSN_TEST_TARGETS_FILE names, as a test of the targets uses:
# one line per suite, or per suite on one platform, with its local target and
# its workflow target in seconds, or `-` for none.
test_targets_file="${JSN_TEST_TARGETS_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/test-targets.tsv}"

#
# Prints the platform this machine is, as the targets file names platforms: x86_64-linux,
# aarch64-linux, x86_64-macos, aarch64-macos or x86_64-windows.
#
test_target_platform() {
  local machine system
  machine=$(uname -m)
  case "$machine" in
    arm64 | aarch64) machine=aarch64 ;;
    x86_64 | amd64) machine=x86_64 ;;
  esac
  case "$(uname -s)" in
    Linux) system=linux ;;
    Darwin) system=macos ;;
    MINGW* | MSYS* | CYGWIN*) system=windows ;;
    *) system=$(uname -s) ;;
  esac
  echo "$machine-$system"
}

#
# Prints the target in seconds of `suite`: the workflow's when CI is true, otherwise the local
# one, taking the line for this platform when there is one. Prints nothing when it has none.
#
test_target_seconds() {
  local suite=$1 column=2 platform line value=""
  if [ "${CI:-}" = "true" ]; then
    column=3
  fi
  platform=$(test_target_platform)
  for key in "$suite@$platform" "$suite"; do
    line=$(awk -F'\t' -v key="$key" '$1 == key { print; exit }' "$test_targets_file")
    if [ -n "$line" ]; then
      value=$(printf '%s\n' "$line" | cut -f "$column")
      break
    fi
  done
  if [ "$value" != "-" ]; then
    printf '%s' "$value"
  fi
}

#
# Prints each running process's id and its parent's id, one process to a line. MSYS's ps on
# Windows has no -o, and its default listing starts with those two columns.
#
test_target_processes() {
  if ! ps -A -o pid= -o ppid= 2> /dev/null; then
    ps -e | awk 'NR > 1 { print $1, $2 }'
  fi
}

#
# Stops the process `pid` and every process it started.
#
test_target_kill_tree() {
  local pid=$1 child
  for child in $(test_target_processes | awk -v parent="$pid" '$2 == parent { print $1 }'); do
    test_target_kill_tree "$child"
  done
  kill -TERM "$pid" 2> /dev/null || true
}

#
# Runs the command `command...` for the suite `suite` within its target `limit` in seconds and
# returns its exit code: when it is still running at the target, it stops it and everything it
# started and returns 1 after an error that names the suite, the target and the command's last
# line of output. Each finished or stopped run's time is added to tmp/test-durations.tsv in the
# repository.
#
test_target_watch() {
  local suite=$1 limit=$2
  shift 2
  local repository_root progress start pid status elapsed last
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  mkdir -p "$repository_root/tmp"
  progress=$(mktemp)
  start=$SECONDS
  JSN_TEST_TARGET_SUITE=$suite "$@" > >(tee "$progress") &
  pid=$!
  while kill -0 "$pid" 2> /dev/null; do
    if (( SECONDS - start >= limit )); then
      test_target_kill_tree "$pid"
      sleep 2
      test_target_kill_tree "$pid"
      wait "$pid" 2> /dev/null || true
      last=$(grep -v '^[[:space:]]*$' "$progress" | tail -n 1 | cut -c 1-200)
      rm -f "$progress"
      printf '%s\t%s\t%s\tover\n' "$suite" "$((SECONDS - start))" "$limit" >> "$repository_root/tmp/test-durations.tsv"
      echo "FAIL: The $suite suite did not finish within its target of $limit s on $(test_target_platform), so it was stopped. Its last output was: ${last:-nothing}" >&2
      return 1
    fi
    sleep 1
  done
  status=0
  wait "$pid" || status=$?
  elapsed=$((SECONDS - start))
  rm -f "$progress"
  printf '%s\t%s\t%s\t%s\n' "$suite" "$elapsed" "$limit" "$status" >> "$repository_root/tmp/test-durations.tsv"
  echo "The $suite suite took $elapsed s of its $limit s target." >&2
  return "$status"
}

#
# Runs the command `command...` for the suite `suite` within the suite's target, as
# test_target_watch does, or as it is when the suite has no target, and returns its exit code.
#
run_command_within_target() {
  local suite=$1 limit
  shift
  limit=$(test_target_seconds "$suite")
  if [ -z "$limit" ]; then
    "$@"
    return
  fi
  test_target_watch "$suite" "$limit" "$@"
}

#
# Runs the script `script` of the suite `suite` with its arguments within the suite's target, as
# test_target_watch does, and exits with its exit code. A script already running within its
# target, which is how the script itself reaches this call a second time, returns at once, and so
# does a suite with no target, which then runs as it is.
#
run_within_target() {
  local suite=$1 script=$2 limit status=0
  shift 2
  if [ "${JSN_TEST_TARGET_SUITE:-}" = "$suite" ]; then
    return 0
  fi
  limit=$(test_target_seconds "$suite")
  if [ -z "$limit" ]; then
    return 0
  fi
  test_target_watch "$suite" "$limit" bash "$script" "$@" || status=$?
  exit "$status"
}
