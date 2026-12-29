#!/usr/bin/env bash
#
# Runs the JavaScript conformance checklist: the tests of the JavaScript language standard,
# ECMA-262, from Test262, its official test suite, under test/language and test/built-ins. Each
# test runs through jsn and through node v26, the reference, and the results go to a directory.
# For each test it writes one file: the harness files the test needs (assert.js and sta.js,
# doneprintHandle.js for an async test, then the files its `includes:` lists), a small `$262`
# object, then the test. jsn compiles that file and runs the program, node runs the file, each with
# a timeout, and each result is classified:
#
# - A test passes when the program exits with code 0, and an async test only when it also prints
#   `Test262:AsyncTestComplete`.
# - A test whose frontmatter has `negative: phase: parse` passes when jsn's compiler rejects it,
#   and for node when node fails to load it with the named error.
# - A test whose frontmatter has `negative: phase: runtime` or `phase: resolution` passes when the
#   program, or for resolution the compiler, fails with the named error.
# - A test flagged `module` runs as a module, a test flagged `noStrict` or `raw` as a CommonJS
#   file, so in non-strict mode, and any other test as a module, so in strict mode.
#
# A test node fails itself is listed but not counted, as in the other compatibility checklists,
# so a feature node v26 does not ship counts for nothing. Left out are the tests that need code
# made at run time, which jsn bans (eval and the Function constructors), and the tests that need a
# host hook a compiled program cannot provide (a second realm, agents, evalScript, IsHTMLDDA, gc).
#
# Each test is compiled to its own program, so the tests run in parallel, one for each CPU. A
# result is cached under a hash of the test's file, the files beside a module test and the
# compiler, which holds the runtime images, or node's version, so a second run only runs what changed.
# Results of any other compiler or node, and empty or unfinished ones, are removed as it starts.
# It prints the counts of each directory under language and built-ins and writes results.tsv in
# the columns of the other checklists, results.tsv.md (the checklist), failures.txt and
# skipped.txt. Like the other compatibility checks, it ends with code 0 once the checklist is
# written, and with code 1 only when the check cannot run.
#

set -euo pipefail

# Fails when the check runs past its target time (scripts/test-targets.tsv): a workflow share's
# when CONFORMANCE_SHARD names one, and the whole run's otherwise.
source "$(dirname "$0")/test-target-lib.sh"
if [ -n "${CONFORMANCE_SHARD:-}" ]; then
  run_within_target conformance-share "$0" "$@"
else
  run_within_target conformance "$0" "$@"
fi
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"

merge=0
if [ "${1:-}" = "--merge" ]; then
  merge=1
  shift
fi
if [ "$#" -lt 2 ]; then
  echo "Usage: scripts/check-conformance.sh <compiler> <result-directory> [<directory>...]" >&2
  echo "       scripts/check-conformance.sh --merge <result-directory> <shard-directory>..." >&2
  echo "Compiles and runs Test262's test/language and test/built-ins tests with <compiler> and" >&2
  echo "writes the results to <result-directory>. Each <directory> is a path under test/, such" >&2
  echo "as built-ins/Array, that limits the run to the tests in it. TEST262_DIRECTORY is the" >&2
  echo "clone of https://github.com/tc39/test262 (default /tmp/test262), TEST262_TIMEOUT the" >&2
  echo "seconds each compile and each run may take (default 10). CONFORMANCE_SHARD=<i>/<n>" >&2
  echo "runs only the i-th of n equal shares of the tests, and --merge writes the checklist of" >&2
  echo "every test from the result directories of all n shares." >&2
  exit 2
fi
if [ "$merge" -eq 1 ]; then
  mkdir -p "$1"
  result_directory=$(cd "$1" && pwd)
  shift
  shard_directories=("$@")
else
  compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
  mkdir -p "$2"
  result_directory=$(cd "$2" && pwd)
  shift 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
test262_directory=${TEST262_DIRECTORY:-/tmp/test262}
test_timeout=${TEST262_TIMEOUT:-10}
directories=("$@")
if [ "${#directories[@]}" -eq 0 ]; then
  directories=(language built-ins)
fi
results_file="$result_directory/results.tsv"
failures_file="$result_directory/failures.txt"
skipped_file="$result_directory/skipped.txt"
runs_file="$result_directory/runs.tsv"
commit_file="$result_directory/test262-commit.txt"

#
# A merge writes the checklist from the shares' results: every share's runs.tsv, its tests after
# the EvalError filter below, and their skipped.txt files, which each list every test the listing
# left out, so a line that appears in all of them is kept once. The checklist then comes out the
# same as from one run of every test, since every table below is sorted.
#
if [ "$merge" -eq 1 ]; then
  : > "$runs_file"
  : > "$skipped_file.all"
  job_count=0
  for shard_directory in "${shard_directories[@]}"; do
    for file in runs.tsv skipped.txt jobs.tsv test262-commit.txt share.txt; do
      if [ ! -f "$shard_directory/$file" ]; then
        echo "FAIL: The merge needs $shard_directory/$file." >&2
        exit 1
      fi
    done
    cat "$shard_directory/runs.tsv" >> "$runs_file"
    cat "$shard_directory/skipped.txt" >> "$skipped_file.all"
    job_count=$((job_count + $(wc -l < "$shard_directory/jobs.tsv")))
  done
  # Every share of one split must be there once, or the checklist would count only some tests.
  merged_shares=$(for shard_directory in "${shard_directories[@]}"; do
    cat "$shard_directory/share.txt"
  done | LC_ALL=C sort -u)
  expected_shares=$(shares=${merged_shares##*/}
    for ((index = 1; index <= shares; index++)); do echo "$index/$shares"; done | LC_ALL=C sort -u)
  if [ "$merged_shares" != "$expected_shares" ] ||
    [ "$(printf '%s\n' "$merged_shares" | wc -l)" -ne "${#shard_directories[@]}" ]; then
    echo "FAIL: The merge needs every share of the tests once, and got:" \
      "$(tr '\n' ' ' <<< "$merged_shares")" >&2
    exit 1
  fi
  LC_ALL=C sort -u "$skipped_file.all" > "$skipped_file"
  rm -f "$skipped_file.all"
  cp "${shard_directories[0]}/test262-commit.txt" "$commit_file"
  echo "Merged the results of $job_count tests from ${#shard_directories[@]} shares."
else
  if ! command -v node > /dev/null; then
    echo "FAIL: The check needs node to list the tests." >&2
    exit 1
  fi
  if ! command -v timeout > /dev/null; then
    echo "FAIL: The check needs the timeout command." >&2
    exit 1
  fi
  #
  # The Test262 commit the checklist runs, pinned so every run counts the same tests. When the
  # Test262 directory does not exist, the check fetches that commit into it.
  #
  test262_commit=2d7b22ad527737bf5017469aacffb5fa7ba19c60
  if [ ! -d "$test262_directory" ]; then
    echo "Fetching Test262 at $test262_commit into $test262_directory..."
    git init -q "$test262_directory"
    git -C "$test262_directory" fetch -q --depth 1 https://github.com/tc39/test262 "$test262_commit"
    git -C "$test262_directory" checkout -q FETCH_HEAD
  fi
  test262_head=$(git -C "$test262_directory" rev-parse HEAD 2>/dev/null || echo unknown)
  git -C "$test262_directory" rev-parse --short HEAD > "$commit_file" 2>/dev/null ||
    echo unknown > "$commit_file"
  if [ "$test262_head" != "$test262_commit" ]; then
    echo "Note: $test262_directory is at Test262 commit $test262_head, not the pinned" \
      "$test262_commit, so the counts may differ from CI's." >&2
  fi
  for directory in "${directories[@]}"; do
    if [ ! -d "$test262_directory/test/$directory" ]; then
      echo "FAIL: The check needs $test262_directory/test/$directory." >&2
      exit 1
    fi
  done

  jobs_file="$result_directory/jobs.tsv"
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
  # acorn tells which tests read the global object through `this` (see globalObjectUse below).
  node_tools_directory="$repository_root/tmp/node-tools"
  if [ ! -f "$node_tools_directory/node_modules/acorn/package.json" ]; then
    bash "$repository_root/scripts/install-acorn.sh" "$node_tools_directory" > /dev/null
  fi
  echo "Listing the tests..."
  node --input-type=module - "$test262_directory" "$jobs_file" "$skipped_file" \
    "$modules_directory" "$node_tools_directory" "${directories[@]}" <<'EOF'
  import { readdirSync, readFileSync, writeFileSync, statSync } from "node:fs";
  // The POSIX forms, so every path the listing writes has forward slashes on Windows too, as the
  // checklist's grouping by folder and the merge of the shares expect; Windows takes them.
  import { join, dirname } from "node:path/posix";
  import { createHash } from "node:crypto";
  import { createRequire } from "node:module";

  const [test262Directory, jobsFile, skippedFile, modulesDirectory, nodeToolsDirectory,
    ...directories] = process.argv.slice(2);
  const acorn = createRequire(join(nodeToolsDirectory, "package.json"))("acorn");

  // The features of Test262 that need a second realm or a host hook a compiled program cannot
  // provide. Every language feature runs, whether or not node v26 ships it: node runs each test
  // too, and a test node fails itself is listed but not counted, so a feature node does not ship,
  // such as decorators or ShadowRealm, counts for nothing either way.
  const hostFeatures = new Set(["cross-realm", "IsHTMLDDA", "host-gc-required"]);
  // The features of Test262 that are legacy, which jsn leaves out, as CLAUDE.md asks of new work
  // and docs/scope.md lists: `caller` is V8's Function.prototype.caller and arguments.caller,
  // which TC39 keeps only as its "legacy reflection features".
  const legacyFeatures = new Set(["caller"]);
  // ECMA-262's legacy number and string forms, LegacyOctalIntegerLiteral,
  // NonOctalDecimalIntegerLiteral and LegacyOctalEscapeSequence (with the NonOctalDecimalEscape
  // `\8` and `\9`): a test that uses one and expects it to work is left out as legacy. The tests
  // that expect strict mode code to refuse one, negative tests, still run.
  const legacyLiteralTest = /\/(legacy-octal|legacy-non-octal|non-octal-decimal)[\w-]*\.js$/;

  // jsn does not support eval: the tests of eval itself are skipped by directory, and any other
  // test that calls eval directly, `eval(` not after `.` or a name character, is skipped because
  // the call is a compile error.
  const evalDirectories = ["built-ins/eval", "language/eval-code"];
  const directEvalCall = /(^|[^.\w$])eval\s*\(/m;
  // jsn does not support the Function constructors either, since they compile source text at run
  // time: a test that calls one, `Function(` or `new GeneratorFunction(` not after `.` or a name
  // character, is skipped.
  const functionConstructorCall = /(^|[^.\w$])(Async)?(Generator)?Function\s*(\.\s*(call|apply)\s*)?\(/m;
  // A test can also call a Function constructor as each element of a list it loops over,
  // `for (const ctor of [Function, AsyncFunction]) ctor("...")`.
  const constructorLoop =
    /for\s*\(\s*(?:const|let|var)\s+([\w$]+)\s+of\s+\[[^\]]*\bFunction\b[^\]]*\]\s*\)/g;
  function callsLoopedFunctionConstructor(source) {
    for (const match of source.matchAll(constructorLoop)) {
      const name = match[1].replaceAll("$", "\\$");
      if (new RegExp("(^|[^.\\w$])(new\\s+)?" + name + "\\s*\\(", "m").test(source.slice(match.index + match[0].length))) {
        return true;
      }
    }
    return false;
  }
  // A test can also name a Function constructor itself, as the constructor of a function it
  // writes, `var Generator = function*(){}.constructor;`, and call it, `Generator("...")`.
  const constructorBinding =
    /(?:var|let|const)\s+([\w$]+)\s*=\s*(?:Object\.getPrototypeOf\(\s*)?(?:async\s+)?function\s*\*?\s*\(\s*\)\s*\{\s*\}\s*\)?\s*\.constructor\b/g;
  function callsNamedFunctionConstructor(source) {
    for (const match of source.matchAll(constructorBinding)) {
      const name = match[1].replaceAll("$", "\\$");
      if (new RegExp("(^|[^.\\w$])" + name + "\\s*\\(", "m").test(source.slice(match.index + match[0].length))) {
        return true;
      }
    }
    return false;
  }
  // A module test runs the fixtures it imports, so a fixture that calls a Function constructor
  // makes the test need one too.
  const fixtureImport = /(?:import|from)\s*['"]\.\/([\w.-]*_FIXTURE[\w.-]*)['"]/g;
  function importedFixtures(path, source) {
    const names = [];
    for (const match of source.matchAll(fixtureImport)) {
      names.push(join(path, "..", match[1]));
    }
    return names;
  }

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
  // The shim for a test that never names the global object: the same without $262.global.
  const shimWithoutGlobal = `var print = function (message) { console.log(String(message)); };
  var $262 = {
    detachArrayBuffer: function (buffer) { buffer.transfer(); return null; },
  };
  `;

  //
  // Whether a test may reach the global object through the shim or the wrapper: whether any of
  // its files (its source, its harness files and the fixture files beside it) names globalThis
  // or $262 anywhere, comments included, or the wrapped code reads `this` outside every function
  // of its own, where `this` is the wrapper's, or acorn cannot parse it. A program that names
  // globalThis keeps the whole runtime, every Node.js global module included, which makes each
  // compile several times slower, so a test that cannot reach the global object runs without
  // it: its harness and source run inside a function called with no `this`, which in a test that
  // never reads `this` there changes nothing, and its shim has no $262.global. A `this` inside a
  // function of the test's own, or inside sta.js's Test262Error, is that function's, so it does
  // not count; one in a class body's field or static block counts, to be safe.
  //
  function globalObjectUse(texts, wrapped) {
    if (texts.some(text => /globalThis|\$262/.test(text))) return true;
    let tree;
    try {
      tree = acorn.parse(wrapped, { ecmaVersion: "latest", sourceType: "script" });
    } catch {
      return true;
    }
    // The wrapper is the one function expression of the program's one statement.
    let found = false;
    function visit(node, depth) {
      if (found || node === null || typeof node !== "object") return;
      if (Array.isArray(node)) {
        for (const item of node) visit(item, depth);
        return;
      }
      if (typeof node.type !== "string") return;
      if (node.type === "ThisExpression" && depth <= 1) {
        found = true;
        return;
      }
      const ownThis = node.type === "FunctionExpression" || node.type === "FunctionDeclaration";
      for (const key of Object.keys(node)) {
        if (key === "type" || key === "start" || key === "end") continue;
        visit(node[key], ownThis ? depth + 1 : depth);
      }
    }
    visit(tree, 0);
    return found;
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

  // fnGlobalObject.js finds the global object with `Function("return this;")()`, which throws
  // in jsn (no Function constructor); globalThis is the same object, so the harness uses it
  // instead. resizableArrayBufferUtils.js builds its typed array subclasses from a string with
  // `new Function`; without them its list of constructors holds undefined, so the same classes
  // are written out here.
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
      const slashPath = path.replaceAll("\\", "/");
      if (evalDirectories.some(directory => slashPath.includes("/test/" + directory + "/"))) {
        skipped.push(path + "\tneeds code made at run time: tests eval");
        continue;
      }
      if (directEvalCall.test(source)) {
        skipped.push(path + "\tneeds code made at run time: calls eval directly");
        continue;
      }
      const fixtureCallsConstructor = importedFixtures(path, source).some(fixture => {
        try {
          return functionConstructorCall.test(readFileSync(fixture, "utf8"));
        } catch {
          return false;
        }
      });
      if (functionConstructorCall.test(source) || callsNamedFunctionConstructor(source) ||
        callsLoopedFunctionConstructor(source) || fixtureCallsConstructor) {
        skipped.push(path + "\tneeds code made at run time: calls a Function constructor");
        continue;
      }
      const legacy = features.filter(feature => legacyFeatures.has(feature));
      if (legacy.length > 0) {
        skipped.push(path + "\tleft out because it is legacy: " + legacy.join(", "));
        continue;
      }
      if (legacyLiteralTest.test(slashPath) && !negative) {
        skipped.push(path + "\tleft out because it is legacy: a legacy octal literal or escape");
        continue;
      }
      const host = features.filter(feature => hostFeatures.has(feature));
      if (host.length > 0) {
        skipped.push(path + "\tneeds a host hook a compiled program cannot provide: " +
          host.join(", "));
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
      // The harness's getWellKnownIntrinsicObject finds each intrinsic with
      // `new Function("return " + source)()`, so a test that calls it needs a Function
      // constructor.
      if (includes.includes("wellKnownIntrinsicObjects.js") &&
        /(^|[^.\w$])getWellKnownIntrinsicObject\s*\(/m.test(source)) {
        skipped.push(path + "\tneeds code made at run time: calls a Function constructor through " +
          "the harness's getWellKnownIntrinsicObject");
        continue;
      }
      const hook = missingHooks.find(name =>
        [source, ...parts].some(text => text.includes("$262." + name)));
      if (hook !== undefined) {
        skipped.push(path + "\tneeds a host hook a compiled program cannot provide: $262." +
          hook.replace("(", ""));
        continue;
      }
      //
      // How the test runs. A test flagged `module` runs as it is, as a module. A test flagged
      // `raw` runs as it is, with no harness, as a CommonJS file, which is non-strict code as a
      // script is. A test flagged `noStrict` runs as a CommonJS file too, so in non-strict mode,
      // and any other script test runs as a module, so in strict mode. A script test's top-level `this` is the
      // global object, where a module's is undefined and a CommonJS file's is its exports, so its
      // harness and source run inside a function called with globalThis as `this`. A test that
      // must fail to parse runs unwrapped, so its source stays at the top level.
      //
      const raw = flags.includes("raw");
      const nonStrict = raw || flags.includes("noStrict");
      const kind = flags.includes("module") ? "module" : (nonStrict ? "cjs" : "script");
      const fixtures = readdirSync(dirname(path)).filter(name => name.includes("_FIXTURE"))
        .map(name => readFileSync(join(dirname(path), name), "utf8"));
      const body = parts.join("\n") + "\n" + source;
      let module;
      if (raw) {
        module = source;
      } else if (kind !== "module" && phase !== "parse") {
        const wrapped = "(function () {\n" + body + "\n})";
        if (globalObjectUse([source, ...parts, ...fixtures], wrapped)) {
          module = shim + wrapped + ".call(globalThis);\n";
        } else {
          module = shimWithoutGlobal + wrapped + "();\n";
        }
      } else if (globalObjectUse([source, ...parts, ...fixtures], "")) {
        module = shim + body;
      } else {
        module = shimWithoutGlobal + body;
      }
      const name = createHash("sha1").update(path).digest("hex");
      writeFileSync(join(modulesDirectory, name + (kind === "cjs" ? ".cjs" : ".js")), module);
      let expectation = async ? "async" : "pass";
      if (phase !== "") {
        expectation = phase + ":" + errorType;
      }
      jobs.push(path + "\t" + expectation + "\t" + kind + "\t" + name);
    }
  }

  writeFileSync(jobsFile, jobs.join("\n") + (jobs.length > 0 ? "\n" : ""));
  writeFileSync(skippedFile, skipped.join("\n") + (skipped.length > 0 ? "\n" : ""));
EOF

  #
  # CONFORMANCE_SHARD=<i>/<n> keeps every n-th test from the i-th on, so n runs, one for each
  # share and each on its own machine, run every test once between them. `--merge` then writes
  # the checklist from their result directories.
  #
  if [ -n "${CONFORMANCE_SHARD:-}" ]; then
    shard_index=${CONFORMANCE_SHARD%/*}
    shard_count=${CONFORMANCE_SHARD#*/}
    if ! [[ "$shard_index" =~ ^[0-9]+$ && "$shard_count" =~ ^[0-9]+$ ]] ||
      [ "$shard_index" -lt 1 ] || [ "$shard_index" -gt "$shard_count" ]; then
      echo "FAIL: CONFORMANCE_SHARD must be <i>/<n> with 1 <= i <= n, not $CONFORMANCE_SHARD." >&2
      exit 1
    fi
    awk -v share="$shard_index" -v shares="$shard_count" 'NR % shares == share % shares' \
      "$jobs_file" > "$jobs_file.share"
    mv "$jobs_file.share" "$jobs_file"
    echo "Kept share $shard_index of $shard_count of the tests."
    # The merge checks from these that it has every share once.
    echo "$shard_index/$shard_count" > "$result_directory/share.txt"
  fi

  #
  # Classifies one run of a test against its expectation and prints `PASS`, or `FAIL` and the
  # reason, separated by a tab. jsn compiles the test and then runs the program; node runs the test
  # file, so its load is its compile, and a parse error shows as a failed run.
  #
  #   $1  the expectation: pass, async, parse:<error>, runtime:<error> or resolution:<error>
  #   $2  the compile's exit code, 0 for node
  #   $3  the run's exit code
  #   $4  the file that holds the run's standard output
  #   $5  the file that holds the run's error output
  #   $6  the first line of the error output, for a reason
  #   $7  jsn or node, which ran it
  #
  classify_run() {
    local expectation=$1 compile_code=$2 run_code=$3 stdout=$4 stderr=$5 message=$6 runner=$7
    local error_type=${expectation#*:}
    case "$expectation" in
      pass | async)
        if [ "$compile_code" -ne 0 ]; then
          printf 'FAIL\tcompile exit code %s: %s\n' "$compile_code" "$message"
        elif [ "$run_code" -eq 124 ]; then
          printf 'FAIL\ttimed out after %s s\n' "$test_timeout"
        elif [ "$run_code" -ne 0 ]; then
          printf 'FAIL\texit code %s: %s\n' "$run_code" "$message"
        elif [ "$expectation" = "async" ] &&
          ! grep -aq '^Test262:AsyncTestComplete$' "$stdout"; then
          printf 'FAIL\tno Test262:AsyncTestComplete: %s\n' \
            "$(grep -a -m 1 'Test262:' "$stdout" | tr '\t' ' ' | cut -c 1-300)"
        else
          printf 'PASS\n'
        fi
        ;;
      parse:*)
        # The test must be rejected before any of it runs: by jsn's compiler, or by node when it
        # loads the file, with the error named.
        if [ "$runner" = "jsn" ]; then
          if [ "$compile_code" -ne 0 ] && [ "$compile_code" -ne 124 ]; then
            printf 'PASS\n'
          elif [ "$compile_code" -eq 124 ]; then
            printf 'FAIL\tcompile timed out after %s s\n' "$test_timeout"
          else
            printf 'FAIL\tcompiled, expected a %s when compiled\n' "$error_type"
          fi
        elif [ "$run_code" -ne 0 ] && [ "$run_code" -ne 124 ] && [ ! -s "$stdout" ] &&
          grep -aqw "$error_type" "$stderr"; then
          printf 'PASS\n'
        else
          printf 'FAIL\tloaded, expected a %s when loaded\n' "$error_type"
        fi
        ;;
      runtime:* | resolution:*)
        if [ "${expectation%%:*}" = "resolution" ] && [ "$compile_code" -ne 0 ] &&
          [ "$compile_code" -ne 124 ]; then
          printf 'PASS\n'
        elif [ "$compile_code" -ne 0 ]; then
          printf 'FAIL\tcompile exit code %s: %s\n' "$compile_code" "$message"
        elif [ "$run_code" -eq 0 ]; then
          printf 'FAIL\tran without error, expected %s\n' "$error_type"
        elif [ "$run_code" -eq 124 ]; then
          printf 'FAIL\ttimed out after %s s\n' "$test_timeout"
        elif grep -aqw "$error_type" "$stderr"; then
          printf 'PASS\n'
        else
          printf 'FAIL\texpected %s: %s\n' "$error_type" "$message"
        fi
        ;;
    esac
  }

  #
  # Makes a working folder for one run of a test, made into the working directory, and sets
  # `entry` to the entry file's path: a copy of a module test's folder, so the files it imports
  # are beside it, or the test's file and the fixture files beside it. The folder gets a
  # package.json with "type": "module", so node runs a `.js` file as a module as jsn does, and a
  # `.cjs` file as CommonJS. jsn and node run in the same folder, one after the other. Like the
  # rest of a test's run, it starts as few processes as it can, since starting one takes far
  # longer on Windows, where each of eight shares of the tests ran past its target time while a
  # test started about forty.
  #
  #   $1  the folder
  #   $2  the test's path
  #   $3  the test's kind: module, script or cjs
  #   $4  the module file written for the test
  #
  make_work() {
    local work=$1 path=$2 kind=$3 module=$4
    if [ -e "$work" ]; then
      rm -rf "$work"
    fi
    mkdir -p "$work"
    case "$kind" in
      module)
        cp -r "${path%/*}/." "$work/"
        entry="$work/${path##*/}"
        ;;
      cjs) entry="$work/test.cjs" ;;
      *) entry="$work/test.js" ;;
    esac
    # A script test may import the fixture files beside it with import(), so they are copied too.
    if [ "$kind" != "module" ]; then
      local fixtures=("${path%/*}"/*_FIXTURE*)
      if [ -e "${fixtures[0]}" ]; then
        cp "${fixtures[@]}" "$work/"
      fi
    fi
    cp "$module" "$entry"
    printf '{ "type": "module" }\n' > "$work/package.json"
    # Last, since the test's path may be relative to the folder the check started in, as
    # TEST262_DIRECTORY=tmp/test262-source makes it in CI.
    cd "$work"
  }

  #
  # Sets `line` to the first line of the file named by the first argument, without its NUL bytes,
  # its tabs turned to spaces and cut to 300 characters, or to nothing for an empty file, with no
  # process started.
  #
  first_line() {
    line=""
    IFS= read -r line < "$1" 2> /dev/null || true
    line=${line//$'\t'/ }
    line=${line:0:300}
  }

  #
  # Runs one job and prints jsn's result, node's result, the path and, for a failure, jsn's reason,
  # then node's, separated by tabs. Each result is `PASS` or `FAIL`. Each side's result is cached
  # under the hash of the module, the files beside a module test and, for jsn, the compiler, which
  # holds the runtime images, or, for node, node's version, and a cached result is used without
  # running again.
  #
  #   $1  the job's line from jobs.tsv
  #
  check_one_test() {
    local path expectation kind name
    IFS=$'\t' read -r path expectation kind name <<< "$1"
    local module="$modules_directory/$name.js"
    if [ "$kind" = "cjs" ]; then
      module="$modules_directory/$name.cjs"
    fi
    local source_hash
    if [ "$kind" = "module" ]; then
      source_hash=$( (cat "$module"; find "$(dirname "$path")" -type f -print0 | sort -z |
        xargs -0 cat; printf '%s %s' "$kind" "$expectation") | sha1sum)
    else
      # The fixtures beside the test, found with the shell's own glob in sorted order, so a test
      # with none, as nearly all are, starts no process to look.
      local fixtures=("${path%/*}"/*_FIXTURE*)
      if [ -e "${fixtures[0]}" ]; then
        source_hash=$( (cat "$module" "${fixtures[@]}"; printf '%s %s' "$kind" "$expectation") |
          sha1sum)
      else
        source_hash=$( (cat "$module"; printf '%s %s' "$kind" "$expectation") | sha1sum)
      fi
    fi
    source_hash=${source_hash%% *}
    # Each side's result is kept under the test's hash and the compiler's, or node's version, as
    # they stand, which needs no further hashing.
    local jsn_cached="$cache_directory/$source_hash-$compiler_hash"
    local node_cached="$cache_directory/node-$source_hash-$node_version"
    local work="$work_directory/$name"
    local entry="" line message
    # The times of each part of the run, for the summary of where the time went; bash's own
    # clock, so reading it starts no process.
    local started=${EPOCHREALTIME:-0} compile_start=0 compile_end=0 run_end=0 node_start=0 \
      node_end=0
    if [ ! -f "$jsn_cached" ]; then
      make_work "$work" "$path" "$kind" "$module"
      local compile_code=0 run_code=0
      : > "$work/stdout"
      : > "$work/stderr"
      compile_start=${EPOCHREALTIME:-0}
      timeout "$test_timeout" "$compiler" "$entry" "$work/program" > "$work/compile.out" 2>&1 ||
        compile_code=$?
      compile_end=${EPOCHREALTIME:-0}
      if [ "$compile_code" -eq 0 ]; then
        timeout "$test_timeout" "$work/program" > "$work/stdout" 2> "$work/stderr" < /dev/null ||
          run_code=$?
      fi
      run_end=${EPOCHREALTIME:-0}
      # The compile's first line, or the run's when the compile printed nothing.
      if [ -s "$work/compile.out" ]; then
        first_line "$work/compile.out"
      else
        first_line "$work/stderr"
      fi
      message=$line
      classify_run "$expectation" "$compile_code" "$run_code" "$work/stdout" "$work/stderr" \
        "$message" jsn > "$jsn_cached.tmp"
      mv "$jsn_cached.tmp" "$jsn_cached"
    fi
    if [ ! -f "$node_cached" ]; then
      if [ -z "$entry" ]; then
        make_work "$work" "$path" "$kind" "$module"
      fi
      local node_code=0
      node_start=${EPOCHREALTIME:-0}
      timeout "$test_timeout" node "$entry" > "$work/stdout" 2> "$work/stderr" < /dev/null ||
        node_code=$?
      node_end=${EPOCHREALTIME:-0}
      # The first line of node's error output that names an error or Test262.
      message=""
      while IFS= read -r line; do
        if [[ $line =~ ^[A-Za-z]*Error|^Test262 ]]; then
          line=${line//$'\t'/ }
          message=${line:0:300}
          break
        fi
      done < "$work/stderr" 2> /dev/null
      classify_run "$expectation" 0 "$node_code" "$work/stdout" "$work/stderr" "$message" node \
        > "$node_cached.tmp"
      mv "$node_cached.tmp" "$node_cached"
    fi
    if [ -n "$entry" ]; then
      cd "$work_directory"
      rm -rf "$work"
      # One short line, appended in one write, so lines from tests running at once never mix.
      printf '%s %s %s %s %s %s %s\n' "$started" "$compile_start" "$compile_end" "$run_end" \
        "$node_start" "$node_end" "${EPOCHREALTIME:-0}" >> "$timings_file"
    fi
    local jsn_outcome jsn_reason node_outcome node_reason
    IFS=$'\t' read -r jsn_outcome jsn_reason < "$jsn_cached"
    IFS=$'\t' read -r node_outcome node_reason < "$node_cached"
    printf '%s\t%s\t%s\t%s\t%s\n' "$jsn_outcome" "$node_outcome" "$path" "$jsn_reason" \
      "$node_reason"
  }
  # The compiler carries the runtime images the compiled programs link, so its own hash covers a
  # rebuilt runtime too.
  compiler_hash=$(sha1sum "$compiler" | cut -d ' ' -f 1)
  node_version=$(node --version)
  # Only this compiler's results and this node's are read, so the results of every other are
  # removed: each compiler left about 46,000 files, and over a day of commits they filled the
  # disk during a run. A file left empty or unfinished by a run that stopped, or by a full disk,
  # is removed too, so its test runs again.
  find "$cache_directory" -maxdepth 1 -type f \( -empty -o -name '*.tmp' -o \
    \( ! -name "*-$compiler_hash" ! -name "node-*-$node_version" \) \) -delete
  export -f check_one_test classify_run make_work first_line
  timings_file="$result_directory/timings.txt"
  : > "$timings_file"
  export compiler compiler_hash node_version modules_directory cache_directory work_directory \
    timings_file \
    test_timeout

  job_count=$(wc -l < "$jobs_file")
  parallel_count=${PARALLEL_COUNT:-$(getconf _NPROCESSORS_ONLN)}
  echo "Compiling and running $job_count tests with jsn and with node $node_version," \
    "$parallel_count at a time..."
  #
  # Prints where the time of the tests that have run went, summed over them, so a slow machine
  # shows which part is slow: compiling with jsn, running the programs, node, and the script
  # itself. A bash older than 5 has no clock to read and prints nothing.
  #
  print_time_split() {
    awk '$1 > 0 {
        runs++
        if ($2 > 0) { compile += $3 - $2; program += $4 - $3 }
        if ($5 > 0) node += $6 - $5
        script += ($7 - $1) - ($2 > 0 ? $4 - $2 : 0) - ($5 > 0 ? $6 - $5 : 0)
      }
      END {
        if (runs > 0)
          printf "Of the %d tests that ran, summed: %.0f s compiling with jsn, %.0f s running the" \
            " programs, %.0f s in node and %.0f s in the script itself.\n",
            runs, compile, program, node, script
      }' "$timings_file"
  }
  start_seconds=$(date +%s)
  # Prints how many tests have run each minute, so a run that a time limit cuts off shows how
  # far it got and how fast it went.
  (
    while sleep 60; do
      echo "$(wc -l < "$runs_file" | tr -d ' ') of $job_count tests run after" \
        "$(( $(date +%s) - start_seconds )) s."
      # Every ten minutes, where their time went so far, so a run cut off still shows it.
      if (( ($(date +%s) - start_seconds) % 600 < 60 )); then
        print_time_split
      fi
    done
  ) &
  progress_pid=$!
  trap 'kill "$progress_pid" 2> /dev/null || true' EXIT
  tr '\n' '\0' < "$jobs_file" |
    xargs -0 -n 1 -P "$parallel_count" bash -c 'check_one_test "$1"' _ > "$runs_file"
  kill "$progress_pid" 2> /dev/null || true
  wait "$progress_pid" 2> /dev/null || true
  elapsed_seconds=$(( $(date +%s) - start_seconds ))
  rm -rf "$work_directory"
  # TEST262_KEEP_MODULES=1 keeps the modules, so a failing test can be run again, or run with node.
  if [ "${TEST262_KEEP_MODULES:-0}" != "1" ]; then
    rm -rf "$modules_directory"
  fi

  #
  # A test that jsn fails with an EvalError, and whose source names eval or a Function
  # constructor, reached eval or a Function constructor in a way the listing cannot see, such as
  # `(0, eval)(...)` or `Reflect.construct(Function, ...)`. jsn bans code made at run time and gives
  # an EvalError there, as it must, so the test is left out with the other tests of code made at
  # run time. A test that jsn fails with its EvalError for a module it did not compile, which a
  # computed import() names, needs the module compiled while the program runs, so it is left out
  # too.
  #
  awk -F '\t' -v skipped="$skipped_file" '
      $1 == "FAIL" && $4 ~ /EvalError: jsn cannot load a module at run time that it did not compile/ {
        print $3 "\tneeds code made at run time: imports a module jsn did not compile" >> skipped
        next
      }
      $1 == "FAIL" && $4 ~ /EvalError/ {
        path = $3
        source = ""
        while ((getline line < path) > 0) {
          source = source line "\n"
        }
        close(path)
        if (source ~ /eval|Function/) {
          print path "\tneeds code made at run time: reaches eval or a Function constructor" \
            >> skipped
          next
        }
      }
      { print }
    ' "$runs_file" > "$runs_file.kept"
  mv "$runs_file.kept" "$runs_file"
fi

#
# results.tsv has the compatibility checks' columns, so write-compat-completion.sh counts it as
# it counts the other checklists: a number for the folder and one for the test, jsn's result,
# node's (`REF` when node passes, `FAIL` when it fails the test itself), the folder under test/,
# such as built-ins/Array, the test's path under test/, then jsn's reason for a failure.
#
awk -F '\t' '{
    relative = substr($3, index($3, "/test/") + 6)
    split(relative, parts, "/")
    print parts[1] "/" parts[2] "\t" relative "\t" $1 "\t" ($2 == "PASS" ? "REF" : "FAIL") "\t" \
      $4 "\t" $5
  }' "$runs_file" | LC_ALL=C sort -t $'\t' -k 2,2 | awk -F '\t' '{
    if ($1 != directory) {
      directory = $1
      directory_number++
      test_number = 0
    }
    test_number++
    print directory_number "\t" test_number "\t" $3 "\t" $4 "\t" $1 "\t" $2 "\t" $5
  }' > "$results_file"

#
# The counts of each folder: jsn's passes and failures among the tests node passes, the tests
# node fails, and the tests left out.
#
echo
printf '%-48s %8s %8s %8s %8s\n' "Directory" "Passed" "Failed" "Node"" fails" "Skipped"
{
  awk -F '\t' '{ print $5 "\t" ($4 == "FAIL" ? "NODE" : $3) }' "$results_file"
  awk -F '\t' '{
      relative = substr($1, index($1, "/test/") + 6)
      split(relative, parts, "/")
      print parts[1] "/" parts[2] "\tSKIP"
    }' "$skipped_file"
} | awk -F '\t' '{
    count[$1 "\t" $2]++
    seen[$1] = 1
  }
  END {
    for (directory in seen) {
      printf "%-48s %8d %8d %8d %8d\n", directory, count[directory "\tPASS"],
        count[directory "\tFAIL"], count[directory "\tNODE"], count[directory "\tSKIP"]
    }
  }' | sort > "$result_directory/directories.txt"
cat "$result_directory/directories.txt"
counted=$(awk -F '\t' '$4 != "FAIL"' "$results_file" | wc -l | tr -d ' ')
passed=$(awk -F '\t' '$3 == "PASS" && $4 != "FAIL"' "$results_file" | wc -l | tr -d ' ')
failed=$((counted - passed))
node_failed=$(awk -F '\t' '$4 == "FAIL"' "$results_file" | wc -l | tr -d ' ')
node_failed_passed=$(awk -F '\t' '$4 == "FAIL" && $3 == "PASS"' "$results_file" | wc -l |
  tr -d ' ')
skipped=$(wc -l < "$skipped_file" | tr -d ' ')
printf '%-48s %8d %8d %8d %8d\n' "Total" "$passed" "$failed" "$node_failed" "$skipped"
if [ "$merge" -eq 0 ]; then
  echo "Ran $job_count tests in $elapsed_seconds s."
  print_time_split
fi

awk -F '\t' '$3 == "FAIL" && $4 != "FAIL" {
    directory = $6
    sub(/\/[^\/]*$/, "", directory)
    print directory "\t" $6 "\t" $7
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

#
# The checklist: a heading, the counts, what is run and what is left out, then a table of the
# folders, closed, with jsn's passes among the counted tests of each. It lists folders rather
# than tests, since the tests number tens of thousands, more than a run summary holds.
#
percent=0
if [ "$counted" -gt 0 ]; then
  percent=$((passed * 100 / counted))
fi
exclusions=$(awk -F '\t' '{
    reason = $2
    sub(/: .*/, "", reason)
    count[reason]++
  }
  END {
    for (reason in count) {
      printf "%d tests %s; ", count[reason], reason
    }
  }' "$skipped_file" | sed 's/; $//')
{
  echo "### JavaScript conformance"
  echo
  echo "jsn passes **$passed of $counted** checks ($percent%)."
  if [ "$node_failed" -gt 0 ]; then
    echo "Node v26 fails $node_failed more tests itself, so they are listed but not counted." \
      "jsn passes $node_failed_passed of them."
  fi
  echo
  echo "The checks are the tests of the JavaScript language standard, ECMA-262, from" \
    "[Test262](https://github.com/tc39/test262), its official test suite: every test under" \
    "test/language and test/built-ins, at commit" \
    "$(cat "$commit_file")." \
    "jsn compiles and runs each test with the Test262 harness, and node v26 runs the same file" \
    "as the reference. A test that must fail to parse passes only when jsn's compiler rejects it." \
    "Left out: $exclusions, as [compatibility.md](docs/compatibility.md) explains."
  echo
  echo "<details>"
  echo "<summary>Folders: $passed of $counted pass</summary>"
  echo
  echo "| Folder | Passed | Node fails | Left out |"
  echo "| --- | --- | --- | --- |"
  awk '$1 != "Total" {
      counted = $2 + $3
      mark = (counted == 0) ? "⚪" : ($3 == 0 ? "✅" : ($2 > 0 ? "🟡" : "❌"))
      printf "| %s %s | %d of %d | %d | %d |\n", mark, $1, $2, counted, $4, $5
    }' "$result_directory/directories.txt"
  echo
  echo "</details>"
  echo
} > "$results_file.md"
# A share writes no checklist to the run summary, since the merge writes the one for every test.
if [ -n "${GITHUB_STEP_SUMMARY:-}" ] && [ -z "${CONFORMANCE_SHARD:-}" ]; then
  cat "$results_file.md" >> "$GITHUB_STEP_SUMMARY"
fi
echo
echo "Failures: $failures_file"
echo "Skipped: $skipped_file"
echo "Results: $results_file"
echo "Checklist: $results_file.md"
echo "jsn passes $passed of $counted checks ($percent%)."
if [ "$merge" -eq 0 ]; then
  baseline_partial=""
  if [ -n "${CONFORMANCE_SHARD:-}" ]; then
    baseline_partial="it ran one share of the tests"
  elif [ "${#directories[@]}" -ne 2 ] || [ "${directories[0]}" != language ] || [ "${directories[1]}" != built-ins ]; then
    baseline_partial="it ran only the tests under ${directories[*]}"
  elif [ -n "${TEST262_DIRECTORY:-}" ] || [ -n "${TEST262_TIMEOUT:-}" ]; then
    baseline_partial="it ran another clone of Test262 or another time limit"
  fi
  record_baseline conformance "$compiler" "$baseline_partial"
fi
