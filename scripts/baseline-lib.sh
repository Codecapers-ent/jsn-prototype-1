#!/usr/bin/env bash
#
# Records a target's what-changed baseline from the target's own command, as what-changed's guide
# has it: each suite's script sources this file and, as its last step once everything passed,
# calls record_baseline with its target's name, so the pass is recorded however the suite was
# started, by hand, by scripts/test-everything.sh or by the pre-commit hook. A run that checked
# less than the hook checks records nothing, so its target still runs next time: docs/what-changed.md
# lists those runs.
#

#
# Records the what-changed baseline of the target `target` when this run of its suite was a full
# one, and returns what-changed's exit code; returns 0 after saying why when it records nothing.
# `compiler` is the jsn the suite ran, or empty for a suite that builds its own binaries, and
# `partial`, when given, says how this run checked less than the hook does, such as an example
# left out or a lower coverage minimum. A full run is one with no `partial`, outside CI, with the
# target times of scripts/test-targets.tsv and with this repository's own build of jsn, which a
# build that changes nothing shows is up to date with the source.
#
record_baseline() {
  local target=$1 compiler=${2:-} partial=${3:-}
  local repository_root not
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  not="No what-changed baseline was recorded for $target"
  if [ -n "$partial" ]; then
    echo "$not: $partial."
    return 0
  fi
  if [ "${CI:-}" = "true" ]; then
    echo "$not: CI holds suites to its own target times, not the hook's."
    return 0
  fi
  if [ -n "${JSN_TEST_TARGETS_FILE:-}" ]; then
    echo "$not: the run used another file of target times."
    return 0
  fi
  if ! command -v what-changed > /dev/null 2>&1; then
    echo "$not: what-changed is not on the PATH. 'mise install' installs it."
    return 0
  fi
  if [ -n "$compiler" ] && ! __baseline_compiler_is_current "$repository_root" "$compiler" "$not"; then
    return 0
  fi
  (cd "$repository_root" && what-changed baseline capture "$target")
}

#
# Returns whether `compiler` is this repository's own debug build, zig-out/bin/jsn, or its
# ReleaseSafe build for the performance tests, tmp/release-safe/bin/jsn, and up to date with the
# source: built again with the command that made it, it must not change. Says why after `not`
# when it is not.
#
__baseline_compiler_is_current() {
  local repository_root=$1 compiler=$2 not=$3 resolved before after
  local build=()
  resolved=$(cd "$(dirname "$compiler")" 2> /dev/null && pwd)/$(basename "$compiler")
  case "$resolved" in
    "$repository_root/zig-out/bin/jsn" | "$repository_root/zig-out/bin/jsn.exe")
      build=(zig build)
      ;;
    "$repository_root/tmp/release-safe/bin/jsn" | "$repository_root/tmp/release-safe/bin/jsn.exe")
      build=(zig build -Doptimize=ReleaseSafe --prefix "$repository_root/tmp/release-safe")
      ;;
    *)
      echo "$not: the compiler $compiler is not this repository's own build."
      return 1
      ;;
  esac
  before=$(__baseline_file_hash "$resolved")
  if ! (cd "$repository_root" && "${build[@]}") > /dev/null 2>&1; then
    echo "$not: the compiler could not be built again to check that it is up to date."
    return 1
  fi
  after=$(__baseline_file_hash "$resolved")
  if [ -z "$before" ] || [ "$before" != "$after" ]; then
    echo "$not: the compiler it ran was older than the source."
    return 1
  fi
}

#
# Prints the SHA-256 of the file `path`, with sha256sum where it is, as on Linux and Windows,
# and shasum on macOS.
#
__baseline_file_hash() {
  if command -v sha256sum > /dev/null 2>&1; then
    sha256sum "$1" 2> /dev/null | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" 2> /dev/null | cut -d ' ' -f 1
  fi
}
