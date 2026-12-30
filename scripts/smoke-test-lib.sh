#!/usr/bin/env bash
#
# Shared steps for the smoke tests of the examples. A smoke test sources this file. Every example
# is checked against node, live: node v26 runs the example as an ES module, jsn compiles it and the
# executable runs, both from the example's folder, and the two must give the same standard output,
# the same standard error, the same lines in the same order when both streams go to one file, and
# the same exit code, also when every write to standard output fails. No stored output is read.
#
# Most smoke tests call run_example_folder_smoke_tests with a folder of examples, or
# run_example_smoke_test with one example. A test that checks more than an example, such as the
# compiler's memory, calls smoke_test_compare_with_node itself.
#

#
# The node major version the examples are checked against. Another version can print other
# output, such as a new built-in in an inspected object, so the tests run with this one only.
#
smoke_test_node_major_version=26

#
# The seconds a compile or a run may take, where the `timeout` command is there. A run that takes
# longer fails, so an example that never ends cannot stop the tests. JSN_SMOKE_TIME_LIMIT sets it
# for the collector's stress check (check-gc-stress.sh), whose build collects at every allocation.
#
smoke_test_time_limit=${JSN_SMOKE_TIME_LIMIT:-60}

#
# Checks that node v26 is on the PATH. Prints FAIL with how to get it and returns 1 when it is
# not, since every smoke test compares with node.
#
smoke_test_require_node() {
  if ! command -v node > /dev/null; then
    echo "FAIL: The smoke tests compare every example with node, and node is not on the PATH." \
      "Install node v$smoke_test_node_major_version (https://nodejs.org) and run them again." >&2
    return 1
  fi
  local version
  version=$(node --version)
  case "$version" in
    "v$smoke_test_node_major_version".*) ;;
    *)
      echo "FAIL: The smoke tests compare every example with node v$smoke_test_node_major_version," \
        "and the node on the PATH is $version. Put node v$smoke_test_node_major_version first on" \
        "the PATH and run them again." >&2
      return 1
      ;;
  esac
}

#
# Removes node's report of the error that ended it from one of node's outputs, and jsn's report
# from the matching output of the executable, so the two are compared without them. The exit codes
# and every other line are still compared. node's report holds the absolute path of the example,
# its own source lines and its version, so jsn cannot print it byte for byte. Does nothing when node
# did not end with such a report, which is when its output does not end with its version line.
#
# A report starts at its first line that names a place in a file (file:///...:12 or
# node:events:497) or that starts with "Uncaught " (jsn), and runs to the end of the output. node
# for Windows prints its report with CRLF line endings, so a line may end in a carriage return.
#
#   $1  node's output file
#   $2  the executable's matching output file
#
smoke_test_remove_crash_reports() {
  local node_file=$1
  local executable_file=$2
  if ! grep -v '^$' "$node_file" | tail -n 1 | grep -qE '^Node\.js v[0-9]+'; then
    return 0
  fi
  local file
  local start
  for file in "$node_file" "$executable_file"; do
    start=$(grep -nE $'^(Uncaught |file:///[^ ]*:[0-9]+\r?$|node:[^ ]*:[0-9]+\r?$)' "$file" \
      | head -n 1 \
      | cut -d: -f1)
    if [ -n "$start" ]; then
      #
      # Empty lines just before a report belong to it, as node prints one before some reports.
      #
      awk -v last="$((start - 1))" 'NR <= last' "$file" \
        | awk '/^\r?$/ { empty = empty $0 "\n"; next } { printf "%s%s\n", empty, $0; empty = "" }' \
        > "$file.kept"
      mv "$file.kept" "$file"
    fi
  done
}

#
# Runs a command with the time limit. Uses the `timeout` command where it is there, and perl's
# alarm on macOS, which has no `timeout`. Returns the command's exit code, or 124 (`timeout`) or
# 142 (perl, killed by the alarm) when the time ran out.
#
#   $@  the command and its arguments
#
smoke_test_run_with_time_limit() {
  if command -v timeout > /dev/null; then
    timeout "$smoke_test_time_limit" "$@"
  elif command -v perl > /dev/null; then
    perl -e 'alarm shift; exec @ARGV or die "exec failed: $!\n"' "$smoke_test_time_limit" "$@"
  else
    "$@"
  fi
}

#
# Runs one program three ways from its folder, with no standard input: with standard output and
# standard error in separate files, with both in one file, and with a standard output that every
# write fails on. Writes <prefix>.stdout, <prefix>.stderr, <prefix>.both, <prefix>.write-failure
# (the standard error of the third run) and <prefix>.exit-codes (the three exit codes, one per
# line).
#
# On Linux the failing standard output is /dev/full. macOS has no /dev/full, and Git Bash's
# /dev/full exists only for programs built for Git Bash, so on macOS and Windows it is a file
# opened only for reading.
#
#   $1  the folder to run the program from
#   $2  the path of the files to write, without the extension
#   $@  the program and its arguments, after the first two arguments
#
smoke_test_run_three_ways() {
  local folder=$1
  local prefix=$2
  shift 2

  local separate_exit_code=0
  local both_exit_code=0
  local failure_exit_code=0
  (cd "$folder" && smoke_test_run_with_time_limit "$@" < /dev/null \
    > "$prefix.stdout" 2> "$prefix.stderr") || separate_exit_code=$?
  (cd "$folder" && smoke_test_run_with_time_limit "$@" < /dev/null \
    > "$prefix.both" 2>&1) || both_exit_code=$?
  case "$(uname -s)" in
    Darwin* | MINGW* | MSYS*)
      : > "$prefix.read-only"
      (cd "$folder" && smoke_test_run_with_time_limit "$@" < /dev/null \
        1< "$prefix.read-only" 2> "$prefix.write-failure") || failure_exit_code=$?
      ;;
    *)
      (cd "$folder" && smoke_test_run_with_time_limit "$@" < /dev/null \
        > /dev/full 2> "$prefix.write-failure") || failure_exit_code=$?
      ;;
  esac
  printf '%s\n%s\n%s\n' "$separate_exit_code" "$both_exit_code" "$failure_exit_code" \
    > "$prefix.exit-codes"
}

#
# Compares one result of node with the same result of the executable. Prints the differences as a
# unified diff, node's lines marked - and the executable's +, cut to 60 lines, and returns 1 when
# they differ.
#
#   $1  what the files hold, for the message, such as "standard output"
#   $2  node's file
#   $3  the executable's file
#
smoke_test_compare_result() {
  local what=$1
  local node_file=$2
  local executable_file=$3

  if cmp -s "$node_file" "$executable_file"; then
    return 0
  fi
  echo "  The $what differs from node's (- node, + jsn):" >&2
  diff -u -L "node: $what" -L "jsn: $what" "$node_file" "$executable_file" | head -n 60 >&2 || true
  return 1
}

#
# What a smoke test can set for the next example it gives smoke_test_compare_with_node: the
# arguments both node and the executable run it with, the folder both run in, which is the entry
# module's when empty, and the file node runs in place of the example, which is the example itself
# when empty. scripts/test-getting-started.sh sets them.
#
smoke_test_program_arguments=()
smoke_test_run_folder=""
smoke_test_node_reference=""

#
# Checks one example against node. Runs it with node v26 as an ES module, compiles it with jsn,
# runs the executable, and compares standard output, standard error, both streams in one file and
# every exit code. Prints PASS, or FAIL with each difference, and returns 0 or 1.
#
#   $1  the path of the jsn compiler to test
#   $2  the entry module of the example
#   $3  an empty directory to work in
#
smoke_test_compare_with_node() {
  local compiler=$1
  local example=$2
  local work_directory=$3

  local folder
  folder=$(cd "$(dirname "$example")" && pwd)
  local entry
  entry="$folder/$(basename "$example")"
  mkdir -p "$work_directory"

  #
  # examples/package.json sets "type": "module", so node loads every example as an ES module,
  # which is what jsn compiles it as. An example outside examples/ needs a package.json like it.
  # When smoke_test_node_runs_transpiled is 1, node runs the JavaScript TypeScript makes from the
  # example instead, as a .mjs file, since node v26 only erases types and refuses the TypeScript
  # features that emit code.
  #
  local reference=${smoke_test_node_reference:-$entry}
  if [ "$smoke_test_node_runs_transpiled" -eq 1 ]; then
    reference="$work_directory/transpiled.mjs"
    if ! node "$repository_root_for_smoke_tests/scripts/transpile-typescript.mjs" "$entry" \
      "$reference" "$smoke_test_typescript_directory" > "$work_directory/transpile.txt" 2>&1; then
      echo "FAIL: $example: TypeScript could not make the JavaScript to run with node:" >&2
      head -n 20 "$work_directory/transpile.txt" | sed 's/^/  /' >&2
      return 1
    fi
  fi
  local run_folder=${smoke_test_run_folder:-$folder}
  smoke_test_run_three_ways "$run_folder" "$work_directory/node" node "$reference" \
    ${smoke_test_program_arguments[@]+"${smoke_test_program_arguments[@]}"}

  #
  # An example that node itself cannot finish in time is not a reference, so it fails here rather
  # than passing when jsn times out the same way.
  #
  if grep -qxE '124|142' "$work_directory/node.exit-codes"; then
    echo "FAIL: $example: node did not finish it within $smoke_test_time_limit seconds." >&2
    return 1
  fi

  local executable="$work_directory/program"
  local compile_exit_code=0
  smoke_test_run_with_time_limit "$compiler" "$entry" "$executable" \
    > "$work_directory/compile.txt" 2>&1 || compile_exit_code=$?
  if [ "$compile_exit_code" -ne 0 ] || [ ! -x "$executable" ]; then
    echo "FAIL: $example: jsn could not compile it (exit code $compile_exit_code). node exited" \
      "with code $(head -n 1 "$work_directory/node.exit-codes"). The compiler printed:" >&2
    head -n 20 "$work_directory/compile.txt" | sed 's/^/  /' >&2
    return 1
  fi
  smoke_test_run_three_ways "$run_folder" "$work_directory/jsn" "$executable" \
    ${smoke_test_program_arguments[@]+"${smoke_test_program_arguments[@]}"}

  local output
  for output in stderr both write-failure; do
    smoke_test_remove_crash_reports "$work_directory/node.$output" "$work_directory/jsn.$output"
  done

  local same=0
  smoke_test_compare_result "set of exit codes (separate streams, one file, failed writes)" \
    "$work_directory/node.exit-codes" "$work_directory/jsn.exit-codes" || same=1
  smoke_test_compare_result "standard output" \
    "$work_directory/node.stdout" "$work_directory/jsn.stdout" || same=1
  smoke_test_compare_result "standard error" \
    "$work_directory/node.stderr" "$work_directory/jsn.stderr" || same=1
  smoke_test_compare_result "output with both streams in one file" \
    "$work_directory/node.both" "$work_directory/jsn.both" || same=1
  smoke_test_compare_result "standard error when standard output writes fail" \
    "$work_directory/node.write-failure" "$work_directory/jsn.write-failure" || same=1
  if [ "$same" -ne 0 ]; then
    echo "FAIL: $example: the executable did not behave like node (differences above)." >&2
    return 1
  fi
  echo "PASS: $example behaved exactly like node (exit code" \
    "$(head -n 1 "$work_directory/node.exit-codes"))."
}

#
# Makes a temporary directory under tmp/ in the repository, removed when the script ends, and
# sets smoke_test_work_directory to it.
#
smoke_test_make_work_directory() {
  local repository_root
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  mkdir -p "$repository_root/tmp"
  smoke_test_work_directory=$(mktemp -d "$repository_root/tmp/smoke-test.XXXXXX")
  trap 'rm -rf "$smoke_test_work_directory"' EXIT
}

#
# Whether node runs the JavaScript that TypeScript's transpileModule makes from each example, with
# scripts/transpile-typescript.mjs, rather than the example itself. A smoke test of a TypeScript
# feature that emits code, such as enums, sets it to 1 with smoke_test_require_typescript.
#
smoke_test_node_runs_transpiled=0
smoke_test_typescript_directory=""
repository_root_for_smoke_tests=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

#
# Checks that TypeScript is installed in tmp/node-tools, where scripts/install-typescript.sh puts
# it, and makes node run the JavaScript it makes from each example. Prints FAIL with how to
# install it and returns 1 when it is not there.
#
smoke_test_require_typescript() {
  smoke_test_typescript_directory="$repository_root_for_smoke_tests/tmp/node-tools"
  if [ ! -f "$smoke_test_typescript_directory/node_modules/typescript/lib/typescript.js" ]; then
    echo "FAIL: This smoke test runs the JavaScript that TypeScript makes from each example with" \
      "node, and TypeScript is not installed in tmp/node-tools. Run" \
      "scripts/install-typescript.sh once, then run this again." >&2
    return 1
  fi
  smoke_test_node_runs_transpiled=1
}

#
# The find arguments that pick the examples in a folder: every .js file unless a smoke test sets
# its own, such as the module format test, whose examples are the main.js, main.mjs and main.cjs
# entries outside node_modules folders.
#
smoke_test_find_arguments=(-name '*.js')

#
# Checks every example in the given files and folders against node, in the C locale's order of
# their paths, so the order is the same on every platform. Every .js file in a folder, searched
# recursively, is an example: a module that other examples import is checked as an entry too,
# since node runs it as one. Prints PASS or FAIL for each example, goes on after a failure, and
# exits with code 1 at the end when any example failed or none was found.
#
#   $1  the path of the jsn compiler to test
#   $@  the example files and folders, after the first argument
#
run_example_smoke_tests() {
  local compiler=$1
  shift

  smoke_test_require_node || exit 1
  if [ ! -f "$compiler" ]; then
    echo "FAIL: There is no compiler at $compiler. Build it with zig build and pass" \
      "zig-out/bin/jsn." >&2
    exit 1
  fi
  local compiler_path
  compiler_path=$(cd "$(dirname "$compiler")" && pwd)/$(basename "$compiler")
  local path
  for path in "$@"; do
    if [ ! -e "$path" ]; then
      echo "FAIL: There is no example or folder at $path." >&2
      exit 1
    fi
  done
  smoke_test_make_work_directory

  local examples=()
  local example
  while IFS= read -r example; do
    examples+=("$example")
  done < <(find "$@" "${smoke_test_find_arguments[@]}" | LC_ALL=C sort)
  if [ "${#examples[@]}" -eq 0 ]; then
    echo "FAIL: No example (.js file) was found in $*." >&2
    exit 1
  fi

  local example_count=0
  local failure_count=0
  for example in "${examples[@]}"; do
    example_count=$((example_count + 1))
    if ! smoke_test_compare_with_node "$compiler_path" "$example" \
      "$smoke_test_work_directory/example-$example_count"; then
      failure_count=$((failure_count + 1))
    fi
  done

  if [ "$failure_count" -ne 0 ]; then
    echo "FAIL: $failure_count of the $example_count examples in $* did not behave like node." >&2
    exit 1
  fi
  if [ "$example_count" -eq 1 ]; then
    echo "PASS: The example $* behaved exactly like node."
  else
    echo "PASS: All $example_count examples in $* behaved exactly like node."
  fi
}

#
# Checks every example in one folder against node. The test-<area>-<feature>.sh smoke tests call
# it. Runs from the repository root, so the folder is relative to it.
#
#   $1  the path of the jsn compiler to test
#   $2  the folder of examples, relative to the repository root
#
run_example_folder_smoke_tests() {
  local compiler=$1
  local folder=$2

  local repository_root
  repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
  local compiler_path
  compiler_path=$(cd "$(dirname "$compiler")" && pwd)/$(basename "$compiler")
  cd "$repository_root"
  run_example_smoke_tests "$compiler_path" "$folder"
}

#
# Checks one example against node: its entry module, which may import others. Runs from the
# repository root, so the example is relative to it.
#
#   $1  the path of the jsn compiler to test
#   $2  the entry module of the example, relative to the repository root
#
run_example_smoke_test() {
  local compiler=$1
  local example=$2

  run_example_folder_smoke_tests "$compiler" "$example"
}
