#!/usr/bin/env bash
#
# Smoke tests for the getting started guides: compiles each guide's program in
# examples/getting-started with the given compiler and checks it behaves exactly like node running
# the same program, with the arguments the guide gives it. A guide's server gets requests, and its
# answers are compared. Also checks each guide shows the code of its example as it is. See
# test-getting-started.md.
#

set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: scripts/test-getting-started.sh <compiler>" >&2
  echo "Compiles each program in examples/getting-started with <compiler>, runs it and checks" >&2
  echo "it behaves like node, and that the guides in docs/ show the same code." >&2
  exit 2
fi

source "$(dirname "$0")/smoke-test-lib.sh"

smoke_test_require_node || exit 1
smoke_test_require_typescript || exit 1
# Only the TypeScript guide's program needs TypeScript's JavaScript, which this makes itself below.
smoke_test_node_runs_transpiled=0
if [ ! -f "$1" ]; then
  echo "FAIL: There is no compiler at $1. Build it with zig build and pass zig-out/bin/jsn." >&2
  exit 1
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
repository_root=$(cd "$(dirname "$0")/.." && pwd)
packages=$repository_root/tmp/guide-packages
bash "$repository_root/scripts/install-guide-packages.sh" "$packages"
smoke_test_make_work_directory

failure_count=0
program_count=0

#
# Checks a guide shows the code of its example files.
#
#   $1  the guide, in docs/
#   $@  the files, in examples/getting-started, after the first argument
#
check_guide() {
  local guide=$1
  shift
  if (cd "$repository_root/examples/getting-started" \
    && node "$repository_root/scripts/check-guide-code.mjs" "../../docs/$guide" "$@"); then
    echo "PASS: docs/$guide shows the code of its example."
  else
    failure_count=$((failure_count + 1))
  fi
}

#
# Copies one guide's example to a folder of its own under the work directory, so nothing the
# program writes lands in the repository, and no package.json but its own decides its format, as in
# a reader's folder.
#
#   $1  the folder in examples/getting-started
#   $2  the folder to make
#   $@  the packages to put in its node_modules, after the first two arguments
#
copy_example() {
  local source_folder=$repository_root/examples/getting-started/$1
  local folder=$2
  shift 2
  mkdir -p "$folder"
  cp -R "$source_folder/." "$folder"
  local package
  for package in "$@"; do
    mkdir -p "$(dirname "$folder/node_modules/$package")"
    cp -R "$packages/node_modules/$package" "$folder/node_modules/$package"
  done
}

#
# Checks a program that ends by itself against node, as every other example is checked.
#
#   $1  the example's folder, in the work directory, which the program runs in
#   $2  the entry module in that folder
#   $@  the arguments of the program, after the first two arguments
#
check_program() {
  local folder=$1
  local entry=$folder/$2
  shift 2
  program_count=$((program_count + 1))
  smoke_test_program_arguments=("$@")
  smoke_test_run_folder=$smoke_test_work_directory/$folder
  (cd "$smoke_test_work_directory" && smoke_test_compare_with_node "$compiler" "$entry" \
    "$smoke_test_work_directory/results-$program_count") \
    || failure_count=$((failure_count + 1))
}

#
# Checks a guide's server against node: runs it with node and as an executable, each in a copy of
# its folder, sends both the same requests and compares what they printed and answered.
#
#   $1  the folder in examples/getting-started
#   $2  the entry module in that folder
#   $3  the packages it uses, separated by spaces
#   $@  the requests, as visit-server.mjs takes them, after the first three arguments
#
check_server() {
  local example=$1
  local entry=$2
  local packages_used=()
  read -r -a packages_used <<< "$3"
  shift 3
  program_count=$((program_count + 1))
  local results=$smoke_test_work_directory/results-$program_count
  local visit=$repository_root/scripts/visit-server.mjs
  mkdir -p "$results"
  copy_example "$example" "$results/node" ${packages_used[@]+"${packages_used[@]}"}
  copy_example "$example" "$results/jsn" ${packages_used[@]+"${packages_used[@]}"}

  local name="examples/getting-started/$example/$entry"
  if ! (cd "$results/node" && node "$visit" "$@" -- node "$entry" > "$results/node.txt"); then
    echo "FAIL: $name: node could not serve the requests." >&2
    failure_count=$((failure_count + 1))
    return
  fi
  # Windows runs only a file whose name ends in .exe by its name.
  if ! (cd "$results/jsn" && smoke_test_run_with_time_limit "$compiler" "$entry" server.exe); then
    echo "FAIL: $name: jsn could not compile it." >&2
    failure_count=$((failure_count + 1))
    return
  fi
  if ! (cd "$results/jsn" && node "$visit" "$@" -- ./server.exe > "$results/jsn.txt"); then
    echo "FAIL: $name: the executable could not serve the requests." >&2
    failure_count=$((failure_count + 1))
    return
  fi
  if ! smoke_test_compare_result "output and set of answers" "$results/node.txt" \
    "$results/jsn.txt"; then
    echo "FAIL: $name: the executable did not behave like node (differences above)." >&2
    failure_count=$((failure_count + 1))
    return
  fi
  echo "PASS: $name served $# requests exactly like node."
}

check_guide getting-started.md new-users/hello.ts new-users/count.ts new-users/words.ts
check_guide getting-started-node.md nodejs/largest.js nodejs/lib/files.js nodejs/package.json
check_guide getting-started-bun.md bun/server.ts
check_guide getting-started-web.md web/hono/server.js
check_guide getting-started-typescript.md typescript/src/invoice.ts typescript/src/main.ts \
  typescript/lines.json typescript/tsconfig.json

#
# The programs run from copies under examples/getting-started in the work directory, so their paths
# read the same in the output.
#
copies=examples/getting-started
copy_example new-users "$smoke_test_work_directory/$copies/new-users"
check_program "$copies/new-users" hello.ts
check_program "$copies/new-users" words.ts story.txt
copy_example nodejs "$smoke_test_work_directory/$copies/nodejs" picocolors
check_program "$copies/nodejs" largest.js --count 2 node_modules
check_program "$copies/nodejs" largest.js -c 1 lib

#
# node refuses the enum and the parameter properties of the TypeScript guide, so it runs the
# JavaScript TypeScript makes from the two modules, in a copy where each keeps its name, since
# main.ts imports ./invoice.ts.
#
copy_example typescript "$smoke_test_work_directory/$copies/typescript"
transpiled=$smoke_test_work_directory/typescript-transpiled
copy_example typescript "$transpiled"
for module in main invoice; do
  node "$repository_root/scripts/transpile-typescript.mjs" \
    "$repository_root/$copies/typescript/src/$module.ts" "$transpiled/src/$module.ts" \
    "$smoke_test_typescript_directory"
done
smoke_test_node_reference=$transpiled/src/main.ts
check_program "$copies/typescript" src/main.ts
smoke_test_node_reference=""

check_server bun server.ts "" "GET /notes" 'POST /notes {"text":"Try jsn"}' "GET /notes" "GET /"
check_server web/hono server.js "hono @hono/node-server" "GET /" "GET /api/hello/Ada" \
  "GET /api/hello/%C3%A9" "GET /missing" "POST / x"

if [ "$failure_count" -ne 0 ]; then
  echo "FAIL: $failure_count of the getting started guides' checks failed." >&2
  exit 1
fi
echo "PASS: Every program of the getting started guides behaved exactly like node."
