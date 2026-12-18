#!/usr/bin/env bash
#
# Runs Test262's run-time tests, test/language and test/built-ins, through jsn and writes the
# results to a directory. For each test it writes one module: the harness files the test needs
# (assert.js and sta.js, doneprintHandle.js for an async test, then the files its `includes:`
# lists), a small `$262` object, then the test. It compiles that module with the compiler, runs
# the program with a timeout and classifies the result:
#
# - A test passes when the program exits with code 0, and an async test only when it also prints
#   `Test262:AsyncTestComplete`.
# - A test whose frontmatter has `negative: phase: runtime` or `phase: resolution` passes when the
#   program, or for resolution the compiler, fails with the named error.
# - A test with `negative: phase: parse` is the parser check's job (check-test262-parser.sh), so it
#   is skipped. So is a test whose flags hold `noStrict` or `raw`, which runs only as a script, a
#   test whose features come after ECMAScript 2025 and that jsn does not ship (a later feature that
#   node v26 ships, such as Temporal, runs), and a test that needs a `$262` host hook the
#   module cannot provide (agent, createRealm, evalScript, IsHTMLDDA, gc). jsn does not support
#   eval, so the tests under built-ins/eval and language/eval-code are skipped, and so is any other
#   test whose source calls eval directly (a compile error in jsn). The Function constructors,
#   which compile source text at run time, throw an EvalError in jsn, so a test whose source calls
#   Function, AsyncFunction, GeneratorFunction or AsyncGeneratorFunction is skipped too.
#
# Each test is compiled to its own program, so the tests run in parallel, one for each CPU. A
# result is cached under a hash of the module's source, the files beside a module test, the
# compiler and the runtime library files beside it, so a second run only runs the tests whose
# module, compiler or runtime changed. It prints the
# passed, failed and skipped counts of each directory under language and built-ins and writes
# results.tsv, failures.txt (grouped by directory) and skipped.txt.
#

set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "Usage: scripts/check-test262.sh <compiler> <result-directory> [<directory>...]" >&2
  echo "Compiles and runs Test262's test/language and test/built-ins tests with <compiler> and" >&2
  echo "writes the results to <result-directory>. Each <directory> is a path under test/, such" >&2
  echo "as built-ins/Array, that limits the run to the tests in it. TEST262_DIRECTORY is the" >&2
  echo "clone of https://github.com/tc39/test262 (default /tmp/test262), TEST262_TIMEOUT the" >&2
  echo "seconds each compile and each run may take (default 10)." >&2
  exit 2
fi
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
result_directory=$(cd "$2" && pwd)
shift 2
test262_directory=${TEST262_DIRECTORY:-/tmp/test262}
test_timeout=${TEST262_TIMEOUT:-10}
directories=("$@")
if [ "${#directories[@]}" -eq 0 ]; then
  directories=(language built-ins)
fi

if ! command -v node > /dev/null; then
  echo "FAIL: The check needs node to list the tests." >&2
  exit 1
fi
if ! command -v timeout > /dev/null; then
  echo "FAIL: The check needs the timeout command." >&2
  exit 1
fi
for directory in "${directories[@]}"; do
  if [ ! -d "$test262_directory/test/$directory" ]; then
    echo "FAIL: The check needs $test262_directory/test/$directory." >&2
    exit 1
  fi
done

jobs_file="$result_directory/jobs.tsv"
results_file="$result_directory/results.tsv"
failures_file="$result_directory/failures.txt"
skipped_file="$result_directory/skipped.txt"
modules_directory="$result_directory/modules"
cache_directory="$result_directory/cache"
work_directory="$result_directory/work"
rm -rf "$modules_directory" "$work_directory"
mkdir -p "$modules_directory" "$cache_directory" "$work_directory"

#
# Writes one module for each test to run into the modules directory, named by a checksum of the
# test's path, and one line to jobs.tsv for each, `<path> <expectation> <module-flag> <module>`
# separated by tabs, where the expectation is `pass`, `async`, `runtime:<error>` or
# `resolution:<error>`. Writes one line to skipped.txt for each test left out, `<path> <reason>`.
# One node process reads every test, because starting a process for each would take most of the
# listing.
#
echo "Listing the tests..."
node --input-type=module - "$test262_directory" "$jobs_file" "$skipped_file" \
  "$modules_directory" "${directories[@]}" <<'EOF'
import { readdirSync, readFileSync, writeFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { createHash } from "node:crypto";

const [test262Directory, jobsFile, skippedFile, modulesDirectory, ...directories] =
  process.argv.slice(2);

// The features of Test262 that come after ECMAScript 2025 and that jsn does not ship, and those
// that need a second realm or a host hook a compiled module cannot provide. A later feature
// that node v26 ships, and so the standard library check counts, such as Temporal, `using` and
// DisposableStack, Map.prototype.getOrInsert, Error.isError, Uint8Array.fromBase64,
// RegExp.escape, Array.fromAsync, Iterator.concat, JSON.rawJSON, Atomics.pause and
// Intl.Locale's info methods, is run, so the run measures what the counted members do.
const skippedFeatures = new Set(["decorators", "source-phase-imports",
  "source-phase-imports-module-source", "import-defer", "export-defer", "ShadowRealm",
  "Math.sumPrecise", "joint-iteration", "canonical-tz", "immutable-arraybuffer",
  "nonextensible-applies-to-private", "await-dictionary", "iterator-chunking",
  "iterator-includes", "Iterator.prototype.join", "error-stack-accessor",
  "regexp-buffer-boundaries", "legacy-regexp", "cross-realm", "IsHTMLDDA", "host-gc-required"]);

// jsn does not support eval: the tests of eval itself are skipped by directory, and any other
// test that calls eval directly, `eval(` not after `.` or a name character, is skipped because
// the call is a compile error.
const evalDirectories = ["built-ins/eval", "language/eval-code"];
const directEvalCall = /(^|[^.\w$])eval\s*\(/m;
// jsn does not support the Function constructors either, since they compile source text at run
// time: a test that calls one, `Function(` or `new GeneratorFunction(` not after `.` or a name
// character, is skipped.
const functionConstructorCall = /(^|[^.\w$])(Async)?(Generator)?Function\s*\(/m;

// The `$262` hooks the shim leaves out; a test that names one is skipped.
const missingHooks = ["createRealm", "evalScript", "agent", "IsHTMLDDA", "gc(",
  "AbstractModuleSource"];

// Stands in for the host's `$262` and `print`. detachArrayBuffer detaches the buffer with
// ArrayBuffer.prototype.transfer, which leaves the original buffer detached.
const shim = `var print = function (message) { console.log(String(message)); };
var $262 = {
  global: globalThis,
  detachArrayBuffer: function (buffer) { buffer.transfer(); return null; },
};
`;

function listFiles(directory) {
  const files = [];
  const pending = [directory];
  while (pending.length > 0) {
    const current = pending.pop();
    for (const name of readdirSync(current)) {
      const path = join(current, name);
      if (statSync(path).isDirectory()) {
        pending.push(path);
      } else if (name.endsWith(".js") && !name.includes("_FIXTURE")) {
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

// fnGlobalObject.js finds the global object with `Function("return this;")()`, which throws in
// jsn (no Function constructor); globalThis is the same object, so the harness uses it instead.
// resizableArrayBufferUtils.js builds its typed array subclasses from a string with `new Function`;
// without them its list of constructors holds undefined, so the same classes are written out here.
const harness = new Map();
function harnessFile(name) {
  if (!harness.has(name)) {
    let text = readFileSync(join(test262Directory, "harness", name), "utf8");
    if (name === "fnGlobalObject.js") {
      text = text.replace('Function("return this;")()', "globalThis");
    }
    if (name === "resizableArrayBufferUtils.js") {
      text = text.replace(
        "new Function('return class My' + type + ' extends ' + type + ' {}')()",
        "({ Uint8Array: class MyUint8Array extends Uint8Array {}, " +
          "Float32Array: class MyFloat32Array extends Float32Array {}, " +
          "BigInt64Array: class MyBigInt64Array extends BigInt64Array {} })[type]");
    }
    harness.set(name, text);
  }
  return harness.get(name);
}

const jobs = [];
const skipped = [];
for (const directory of directories) {
  for (const path of listFiles(join(test262Directory, "test", directory))) {
    const source = readFileSync(path, "utf8");
    const match = source.match(/\/\*---([\s\S]*?)---\*\//);
    const frontmatter = match ? match[1] : "";
    const flags = frontmatterList(frontmatter, "flags");
    const features = frontmatterList(frontmatter, "features");
    const includes = frontmatterList(frontmatter, "includes");
    const negative = frontmatter.match(/negative:\s*\n\s+phase:\s*(\w+)\s*\n\s+type:\s*(\w+)/) ||
      frontmatter.match(/negative:\s*\n\s+type:\s*(\w+)\s*\n\s+phase:\s*(\w+)/);
    let phase = "";
    let errorType = "";
    if (negative) {
      const typeFirst = negative[0].indexOf("type") < negative[0].indexOf("phase");
      phase = typeFirst ? negative[2] : negative[1];
      errorType = typeFirst ? negative[1] : negative[2];
    }
    if (phase === "parse") {
      skipped.push(path + "\tparse-phase negative test, checked by check-test262-parser.sh");
      continue;
    }
    const slashPath = path.replaceAll("\\", "/");
    if (evalDirectories.some(directory => slashPath.includes("/test/" + directory + "/"))) {
      skipped.push(path + "\ttests eval, which jsn does not support");
      continue;
    }
    if (directEvalCall.test(source)) {
      skipped.push(path + "\tcalls eval directly, a compile error in jsn");
      continue;
    }
    if (functionConstructorCall.test(source)) {
      skipped.push(path + "\tcalls a Function constructor, which jsn does not support");
      continue;
    }
    const scriptFlags = flags.filter(flag => flag === "noStrict" || flag === "raw");
    if (scriptFlags.length > 0) {
      skipped.push(path + "\truns only as a script (" + scriptFlags.join(", ") + ")");
      continue;
    }
    if (flags.includes("CanBlockIsFalse")) {
      skipped.push(path + "\tneeds a host whose main thread cannot block");
      continue;
    }
    const later = features.filter(feature => skippedFeatures.has(feature));
    if (later.length > 0) {
      skipped.push(path + "\tfeature past ECMAScript 2025 that jsn does not ship, or a host hook: " +
        later.join(", "));
      continue;
    }
    const async = flags.includes("async");
    const names = ["assert.js", "sta.js"];
    if (async) {
      names.push("doneprintHandle.js");
    }
    for (const name of includes) {
      if (!names.includes(name)) {
        names.push(name);
      }
    }
    const parts = names.map(name => harnessFile(name));
    const hook = missingHooks.find(name =>
      [source, ...parts].some(text => text.includes("$262." + name)));
    if (hook !== undefined) {
      skipped.push(path + "\tneeds the host hook $262." + hook.replace("(", ""));
      continue;
    }
    //
    // A script test's top-level `this` is the global object, where a module's is undefined, so
    // the harness and the test run inside a function called with globalThis as `this`. A module
    // test runs as it is.
    //
    let module = shim + parts.join("\n") + "\n" + source;
    if (!flags.includes("module")) {
      module = shim + "(function () {\n" + parts.join("\n") + "\n" + source +
        "\n}).call(globalThis);\n";
    }
    const name = createHash("sha1").update(path).digest("hex");
    writeFileSync(join(modulesDirectory, name + ".js"), module);
    let expectation = async ? "async" : "pass";
    if (phase !== "") {
      expectation = phase + ":" + errorType;
    }
    jobs.push(path + "\t" + expectation + "\t" + (flags.includes("module") ? "1" : "0") + "\t" +
      name);
  }
}

writeFileSync(jobsFile, jobs.join("\n") + (jobs.length > 0 ? "\n" : ""));
writeFileSync(skippedFile, skipped.join("\n") + (skipped.length > 0 ? "\n" : ""));
EOF

#
# Runs one job and prints `PASS` or `FAIL`, the path and, for a failure, the reason, separated by
# tabs. A module test is compiled from a copy of its directory, so the files it imports are
# beside it. The line is cached under the hash of the module, the copied directory's files and
# the compiler, and a cached line is printed without compiling.
#
#   $1  the job's line from jobs.tsv
#
check_one_test() {
  local path expectation module_flag name
  IFS=$'\t' read -r path expectation module_flag name <<< "$1"
  local module="$modules_directory/$name.js"
  local key
  if [ "$module_flag" = "1" ]; then
    key=$( (cat "$module"; find "$(dirname "$path")" -type f -print0 | sort -z |
      xargs -0 cat; printf '%s' "$compiler_hash") | sha1sum | cut -d ' ' -f 1)
  else
    key=$( (cat "$module"; printf '%s' "$compiler_hash") | sha1sum | cut -d ' ' -f 1)
  fi
  local cached="$cache_directory/$key"
  if [ -f "$cached" ]; then
    local cached_outcome cached_reason
    IFS=$'\t' read -r cached_outcome cached_reason < "$cached"
    if [ "$cached_outcome" = "PASS" ]; then
      printf 'PASS\t%s\n' "$path"
    else
      printf 'FAIL\t%s\t%s\n' "$path" "$cached_reason"
    fi
    return
  fi
  local work="$work_directory/$name"
  local entry
  mkdir -p "$work"
  if [ "$module_flag" = "1" ]; then
    cp -r "$(dirname "$path")/." "$work/"
    entry="$work/$(basename "$path")"
  else
    entry="$work/test.js"
  fi
  cp "$module" "$entry"
  local compile_code=0 run_code=0 outcome reason=""
  (cd "$work" && timeout "$test_timeout" "$compiler" "$entry" "$work/program" \
    > "$work/compile.out" 2>&1) || compile_code=$?
  if [ "$compile_code" -eq 0 ]; then
    (cd "$work" && timeout "$test_timeout" "$work/program" > "$work/stdout" 2> "$work/stderr" \
      < /dev/null) || run_code=$?
  fi
  local message
  message=$( (head -n 1 "$work/compile.out"; head -n 1 "$work/stderr" 2> /dev/null) |
    tr -d '\0' | tr '\t' ' ' | head -n 1 | cut -c 1-300)
  case "$expectation" in
    pass | async)
      if [ "$compile_code" -ne 0 ]; then
        outcome=FAIL
        reason="compile exit code $compile_code: $message"
      elif [ "$run_code" -eq 124 ]; then
        outcome=FAIL
        reason="timed out after $test_timeout s"
      elif [ "$run_code" -ne 0 ]; then
        outcome=FAIL
        reason="exit code $run_code: $message"
      elif [ "$expectation" = "async" ] &&
        ! grep -q '^Test262:AsyncTestComplete$' "$work/stdout"; then
        outcome=FAIL
        reason="no Test262:AsyncTestComplete: $(grep -m 1 'Test262:' "$work/stdout" |
          tr '\t' ' ' | cut -c 1-300)"
      else
        outcome=PASS
      fi
      ;;
    runtime:* | resolution:*)
      local error_type=${expectation#*:}
      if [ "${expectation%%:*}" = "resolution" ] && [ "$compile_code" -ne 0 ] &&
        [ "$compile_code" -ne 124 ]; then
        outcome=PASS
      elif [ "$compile_code" -ne 0 ]; then
        outcome=FAIL
        reason="compile exit code $compile_code: $message"
      elif [ "$run_code" -eq 0 ]; then
        outcome=FAIL
        reason="ran without error, expected $error_type"
      elif [ "$run_code" -eq 124 ]; then
        outcome=FAIL
        reason="timed out after $test_timeout s"
      elif grep -qw "$error_type" "$work/stderr"; then
        outcome=PASS
      else
        outcome=FAIL
        reason="expected $error_type: $message"
      fi
      ;;
  esac
  if [ "$outcome" = "PASS" ]; then
    printf 'PASS\n' > "$cached"
    printf 'PASS\t%s\n' "$path"
  else
    printf 'FAIL\t%s\n' "$reason" > "$cached"
    printf 'FAIL\t%s\t%s\n' "$path" "$reason"
  fi
  rm -rf "$work"
}
# The compiled programs link the runtime library files beside the compiler, in ../lib, so a
# rebuilt runtime must rerun the tests even when the compiler binary is the same.
compiler_hash=$( (sha1sum "$compiler"; find "$(dirname "$compiler")/../lib" -type f -print0 2>/dev/null |
  sort -z | xargs -0 -r sha1sum) | sha1sum | cut -d ' ' -f 1)
export -f check_one_test
export compiler compiler_hash modules_directory cache_directory work_directory test_timeout

job_count=$(wc -l < "$jobs_file")
parallel_count=$(getconf _NPROCESSORS_ONLN)
echo "Compiling and running $job_count tests, $parallel_count at a time..."
start_seconds=$(date +%s)
tr '\n' '\0' < "$jobs_file" |
  xargs -0 -n 1 -P "$parallel_count" bash -c 'check_one_test "$1"' _ > "$results_file"
elapsed_seconds=$(( $(date +%s) - start_seconds ))
rm -rf "$work_directory"
# TEST262_KEEP_MODULES=1 keeps the modules, so a failing test can be run again, or run with node.
if [ "${TEST262_KEEP_MODULES:-0}" != "1" ]; then
  rm -rf "$modules_directory"
fi

#
# The counts of each directory under language and built-ins, such as built-ins/Array, then the
# failures grouped by the directory that holds them.
#
directory_of() {
  awk -F '\t' -v column="$1" '{
      path = $column
      area = substr(path, index(path, "/test/") + 6)
      split(area, parts, "/")
      print parts[1] "/" parts[2] "\t" $1
    }'
}
echo
printf '%-48s %8s %8s %8s\n' "Directory" "Passed" "Failed" "Skipped"
{
  directory_of 2 < "$results_file"
  awk -F '\t' '{ print "SKIP\t" $1 }' "$skipped_file" | directory_of 2
} | awk -F '\t' '{
    count[$1 "\t" $2]++
    seen[$1] = 1
  }
  END {
    for (directory in seen) {
      printf "%-48s %8d %8d %8d\n", directory, count[directory "\tPASS"],
        count[directory "\tFAIL"], count[directory "\tSKIP"]
    }
  }' | sort
passed=$(grep -c '^PASS' "$results_file" || true)
failed=$(grep -c '^FAIL' "$results_file" || true)
skipped=$(wc -l < "$skipped_file")
printf '%-48s %8d %8d %8d\n' "Total" "$passed" "$failed" "$skipped"
echo "Ran $job_count tests in $elapsed_seconds s."

awk -F '\t' '$1 == "FAIL" {
    path = $2
    directory = substr(path, index(path, "/test/") + 6)
    sub(/\/[^\/]*$/, "", directory)
    print directory "\t" path "\t" $3
  }' "$results_file" | sort | awk -F '\t' '{
    if ($1 != current) {
      if (current != "") {
        print ""
      }
      current = $1
      print current
    }
    print "  " $2 "\t" $3
  }' > "$failures_file"
echo
echo "Failures: $failures_file"
echo "Skipped: $skipped_file"
echo "Results: $results_file"
if [ "$failed" -gt 0 ]; then
  echo "FAIL: $failed of $job_count tests gave the wrong result." >&2
  exit 1
fi
echo "PASS: Every one of the $job_count tests gave the expected result."
