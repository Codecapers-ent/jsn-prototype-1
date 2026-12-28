#!/usr/bin/env bash
#
# Runs every build and test target whose watched files changed since it last passed, as
# what-changed decides from what-changed.yaml: the compile, the unit tests, the coverage check,
# the smoke tests, the performance tests, the parser check, the compatibility checklists and the
# JavaScript conformance checklist. It is the "test everything" script of what-changed's guide:
# what-changed decides what runs, and this script runs it. With --force it runs every target that
# can run on this machine, and with --plan it prints the targets it would run and runs nothing.
# It builds what the targets share first, one step after another, then runs the targets in
# parallel and stops at the first that fails, stopping the others, with that target's exit code;
# the performance tests run last, alone, because they time the compiler. This script records no
# baseline: each target's own command records its target's baseline as its last step, when the
# whole suite passed (scripts/baseline-lib.sh), so a pass is recorded however the command was
# started, and a failed or stopped target runs again next time.
# The pre-commit hook in .githooks runs it; docs/what-changed.md explains the set-up.
#
# It needs zig, node v26 (with npm), git, jq and what-changed on the PATH, as mise.toml pins
# them, and kcov for the coverage check on Linux.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target hook "$0" "$@"

force=false
plan_only=false
for argument in "$@"; do
  case "$argument" in
    --force) force=true ;;
    --plan) plan_only=true ;;
    *)
      echo "Unknown option \"$argument\". Known options: --force, --plan." >&2
      echo "Usage: scripts/test-everything.sh [--force] [--plan]" >&2
      echo "Runs the build and test targets whose files changed since they last passed, or every" >&2
      echo "target with --force; --plan prints the targets it would run and runs nothing." >&2
      exit 2
      ;;
  esac
done
repository_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$repository_root"

if ! command -v what-changed > /dev/null; then
  echo "FAIL: what-changed is not on the PATH. Run 'mise install', which installs the version" \
    "mise.toml pins, and run this again." >&2
  exit 1
fi

#
# The parser check reads acorn and the test262-parser-tests package from /tmp/acorncheck and
# Test262 from /tmp/test262, as its .md file says; this installs what is missing, Test262 at the
# commit the conformance checklist pins.
#
prepare_parser_check() {
  if [ ! -d /tmp/acorncheck/node_modules/acorn ] ||
    [ ! -d /tmp/acorncheck/node_modules/test262-parser-tests ]; then
    mkdir -p /tmp/acorncheck
    npm install --prefix /tmp/acorncheck --no-audit --no-fund acorn test262-parser-tests > /dev/null
  fi
  cp scripts/acorn-tree.mjs /tmp/acorncheck/tree.mjs
  if [ ! -d /tmp/test262 ]; then
    local commit
    commit=$(sed -n 's/^test262_commit=//p' scripts/check-conformance.sh)
    git init -q /tmp/test262
    git -C /tmp/test262 fetch -q --depth 1 https://github.com/tc39/test262 "$commit"
    git -C /tmp/test262 checkout -q FETCH_HEAD
  fi
}

#
# Installs acorn and TypeScript into tmp/node-tools for the smoke tests and the Bun checklist, unless the versions
# their install scripts pin are already there, so that targets running side by side never
# install over each other.
#
install_node_tools() {
  local typescript_version
  typescript_version=$(sed -n 's/^typescript_version=//p' scripts/install-typescript.sh)
  if [ ! -d tmp/node-tools/node_modules/acorn ]; then
    scripts/install-acorn.sh > /dev/null || return 1
  fi
  if ! grep -q "\"version\": \"$typescript_version\"" \
    tmp/node-tools/node_modules/typescript/package.json 2> /dev/null; then
    scripts/install-typescript.sh > /dev/null || return 1
  fi
}

#
# Runs one target's command. Each suite's script records its target's baseline as its last step,
# as what-changed's guide has it, so nothing here records one; what-changed takes a lock around
# each capture, so targets running side by side can record at the same time.
#
run_target() {
  case "$1" in
    compile)
      scripts/build.sh
      ;;
    unit-tests)
      scripts/test-unit.sh tmp/unit-tests
      ;;
    coverage)
      # The 90% CI requires, rather than the every-line default of a local run.
      COVERAGE_MINIMUM_PERCENT=90 scripts/test-coverage.sh tmp/coverage
      ;;
    smoke-tests)
      zig build && install_node_tools && scripts/test-examples.sh zig-out/bin/jsn tmp/examples
      ;;
    performance-tests)
      # The targets CI holds the compiler to, which allow for a shared machine, rather than
      # the targets of a quiet one that a local run otherwise keeps.
      zig build -Doptimize=ReleaseFast --prefix tmp/release &&
        PERF_TIME_FACTOR=20 PERF_MEMORY_FACTOR=1.5 \
          scripts/test-performance.sh tmp/release/bin/jsn tmp/performance
      ;;
    parser-check)
      zig build -Doptimize=ReleaseFast --prefix tmp/release && prepare_parser_check &&
        scripts/check-test262-parser.sh tmp/release/bin/jsn tmp/test262-parser
      ;;
    compat-esm)
      zig build && scripts/check-compat-esm.sh zig-out/bin/jsn tmp/compat-esm
      ;;
    compat-stdlib)
      zig build && scripts/check-compat-stdlib.sh zig-out/bin/jsn tmp/compat-stdlib
      ;;
    compat-node)
      zig build && scripts/check-compat-node.sh zig-out/bin/jsn tmp/compat-node
      ;;
    compat-bun)
      zig build && scripts/check-compat-bun.sh zig-out/bin/jsn tmp/compat-bun
      ;;
    compat-typescript)
      zig build && scripts/check-compat-typescript.sh zig-out/bin/jsn tmp/compat-typescript
      ;;
    conformance)
      zig build && scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance
      ;;
    release-build)
      # Not a target: the release build the performance tests run, made beside the others.
      zig build -Doptimize=ReleaseFast --prefix tmp/release
      ;;
    *)
      echo "FAIL: Unknown target \"$1\" in what-changed.yaml; add it to scripts/test-everything.sh." >&2
      return 1
      ;;
  esac
}

#
# Returns whether the target named by the first argument is one of the targets to run.
#
wants() {
  local target
  for target in "${targets[@]}"; do
    if [ "$target" = "$1" ]; then
      return 0
    fi
  done
  return 1
}

#
# Makes what the targets share before they start side by side: the debug build, the release
# build, the npm tools and the parser check's inputs. Each target's command builds and installs
# again, which then finds everything up to date and writes nothing, so no two targets write the
# same files at once. A failure here is the failure of the first listed target that needed it.
#
prepare() {
  local target needs_debug=""
  for target in "${targets[@]}"; do
    case "$target" in
      performance-tests | parser-check) ;;
      *) needs_debug=${needs_debug:-$target} ;;
    esac
  done
  if [ -n "$needs_debug" ]; then
    echo "=== Building the compiler and runtime"
    zig build || { failed_target=$needs_debug; return 1; }
  fi
  # The performance tests alone need the release build later, so it is built beside the
  # other targets then; the parser check needs it before it starts.
  if wants parser-check; then
    echo "=== Building the release compiler"
    failed_target=parser-check
    zig build -Doptimize=ReleaseFast --prefix tmp/release || return 1
  fi
  if wants smoke-tests || wants compat-bun; then
    echo "=== Installing acorn and TypeScript"
    failed_target=smoke-tests
    wants smoke-tests || failed_target=compat-bun
    install_node_tools || return 1
  fi
  if wants parser-check; then
    echo "=== Preparing the parser check"
    failed_target=parser-check
    prepare_parser_check || return 1
  fi
  failed_target=""
}

#
# Starts one lane of targets in the background, in its own process group, so that stopping it
# stops everything it started. A lane runs its targets one after another and, when one fails,
# writes that target's name to the lane's .failed file. unit-tests and coverage share a lane
# because both run the same test binaries, which are not made to run twice at once.
#
start_lane() {
  local name=$1
  shift
  (
    for target in "$@"; do
      echo "=== $target"
      run_target "$target" || {
        code=$?
        # A failed release build is the performance tests' failure.
        [ "$target" = release-build ] && target=performance-tests
        echo "$target" > "$log_directory/$name.failed"
        exit "$code"
      }
    done
  ) > "$log_directory/$name.log" 2>&1 &
  lane_pids+=("$!")
  lane_names+=("$name")
}

#
# Stops every lane still running, with all it started.
#
stop_lanes() {
  local index
  for index in "${!lane_pids[@]}"; do
    if [ -n "${lane_pids[$index]}" ]; then
      kill -TERM -- "-${lane_pids[$index]}" 2> /dev/null || true
      echo "Stopped ${lane_names[$index]} before it finished."
    fi
  done
  wait 2> /dev/null || true
}

# Asked in an assignment of its own, so a failure of what-changed stops the script instead of
# reading as nothing to do. "targets list" is every target that can run on this machine.
if [ "$force" = true ]; then
  listed=$(what-changed targets list)
  echo "--force given, running every target that can run here."
else
  listed=$(what-changed targets)
fi
targets=()
while IFS= read -r line; do
  if [ -n "$line" ]; then
    targets+=("$line")
  fi
done <<< "$listed"

if [ "${#targets[@]}" -eq 0 ]; then
  echo "Nothing to do: no target watches a file that changed since it last passed."
  echo "Use --force to run everything anyway."
  exit 0
fi
echo "Targets to run: ${targets[*]}"
if [ "$plan_only" = true ]; then
  echo "--plan given, running nothing."
  exit 0
fi
started=$(date +%s)
failed_target=""
if ! prepare; then
  echo "FAIL: The target $failed_target failed: its build or tools could not be prepared." >&2
  exit 1
fi

log_directory="$repository_root/tmp/test-everything"
rm -rf "$log_directory"
mkdir -p "$log_directory"
# Conformance runs first, alone, on every processor: it compiles and runs over 46,000 programs,
# and beside the other targets it ran past its 30-minute target, where alone it takes about 25
# minutes from an empty cache, and seconds when nothing it reads changed. The rest then run
# side by side, as before.
if wants conformance; then
  echo "=== conformance"
  set +e
  run_target conformance
  code=$?
  set -e
  if [ "$code" -ne 0 ]; then
    echo "FAIL: The target conformance failed (exit code $code)." >&2
    exit "$code"
  fi
fi
lane_pids=()
lane_names=()
# Job control gives every lane its own process group, which stop_lanes stops whole.
set -m
tests_lane=()
wants unit-tests && tests_lane+=(unit-tests)
wants coverage && tests_lane+=(coverage)
if [ "${#tests_lane[@]}" -gt 0 ]; then
  start_lane tests "${tests_lane[@]}"
fi
for target in "${targets[@]}"; do
  case "$target" in
    unit-tests | coverage | performance-tests | conformance) ;;
    *) start_lane "$target" "$target" ;;
  esac
done
if wants performance-tests && ! wants parser-check; then
  start_lane release-build release-build
fi
running=${#lane_pids[@]}
echo "Running side by side: ${lane_names[*]}"
while [ "$running" -gt 0 ]; do
  sleep 1
  for index in "${!lane_pids[@]}"; do
    pid=${lane_pids[$index]}
    if [ -z "$pid" ] || kill -0 "$pid" 2> /dev/null; then
      continue
    fi
    set +e
    wait "$pid"
    code=$?
    set -e
    lane_pids[$index]=""
    running=$((running - 1))
    name=${lane_names[$index]}
    cat "$log_directory/$name.log"
    if [ "$code" -ne 0 ]; then
      failed_target=$(cat "$log_directory/$name.failed" 2> /dev/null || echo "$name")
      stop_lanes
      echo "FAIL: The target $failed_target failed (exit code $code)." >&2
      exit "$code"
    fi
  done
done
set +m

# The performance tests time the compiler, so they run alone, after the rest.
if wants performance-tests; then
  echo "=== performance-tests"
  set +e
  run_target performance-tests
  code=$?
  set -e
  if [ "$code" -ne 0 ]; then
    echo "FAIL: The target performance-tests failed (exit code $code)." >&2
    exit "$code"
  fi
fi
echo "Took $(( ($(date +%s) - started) / 60 )) minutes."
echo "PASS: Every target that had changes passed: ${targets[*]}."
