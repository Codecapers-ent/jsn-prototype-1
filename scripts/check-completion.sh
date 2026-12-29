#!/usr/bin/env bash
#
# Prints the project's completion percentage with one command: builds the compiler, runs the six
# compatibility checklists, check-conformance.sh (the JavaScript conformance checklist) first and
# alone, as it uses every processor, then check-compat-esm.sh, check-compat-stdlib.sh,
# check-compat-node.sh, check-compat-bun.sh and check-compat-typescript.sh side by side, as the
# pre-commit hook runs them, then has write-compat-completion.sh add them up. Each platform's
# test workflow runs the same scripts, so the percentage is worked out the way CI's is.
#
# It takes no arguments. It first checks that every tool those scripts need is there, and names
# each one that is missing with how to get it. Each step's own output goes to a log file, since the
# checklists run to thousands of lines, and one line for each step is printed instead. It ends with
# code 0 and the percentage as its last line. It ends with code 1, and no percentage, when a tool
# is missing or a step cannot run, since a percentage without one of the checklists would be wrong.
#

set -euo pipefail

if [ "$#" -ne 0 ]; then
  echo "Usage: scripts/check-completion.sh" >&2
  echo "Builds jsn, runs the six compatibility checklists and prints the project's completion" >&2
  echo "percentage. It takes no arguments." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$repository_root"

#
# The node version CI runs the checklists against. Any node v26 will do, but another release can
# document or pass a few checks more or fewer, so the count can differ a little from CI's.
#
ci_node_version=v26.15.0

#
# The Zig version mise.toml pins.
#
zig_version=$(sed -n 's/^zig = "\(.*\)"$/\1/p' mise.toml)

missing=0

#
# Prints one missing tool and how to get it, and records that something is missing.
#
#   $1  what is missing
#   $2  how to get it
#
report_missing() {
  if [ "$missing" -eq 0 ]; then
    echo "FAIL: The completion check cannot run yet. It needs:" >&2
  fi
  missing=1
  echo "  - $1. $2" >&2
}

#
# Finds Zig: the one mise installed for this repository when mise is there, as its shell set-up may
# not have put it on the PATH, and otherwise the one on the PATH.
#
zig=$(mise which zig 2> /dev/null || command -v zig || true)
if [ -z "$zig" ]; then
  report_missing "Zig $zig_version, which is not installed" \
    "Run 'mise install' in this folder (https://mise.jdx.dev), or get it from https://ziglang.org/download."
elif [ "$("$zig" version)" != "$zig_version" ]; then
  report_missing "Zig $zig_version, and $zig is $("$zig" version)" \
    "Run 'mise install' in this folder (https://mise.jdx.dev), or get it from https://ziglang.org/download."
fi

if ! command -v node > /dev/null; then
  report_missing "node v26, which is not on the PATH" \
    "Get $ci_node_version from https://nodejs.org."
else
  case "$(node --version)" in
    v26.*) ;;
    *)
      report_missing "node v26, and the node on the PATH is $(node --version)" \
        "Get $ci_node_version from https://nodejs.org."
      ;;
  esac
  if ! command -v npm > /dev/null; then
    report_missing "npm, which is not on the PATH" "It comes with node from https://nodejs.org."
  fi
fi

for tool in git curl tar; do
  if ! command -v "$tool" > /dev/null; then
    report_missing "$tool, which is not on the PATH" "Install it with your system's package manager."
  fi
done
for tool in timeout sha1sum sha256sum sha512sum; do
  if ! command -v "$tool" > /dev/null; then
    report_missing "$tool, which is not on the PATH" \
      "It is part of GNU coreutils. On macOS, run 'brew install coreutils'."
  fi
done
if [ "$missing" -ne 0 ]; then
  exit 1
fi
if [ "$(node --version)" != "$ci_node_version" ]; then
  echo "Note: this runs node $(node --version) and CI runs $ci_node_version, so the counts may" \
    "differ a little from CI's."
fi

log_directory="$repository_root/tmp/completion"
mkdir -p "$log_directory"
step=0

#
# Prints that the step whose log is `log_file` could not run, with the end of its log.
#
report_failed_step() {
  local log_file=$1
  echo "FAIL: This step could not run. The end of its log, $log_file:" >&2
  tail -n 20 "$log_file" | sed 's/^/  /' >&2
}

#
# Prints the count the checklist whose log is `log_file` ends with, when it has one.
#
print_count() {
  sed -n 's/^\(jsn passes [ 0-9]* of [ 0-9]* checks\) .*/        \1/p' "$1" | tail -n 1
}

#
# Runs one step with its output in a log file, and prints the step's name, then the count its
# checklist ends with, when it has one. When the step cannot run, prints the end of its log and
# ends the script with code 1.
#
#   $1     the step's name
#   $2     the log file's name, without .log
#   $3...  the command
#
run_step() {
  local name=$1
  local log_file="$log_directory/$2.log"
  shift 2
  step=$((step + 1))
  echo "[$step of 7] $name"
  if ! "$@" > "$log_file" 2>&1; then
    report_failed_step "$log_file"
    exit 1
  fi
  print_count "$log_file"
}

#
# Runs the checklists named by `steps`, each a name, a log file's name and a command in one
# array entry of three tab-separated fields, side by side, each with its output in its log file,
# then prints each step's name and count in order. When a step cannot run, it prints the end of
# that step's log and ends the script with code 1 once all of them have ended.
#
run_steps_side_by_side() {
  local entry name log command pids=() names=() logs=() index failed=0
  for entry in "$@"; do
    IFS=$'\t' read -r name log command <<< "$entry"
    # shellcheck disable=SC2086 # The command is the script and its two arguments, with no spaces.
    $command > "$log_directory/$log.log" 2>&1 &
    pids+=("$!")
    names+=("$name")
    logs+=("$log_directory/$log.log")
  done
  for index in "${!pids[@]}"; do
    step=$((step + 1))
    echo "[$step of 7] ${names[$index]}"
    if ! wait "${pids[$index]}"; then
      report_failed_step "${logs[$index]}"
      failed=1
      continue
    fi
    print_count "${logs[$index]}"
  done
  if [ "$failed" -ne 0 ]; then
    exit 1
  fi
}

echo "Working out jsn's completion. JavaScript conformance keeps its results for the next run."
run_step "Building the compiler" build "$zig" build
run_step "JavaScript conformance" compat-conformance \
  scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance
run_steps_side_by_side \
  "ECMAScript"$'\t'compat-esm$'\t'"scripts/check-compat-esm.sh zig-out/bin/jsn tmp/compat-esm" \
  "JavaScript standard library"$'\t'compat-stdlib$'\t'"scripts/check-compat-stdlib.sh zig-out/bin/jsn tmp/compat-stdlib" \
  "Node.js"$'\t'compat-node$'\t'"scripts/check-compat-node.sh zig-out/bin/jsn tmp/compat-node" \
  "Bun standard library"$'\t'compat-bun$'\t'"scripts/check-compat-bun.sh zig-out/bin/jsn tmp/compat-bun" \
  "TypeScript"$'\t'compat-typescript$'\t'"scripts/check-compat-typescript.sh zig-out/bin/jsn tmp/compat-typescript"

completion_file="$log_directory/completion.md"
scripts/write-compat-completion.sh tmp/compat-esm tmp/compat-stdlib tmp/compat-node \
  tmp/compat-bun tmp/compat-conformance tmp/compat-typescript > "$completion_file"
echo
cat "$completion_file"
percentage=$(sed -n 's/.*so the project is \*\*\([0-9.]*%\)\*\* complete there\.$/\1/p' "$completion_file")
platform=$(sed -n 's/^### Project completion on //p' "$completion_file")
echo "On $platform, jsn is $percentage complete."
