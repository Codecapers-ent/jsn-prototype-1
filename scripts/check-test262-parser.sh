#!/usr/bin/env bash
#
# Checks the parser against the Test262 tests with `<compiler> --parse`, as modules, and writes
# the results to a directory. It runs two sets of tests:
#
# - The test262-parser-tests package: each `pass` and `pass-explicit` file that acorn accepts as a
#   module must print acorn's exact tree, and each `fail` and `early` file that acorn rejects as a
#   module must be rejected.
# - Test262's test/language and test/built-ins: a file whose frontmatter has `negative: phase:
#   parse` must be rejected, and every other file accepted. A file whose flags hold `noStrict` or
#   `raw` runs only as a script, and a file whose features are past ECMAScript 2025 tests syntax
#   jsn leaves out, so both are skipped. A file without the `module` flag is a script test, so it
#   is skipped when acorn, parsing it as a module, disagrees with its expected result, such as a
#   script that names a variable `await`.
#
# Direct eval is banned in jsn (CLAUDE.md), so a file that should be accepted and calls eval
# directly is a banned test, not a skipped one, when the one error jsn gives is its own refusal,
# "<file>:<line>:<column>: eval is not supported: jsn compiles programs ahead of time". Any other
# error still fails it. Banned tests are counted apart and listed in banned.txt.
#
# It prints the passed, failed and skipped counts of each group and the failures of each area of
# Test262, and writes every failure and every skipped file to lists in the result directory. It
# runs the files in parallel, as many at a time as the processors or the PARALLEL_COUNT
# environment variable says. CI's Linux x86_64 workflow runs it after every push, through
# scripts/test-everything.sh --ci --only parser-check. It needs node, acorn and the
# test262-parser-tests package installed in one directory, and a clone of Test262 in another.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target parser-check "$0" "$@"
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"
baseline_partial=""
if [ "$#" -gt 2 ]; then
  baseline_partial="it read acorn or Test262 from another directory"
fi

if [ "$#" -lt 2 ] || [ "$#" -gt 4 ]; then
  echo "Usage: scripts/check-test262-parser.sh <compiler> <result-directory> [<acorn-directory>] [<test262-directory>]" >&2
  echo "Parses the Test262 parser tests and Test262's language and built-ins tests with" >&2
  echo "'<compiler> --parse' and writes the results to <result-directory>. <acorn-directory> holds" >&2
  echo "node_modules with acorn and test262-parser-tests, and tree.mjs, which prints acorn's tree" >&2
  echo "in the format of --parse (default /tmp/acorncheck). <test262-directory> is a clone of" >&2
  echo "https://github.com/tc39/test262 (default /tmp/test262)." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
result_directory=$(cd "$2" && pwd)
acorn_directory=${3:-/tmp/acorncheck}
test262_directory=${4:-/tmp/test262}

if ! command -v node > /dev/null; then
  echo "FAIL: The check needs node to run acorn." >&2
  exit 1
fi
for needed in "$acorn_directory/tree.mjs" "$acorn_directory/node_modules/acorn" \
  "$acorn_directory/node_modules/test262-parser-tests/pass" "$test262_directory/test/language"; do
  if [ ! -e "$needed" ]; then
    echo "FAIL: The check needs $needed." >&2
    exit 1
  fi
done

jobs_file="$result_directory/jobs.tsv"
results_file="$result_directory/results.tsv"
failures_file="$result_directory/failures.txt"
skipped_file="$result_directory/skipped.txt"
banned_file="$result_directory/banned.txt"
output_directory="$result_directory/output"
rm -rf "$output_directory"
mkdir -p "$output_directory"

#
# Writes one line to jobs.tsv for each file to run, `<group> <expectation> <path>` separated by
# tabs, where the expectation is `tree` (accepted, with acorn's tree), `accept` or `reject`, and
# one line to skipped.txt for each file left out, with the reason. It reads every file in one node
# process, which parses with acorn in place, because starting node for each file would take most
# of the run.
#
echo "Listing the tests..."
node --input-type=module - "$acorn_directory" "$test262_directory" "$jobs_file" "$skipped_file" <<'EOF'
import { readdirSync, readFileSync, writeFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [acornDirectory, test262Directory, jobsFile, skippedFile] = process.argv.slice(2);
const acorn = await import(pathToFileURL(join(acornDirectory, "node_modules/acorn/dist/acorn.mjs")));

// The features of Test262 past ECMAScript 2025 that change the grammar.
const laterFeatures = new Set(["decorators", "source-phase-imports",
  "source-phase-imports-module-source", "import-defer", "export-defer",
  "explicit-resource-management"]);

const jobs = [];
const skipped = [];

function acceptsAsModule(source) {
  try {
    acorn.parse(source, { ecmaVersion: 2025, sourceType: "module", allowHashBang: true });
    return true;
  } catch {
    return false;
  }
}

function listFiles(directory) {
  const files = [];
  const pending = [directory];
  while (pending.length > 0) {
    const current = pending.pop();
    for (const name of readdirSync(current)) {
      const path = join(current, name);
      if (statSync(path).isDirectory()) {
        pending.push(path);
      } else if (name.endsWith(".js")) {
        files.push(path);
      }
    }
  }
  return files.sort();
}

function frontmatterList(frontmatter, key) {
  const inline = frontmatter.match(new RegExp("^" + key + ":\\s*\\[([^\\]]*)\\]", "m"));
  if (inline) {
    return inline[1].split(",").map(item => item.trim()).filter(item => item.length > 0);
  }
  const block = frontmatter.match(new RegExp("^" + key + ":\\s*\\n((?:\\s+-.*\\n?)*)", "m"));
  if (block) {
    return block[1].split("\n").map(line => line.replace(/^\s*-\s*/, "").trim())
      .filter(item => item.length > 0);
  }
  return [];
}

const parserTests = join(acornDirectory, "node_modules/test262-parser-tests");
for (const [directory, accepted] of [["pass", true], ["pass-explicit", true], ["fail", false],
  ["early", false]]) {
  const group = "parser-tests " + directory;
  for (const path of listFiles(join(parserTests, directory))) {
    const source = readFileSync(path, "utf8");
    if (acceptsAsModule(source) !== accepted) {
      skipped.push(group + "\t" + path + "\tacorn " +
        (accepted ? "rejects" : "accepts") + " it as a module");
      continue;
    }
    jobs.push(group + "\t" + (accepted ? "tree" : "reject") + "\t" + path);
  }
}

for (const area of ["language", "built-ins"]) {
  for (const path of listFiles(join(test262Directory, "test", area))) {
    const source = readFileSync(path, "utf8");
    const match = source.match(/\/\*---([\s\S]*?)---\*\//);
    const frontmatter = match ? match[1] : "";
    const flags = frontmatterList(frontmatter, "flags");
    const features = frontmatterList(frontmatter, "features");
    const negative = frontmatter.match(/negative:[\s\S]*?phase:\s*(\w+)/);
    const accepted = !(negative && negative[1] === "parse");
    const group = "test262 " + area + " " + (accepted ? "accept" : "reject");
    if (flags.includes("noStrict") || flags.includes("raw")) {
      skipped.push(group + "\t" + path + "\truns only as a script (" +
        flags.filter(flag => flag === "noStrict" || flag === "raw").join(", ") + ")");
      continue;
    }
    const later = features.filter(feature => laterFeatures.has(feature));
    if (later.length > 0) {
      skipped.push(group + "\t" + path + "\tfeature past ECMAScript 2025: " + later.join(", "));
      continue;
    }
    if (!flags.includes("module") && acceptsAsModule(source) !== accepted) {
      skipped.push(group + "\t" + path + "\tscript test that acorn " +
        (accepted ? "rejects" : "accepts") + " as a module");
      continue;
    }
    jobs.push(group + "\t" + (accepted ? "accept" : "reject") + "\t" + path);
  }
}

writeFileSync(jobsFile, jobs.join("\n") + "\n");
writeFileSync(skippedFile, skipped.join("\n") + (skipped.length > 0 ? "\n" : ""));
EOF

#
# Runs one job: parses the file with the compiler and prints `PASS` or `FAIL`, the group, the
# path and, for a failure, the reason, separated by tabs. A tree job also compares the tree with
# acorn's and keeps both trees in the output directory when they differ.
#
# Each file costs as few programs as it can, because the check runs over 50,000 of them and a
# program started for each, a timeout wrapper, a removal or two and a line count, once took as
# long as the compiler itself. jsn writes its tree and its errors into the worker's own files,
# which the next file overwrites, so only a tree that differs is moved to its own name; the shell
# reads the error's lines itself; check_files limits each compile to 20 s of processor time; and
# acorn's trees are removed together at the end.
#
#   $1  the job's line from jobs.tsv
#
check_one_file() {
  local name group expectation path
  IFS=$'\t' read -r name group expectation path <<< "$1"
  local exit_code=0
  # Only a tree job compares jsn's tree, so the others send it nowhere.
  local tree_output=/dev/null
  if [ "$expectation" = tree ]; then
    tree_output=$worker_tree_file
  fi
  "$compiler" --parse "$path" > "$tree_output" 2> "$worker_error_file" || exit_code=$?
  local message=""
  local error_lines=()
  if [ "$exit_code" -ne 0 ]; then
    mapfile -t error_lines < "$worker_error_file"
    message=${error_lines[0]:-}
    message=${message:0:300}
  fi
  if [ "$exit_code" -eq 1 ] && [ "$expectation" != reject ] &&
    [ "${#error_lines[@]}" -eq 1 ] &&
    [[ "$message" =~ ^"$path":[0-9]+:[0-9]+:\ eval\ is\ not\ supported:\ jsn\ compiles\ programs\ ahead\ of\ time$ ]]; then
    printf 'BANNED\t%s\t%s\tcalls eval directly, which is banned in jsn\n' "$group" "$path"
    return
  fi
  case "$expectation" in
    reject)
      if [ "$exit_code" -eq 1 ]; then
        printf 'PASS\t%s\t%s\n' "$group" "$path"
      elif [ "$exit_code" -eq 0 ]; then
        printf 'FAIL\t%s\t%s\taccepted, expected a syntax error\n' "$group" "$path"
      else
        printf 'FAIL\t%s\t%s\texit code %s %s\n' "$group" "$path" "$exit_code" "$message"
      fi
      ;;
    accept)
      if [ "$exit_code" -eq 0 ]; then
        printf 'PASS\t%s\t%s\n' "$group" "$path"
      else
        printf 'FAIL\t%s\t%s\texit code %s %s\n' "$group" "$path" "$exit_code" "$message"
      fi
      ;;
    tree)
      if [ "$exit_code" -ne 0 ]; then
        printf 'FAIL\t%s\t%s\texit code %s %s\n' "$group" "$path" "$exit_code" "$message"
      elif cmp -s "$worker_tree_file" "$output_directory/$name.acorn"; then
        printf 'PASS\t%s\t%s\n' "$group" "$path"
      else
        mv "$worker_tree_file" "$output_directory/$name.jsn"
        printf 'FAIL\t%s\t%s\ttree differs from acorn: diff %s %s\n' "$group" "$path" \
          "$output_directory/$name.acorn" "$output_directory/$name.jsn"
      fi
      ;;
  esac
}

#
# Checks each job of a batch, so xargs starts one shell for many files rather than one for each.
# The shell's processor-time limit of 20 s applies to each compile it starts on its own, so a
# compile that loops is stopped, as `timeout 20` once stopped it, without a program to start for
# each file; the shell's own time over a batch is a small part of that.
#
check_files() {
  local job
  ulimit -t 20
  worker_tree_file="$output_directory/worker-$BASHPID.jsn"
  worker_error_file="$output_directory/worker-$BASHPID.error"
  for job in "$@"; do
    check_one_file "$job"
  done
  rm -f "$worker_tree_file" "$worker_error_file"
}

export -f check_one_file check_files
export compiler acorn_directory output_directory

#
# Each job gets its line number as its name, for its output files. acorn's tree of every tree
# job is written first, by one node process, rather than one process for each file.
#
numbered_jobs_file="$result_directory/numbered-jobs.tsv"
awk -F '\t' 'BEGIN { OFS = "\t" } { print NR, $0 }' "$jobs_file" > "$numbered_jobs_file"
awk -F '\t' -v directory="$output_directory" '$3 == "tree" { print $4 "\t" directory "/" $1 ".acorn" }' \
  "$numbered_jobs_file" > "$result_directory/trees.tsv"
node "$acorn_directory/tree.mjs" --batch "$result_directory/trees.tsv" "$acorn_directory"

job_count=$(wc -l < "$jobs_file")
parallel_count=${PARALLEL_COUNT:-$(getconf _NPROCESSORS_ONLN)}
echo "Parsing $job_count files, $parallel_count at a time..."
tr '\n' '\0' < "$numbered_jobs_file" |
  xargs -0 -n 64 -P "$parallel_count" bash -c 'check_files "$@"' _ > "$results_file"

#
# The banned tests, which call eval directly, go in their own list, with their reason.
#
awk -F '\t' 'BEGIN { OFS = "\t" } $1 == "BANNED" { print $2, $3, $4 }' "$results_file" > "$banned_file"
# acorn's tree of every tree job is removed, but for the trees that differ from jsn's, which the
# failure names.
awk -F '\t' -v directory="$output_directory" '
    NR == FNR { if ($1 == "FAIL" && $4 ~ /^tree differs/) { kept[$3] = 1 } ; next }
    $3 == "tree" && !($4 in kept) { print directory "/" $1 ".acorn" }
  ' "$results_file" "$numbered_jobs_file" | tr '\n' '\0' | xargs -0 rm -f

#
# The counts of each group, then the failures of each area: for Test262, the first three
# directories under test/, such as language/expressions/class, and for the parser tests, the
# group.
#
echo
printf '%-34s %8s %8s %8s %8s\n' "Group" "Passed" "Failed" "Skipped" "Banned"
cut -f 1 "$jobs_file" | sort -u | while read -r group; do
  passed=$(awk -F '\t' -v group="$group" '$1 == "PASS" && $2 == group' "$results_file" | wc -l)
  failed=$(awk -F '\t' -v group="$group" '$1 == "FAIL" && $2 == group' "$results_file" | wc -l)
  skipped=$(awk -F '\t' -v group="$group" '$1 == group' "$skipped_file" | wc -l)
  banned=$(awk -F '\t' -v group="$group" '$1 == group' "$banned_file" | wc -l)
  printf '%-34s %8d %8d %8d %8d\n' "$group" "$passed" "$failed" "$skipped" "$banned"
done

awk -F '\t' '$1 == "FAIL" { print $2 "\t" $3 "\t" $4 }' "$results_file" |
  sort -t "$(printf '\t')" -k 2 > "$failures_file"
failure_count=$(wc -l < "$failures_file")
if [ "$failure_count" -gt 0 ]; then
  echo
  echo "Failures by area:"
  awk -F '\t' '{
      path = $2
      if (index(path, "/test/") > 0) {
        area = substr(path, index(path, "/test/") + 6)
        part_count = split(area, parts, "/")
        area = parts[1] "/" parts[2]
        if (part_count > 3) {
          area = area "/" parts[3]
        }
      } else {
        area = $1
      }
      count[area]++
    }
    END { for (area in count) printf "%8d  %s\n", count[area], area }' "$failures_file" | sort -rn
fi
echo
echo "Failures: $failures_file"
echo "Skipped: $skipped_file"
echo "Banned: $banned_file"
echo "Results: $results_file"
if [ "$failure_count" -gt 0 ]; then
  echo "FAIL: $failure_count of $job_count files gave the wrong result." >&2
  exit 1
fi
echo "PASS: Every one of the $job_count files gave the expected result."
record_baseline parser-check "$compiler" "$baseline_partial"
