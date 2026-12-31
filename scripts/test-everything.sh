#!/usr/bin/env bash
#
# Runs the tests of a local run, the pre-commit hook's included: the debug build, the unit tests
# and the smoke tests, each when a file it watches changed since it last passed, as what-changed
# decides from what-changed.yaml. The maintainer set that list on 31 December 2026. The coverage
# check, the parser check, the compatibility checklists, JavaScript conformance, the performance
# tests and the collector's stress check are left to the test workflows, which run them after
# each push, and run here only when --only names them. It is the "test everything" script of
# what-changed's guide: what-changed decides what runs, and this script runs it. With --force it
# runs the build, the unit tests and the smoke tests whether or not their files changed, and with
# --plan it prints the targets it would run and runs nothing.
# It builds what the targets share first, one step after another, then runs the targets two at
# a time (TEST_EVERYTHING_LANES sets how many) and stops at the first that fails, stopping the
# others, with that target's exit code;
# the performance tests run last, alone, because they time the compiler. This script records no
# baseline: each target's own command records its target's baseline as its last step, when the
# whole suite passed (scripts/baseline-lib.sh), so a pass is recorded however the command was
# started, and a failed or stopped target runs again next time.
# The pre-commit hook in .githooks runs it; docs/what-changed.md explains the set-up.
#
# With --ci it is what the test workflows run: every target that can run on this machine, changed
# or not, each to its end with its own pass or fail, a failed target stops none of the others,
# and the script fails at the end, naming each target that failed. It leaves out the smoke test
# test-targets and the performance test perf-parallel-scaling, which no test workflow runs, and,
# unless --only names them, the parser check and the collector's stress check, which have jobs of
# their own on Linux x86_64. --only <target>,<target> runs only the targets named, and can name
# any target, as the workflows' compatibility and parser check jobs do.
#
# It needs zig, node v26 (with npm), git, jq and what-changed on the PATH, as mise.toml pins
# them, and kcov for the coverage check, which runs only on Linux.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target hook "$0" "$@"

force=false
plan_only=false
ci=false
only=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --force) force=true ;;
    --plan) plan_only=true ;;
    --ci) ci=true force=true ;;
    --only)
      if [ "$#" -lt 2 ]; then
        echo "--only needs a comma-separated list of targets." >&2
        exit 2
      fi
      only=$2
      shift
      ;;
    *)
      echo "Unknown option \"$1\". Known options: --force, --plan, --ci, --only." >&2
      echo "Usage: scripts/test-everything.sh [--force] [--plan] [--ci] [--only <target>,...]" >&2
      echo "Runs the build, the unit tests and the smoke tests, each when its files changed since it" >&2
      echo "last passed, or all three with --force; --plan prints the targets it would run and runs" >&2
      echo "nothing; --ci runs what the test workflows run, each target to its end; --only runs only" >&2
      echo "the targets named, any target what-changed.yaml lists." >&2
      exit 2
      ;;
  esac
  shift
done
# The smoke test and the performance test that --ci leaves out, as the test workflows do.
smoke_left_out=()
performance_left_out=()
if [ "$ci" = true ]; then
  smoke_left_out=(test-targets)
  performance_left_out=(perf-parallel-scaling)
fi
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
# Builds the ReleaseSafe compiler into tmp/release-safe for the performance tests. Its runtime
# packages must be ReleaseSafe too: a test workflow names a folder of them, which its runtime
# packages job built, in JSN_RUNTIME_PACKAGES_RELEASE_SAFE; otherwise the build makes them
# itself, never taking the debug packages that JSN_RUNTIME_PACKAGES may name.
#
build_release_safe() {
  if [ -n "${JSN_RUNTIME_PACKAGES_RELEASE_SAFE:-}" ]; then
    JSN_RUNTIME_PACKAGES=$JSN_RUNTIME_PACKAGES_RELEASE_SAFE \
      zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
  else
    env -u JSN_RUNTIME_PACKAGES zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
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
      install_node_tools &&
        scripts/test-examples.sh zig-out/bin/jsn tmp/examples ${smoke_left_out[@]+"${smoke_left_out[@]}"}
      ;;
    performance-tests)
      # The performance tests time the ReleaseSafe build that prepare made, the one build that is
      # not debug (docs/performance.md), against the targets CI holds the compiler to, which allow for a
      # shared machine, rather than the targets of a quiet one that a local run otherwise keeps.
      PERF_TIME_FACTOR=20 PERF_MEMORY_FACTOR=1.5 \
          scripts/test-performance.sh tmp/release-safe/bin/jsn tmp/performance \
            ${performance_left_out[@]+"${performance_left_out[@]}"}
      ;;
    parser-check)
      prepare_parser_check &&
        scripts/check-test262-parser.sh zig-out/bin/jsn tmp/test262-parser
      ;;
    compat-esm)
      scripts/check-compat-esm.sh zig-out/bin/jsn tmp/compat-esm
      ;;
    compat-stdlib)
      scripts/check-compat-stdlib.sh zig-out/bin/jsn tmp/compat-stdlib
      ;;
    compat-node)
      scripts/check-compat-node.sh zig-out/bin/jsn tmp/compat-node
      ;;
    compat-bun)
      scripts/check-compat-bun.sh zig-out/bin/jsn tmp/compat-bun
      ;;
    compat-typescript)
      scripts/check-compat-typescript.sh zig-out/bin/jsn tmp/compat-typescript
      ;;
    conformance)
      scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance
      ;;
    gc-stress)
      # Asked for by name only. Its smoke tests alone: a run by hand leaves JavaScript
      # conformance, and so the stress check's share of it, to CI, whose own stress job runs
      # the share.
      install_node_tools && scripts/check-gc-stress.sh tmp/gc-stress none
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
# Makes what the targets share before they start side by side: the one debug build, the
# ReleaseSafe build when the performance tests are wanted, the npm tools and the parser check's
# inputs. No target's command builds again, and the smoke tests' install of the npm tools finds
# them in place and writes nothing, so no two targets write the same files at once. A failure here is the failure of the first listed target that needed it.
#
prepare() {
  local target needs_debug=""
  for target in "${targets[@]}"; do
    case "$target" in
      performance-tests) ;;
      *) needs_debug=${needs_debug:-$target} ;;
    esac
  done
  # The one debug build of the run. Every target's command uses it as it is and builds nothing
  # again. When the compile target is wanted, its own script makes the build and records its
  # baseline, and the lanes leave it out.
  if [ -n "$needs_debug" ]; then
    echo "=== Building the compiler and runtime"
    if wants compile; then
      scripts/build.sh || { failed_target=compile; return 1; }
    else
      zig build || { failed_target=$needs_debug; return 1; }
    fi
    # Tells the unit test and coverage scripts the build is made, so they do not build again.
    export JSN_BUILT_BY_TEST_EVERYTHING=1
  fi
  # The performance tests alone need the ReleaseSafe build. It is made here, before the
  # targets start side by side, because building it beside them slowed the unit tests and the
  # parser check past their targets.
  if wants performance-tests; then
    echo "=== Building the ReleaseSafe compiler"
    failed_target=performance-tests
    build_release_safe || return 1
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
  if [ "$ci" = true ]; then
    echo "--ci given, taking every target that can run here."
  else
    echo "--force given, taking each target whether or not its files changed."
  fi
else
  listed=$(what-changed targets)
fi
targets=()
while IFS= read -r line; do
  if [ -z "$line" ]; then
    continue
  fi
  if [ -n "$only" ]; then
    # Named targets run, whichever they are, and no other.
    [[ ",$only," == *",$line,"* ]] || continue
  elif [ "$ci" = true ]; then
    # The parser check and the collector's stress check have workflow jobs of their own.
    case "$line" in
      parser-check | gc-stress) continue ;;
    esac
  else
    # A local run is the debug build, the unit tests and the smoke tests, and nothing else, at the
    # maintainer's word of 31 December 2026. The workflows run the rest after each push.
    case "$line" in
      compile | unit-tests | smoke-tests) ;;
      *) continue ;;
    esac
  fi
  targets+=("$line")
done <<< "$listed"

if [ "${#targets[@]}" -eq 0 ]; then
  echo "Nothing to do: none of the targets of this run watches a file that changed since it last passed."
  echo "Use --force to run them anyway."
  exit 0
fi
echo "Targets to run: ${targets[*]}"
if [ "$plan_only" = true ]; then
  echo "--plan given, running nothing."
  exit 0
fi
started=$(date +%s)
failed_target=""
failed_targets=()

#
# Prints the log of a target or lane that ended, folded into a group of its own in GitHub
# Actions so each reads apart from the others.
#
print_log() {
  if [ -n "${GITHUB_ACTIONS:-}" ]; then
    echo "::group::$1"
    cat "$2"
    echo "::endgroup::"
  else
    cat "$2"
  fi
}

#
# Reports a target that failed: without --ci it ends the script with the target's exit code;
# with --ci it notes the target and returns, so the others run to their ends.
#
target_failed() {
  local target=$1 code=$2
  echo "FAIL: The target $target failed (exit code $code)." >&2
  if [ "$ci" != true ]; then
    exit "$code"
  fi
  failed_targets+=("$target")
}
if ! prepare; then
  echo "FAIL: The target $failed_target failed: its build or tools could not be prepared." >&2
  exit 1
fi

log_directory="$repository_root/tmp/test-everything"
rm -rf "$log_directory"
mkdir -p "$log_directory"
# Conformance runs alone, on every processor: it compiles and runs over 46,000 programs, and
# beside the other targets it ran past its 30-minute target, where alone it takes about 25
# minutes from an empty cache, and seconds when nothing it reads changed. It runs first, so a
# failure stops the rest early, except with --ci, where it runs last, after the performance tests,
# so every other target has reported when a slow machine's time limit cuts conformance off.
run_conformance_alone() {
  if wants conformance; then
    echo "=== conformance"
    set +e
    run_target conformance
    code=$?
    set -e
    if [ "$code" -ne 0 ]; then
      target_failed conformance "$code"
    else
      echo "PASS: The target conformance passed."
    fi
  fi
}
if [ "$ci" != true ]; then
  run_conformance_alone
fi
lane_pids=()
lane_names=()
# Job control gives every lane its own process group, which stop_lanes stops whole.
set -m
#
# The lanes waiting to start, each "<name> <target>...", the longest first so the short ones
# fill in at the end. At most `lane_limit` run at once: each suite runs four programs at a time
# on its own, and eight suites side by side on four processors slowed one another so much that
# the unit tests took 580 s of their 600, the ES module checklist 359 of its 360 and the parser
# check 542 of its 600, against 112 s alone. Running two at once keeps each near its own time,
# and the hook's total about the same, since every suite keeps the processors busy.
#
lane_limit=${TEST_EVERYTHING_LANES:-2}
pending_lanes=()
tests_lane=()
# When coverage is wanted and kcov is here, the coverage run is the unit test run too: it runs
# every unit test and fails on a failed test, as the plain run does (scripts/test-coverage.sh), so
# the unit tests run once, under kcov, and it records both baselines. Otherwise, as in every local
# run, they run plainly.
if command -v kcov > /dev/null 2>&1 && wants coverage; then
  tests_lane+=(coverage)
else
  wants unit-tests && tests_lane+=(unit-tests)
  wants coverage && tests_lane+=(coverage)
fi
if [ "${#tests_lane[@]}" -gt 0 ]; then
  pending_lanes+=("tests ${tests_lane[*]}")
fi
for target in gc-stress compat-typescript smoke-tests parser-check compat-esm compat-bun compat-node \
  compat-stdlib "${targets[@]}"; do
  case "$target" in
    compile | unit-tests | coverage | performance-tests | conformance) continue ;;
  esac
  wants "$target" || continue
  already=""
  for lane in "${pending_lanes[@]}"; do
    [ "${lane%% *}" = "$target" ] && already=yes
  done
  [ -z "$already" ] && pending_lanes+=("$target $target")
done
next_lane=0
running=0
# Starts the next waiting lanes until `lane_limit` run.
start_waiting_lanes() {
  while [ "$running" -lt "$lane_limit" ] && [ "$next_lane" -lt "${#pending_lanes[@]}" ]; do
    # shellcheck disable=SC2086 # the lane's words are its name and its targets
    start_lane ${pending_lanes[$next_lane]}
    echo "Started ${pending_lanes[$next_lane]%% *}."
    next_lane=$((next_lane + 1))
    running=$((running + 1))
  done
}
echo "Running $lane_limit at a time: ${pending_lanes[*]%% *}"
start_waiting_lanes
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
    print_log "$name" "$log_directory/$name.log"
    if [ "$code" -ne 0 ]; then
      failed_target=$(cat "$log_directory/$name.failed" 2> /dev/null || echo "$name")
      [ "$ci" = true ] || stop_lanes
      target_failed "$failed_target" "$code"
    else
      echo "PASS: The lane $name passed."
    fi
  done
  start_waiting_lanes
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
    target_failed performance-tests "$code"
  else
    echo "PASS: The target performance-tests passed."
  fi
fi
if [ "$ci" = true ]; then
  run_conformance_alone
fi
if [ "${#failed_targets[@]}" -gt 0 ]; then
  echo "Took $(( ($(date +%s) - started) / 60 )) minutes."
  echo "FAIL: ${#failed_targets[@]} targets failed: ${failed_targets[*]}." >&2
  exit 1
fi
echo "Took $(( ($(date +%s) - started) / 60 )) minutes."
echo "PASS: Every target that had changes passed: ${targets[*]}."
