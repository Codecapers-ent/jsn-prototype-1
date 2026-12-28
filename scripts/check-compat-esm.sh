#!/usr/bin/env bash
#
# Checks how much of ECMAScript, ES5 to ES2025 run as ES modules, jsn gives, and writes the result
# as a collapsible checklist. The checks come from two places:
#
# - The ECMAScript compatibility table (https://github.com/compat-table/compat-table), at the
#   commit COMPAT_TABLE_COMMIT names: every test of its ES5, ES6 (ES2015) and ES2016+ pages, with
#   its categories, up to the 2025 features. It is cloned into the result directory, and its data
#   files are read with acorn, never run. Each test becomes one program that prints PASS when the
#   test returns true or calls asyncTestPassed, and passes when it also ends with exit code 0 or
#   node's exit code. Node v26 runs it too, so the checklist marks
#   the tests node fails itself, such as those that need non-strict mode, which no module has. Tests
#   that run source text, with eval or a Function constructor, are left out: jsn bans both.
# - The ES module checks in compat/esm, one folder per check, whose main.js node runs as the
#   reference. jsn passes one when its executable prints the same output and exit code.
#
# A failed check never fails the script: it ends with code 0 once the checklist is written, and
# with code 1 only when the check cannot run. compat-lib.sh holds the steps it shares with
# check-compat-node.sh, check-compat-stdlib.sh and check-compat-typescript.sh.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target compat-esm "$0" "$@"
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"
baseline_partial=""
if [ -n "${COMPAT_TABLE_COMMIT:-}" ]; then
  baseline_partial="it checked another commit of compat-table than the one it pins"
fi

if [ "$#" -ne 2 ]; then
  echo "Usage: scripts/check-compat-esm.sh <compiler> <result-directory>" >&2
  echo "Checks <compiler> against the ECMAScript compatibility table and the ES module checks" >&2
  echo "in compat/esm, and writes the checklist and the results to <result-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
source "$repository_root/scripts/compat-lib.sh"
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
result_directory=$(cd "$2" && pwd)

#
# The commit of the compatibility table the checks come from. A newer commit can add or change
# tests, so it is pinned and moved on by hand.
#
compat_table_commit=${COMPAT_TABLE_COMMIT:-0ad4479cc670fd98937044dc9273282d9ae94cfb}
compat_table_directory="$result_directory/compat-table"
acorn_directory="$repository_root/tmp/node-tools"

compat_require_tools || exit 1
if ! command -v git > /dev/null; then
  echo "FAIL: The check fetches the compatibility table with git, and git is not on the PATH." >&2
  exit 1
fi
if [ ! -x "$compiler" ]; then
  echo "FAIL: The compiler $compiler does not exist. Build it with zig build." >&2
  exit 1
fi
if [ ! -d "$acorn_directory/node_modules/acorn" ]; then
  bash "$repository_root/scripts/install-acorn.sh" "$acorn_directory" > /dev/null
fi

#
# Fetches the compatibility table at the pinned commit, unless the result directory has it from
# an earlier run.
#
if [ "$(git -C "$compat_table_directory" rev-parse HEAD 2> /dev/null)" != \
  "$compat_table_commit" ]; then
  echo "Fetching the compatibility table at $compat_table_commit..."
  rm -rf "$compat_table_directory"
  git init --quiet "$compat_table_directory"
  git -C "$compat_table_directory" fetch --quiet --depth 1 \
    https://github.com/compat-table/compat-table "$compat_table_commit"
  git -C "$compat_table_directory" checkout --quiet FETCH_HEAD
fi

programs_directory="$result_directory/programs"
jobs_file="$result_directory/jobs.tsv"
results_file="$result_directory/results.tsv"
rm -rf "$programs_directory"
mkdir -p "$programs_directory"
printf '{\n  "type": "module"\n}\n' > "$programs_directory/package.json"

#
# Reads the tests of the ES5, ES6 and ES2016+ data files with acorn, without running the files,
# and writes one program for each test and one `marker` job for each to the jobs file. A test's
# code is the comment inside its exec function, or the function's body when it has no comment.
# Two ES6 features build their subtests with code: the %TypedArray% methods and the Math methods,
# whose subtests are made here the same way.
#
echo "Listing the tests of the compatibility table..."
removed_file="$result_directory/removed.tsv"
node --input-type=module - "$acorn_directory/node_modules/acorn/dist/acorn.mjs" \
  "$compat_table_directory" "$programs_directory" "$jobs_file" "$removed_file" <<'EOF'
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

const [acornPath, tableDirectory, programsDirectory, jobsFile, removedFile] = process.argv.slice(2);
const acorn = await import(pathToFileURL(acornPath).href);

// The data files, with the label of each and how its categories become checklist categories.
// ES2016+ names its categories by year, such as "2017 annex b"; only years up to 2025 are kept.
// The checklist lists the categories in the order the table's pages show them: the ES6 ones in
// the order of its own list, and the ES2016+ ones by year, features, then misc, then annex b.
const es6Categories = ["optimisation", "syntax", "bindings", "functions", "built-ins",
  "built-in extensions", "subclassing", "misc", "annex b"];
const files = [
  { file: "data-es5.js", category: test => "ES5", order: test => 0 },
  {
    file: "data-es6.js",
    category: test => "ES2015 " + test.category,
    order: test => 1 + es6Categories.indexOf(test.category),
  },
  {
    file: "data-es2016plus.js",
    category: test => {
      const match = /^(\d{4}) (.*)$/.exec(test.category ?? "");
      return match && Number(match[1]) <= 2025 ? "ES" + match[1] + " " + match[2] : null;
    },
    order: test => {
      const [year, kind] = test.category.split(/ (.*)/);
      return 100 + Number(year) * 10 + ["features", "misc", "annex b"].indexOf(kind);
    },
  },
];

// The helper some tests call, from the table's test-utils/testHelpers.js, and the names the
// table's own harness gives every test: `global` and `asyncTestPassed`.
const prelude = `var global = globalThis;
function __createIterableObject(arr, methods) {
  methods = methods || {};
  if (typeof Symbol !== "function" || !Symbol.iterator) {
    return {};
  }
  arr.length++;
  var iterator = {
    next: function () {
      return { value: arr.shift(), done: arr.length <= 0 };
    },
    "return": methods["return"],
    "throw": methods["throw"]
  };
  var iterable = {};
  iterable[Symbol.iterator] = function () { return iterator; };
  return iterable;
}
global.__createIterableObject = __createIterableObject;
var __compatPassed = false;
function asyncTestPassed() {
  if (!__compatPassed) {
    __compatPassed = true;
    console.log("PASS");
  }
}
`;

const typedArrays = ["Int8Array", "Uint8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array",
  "Int32Array", "Uint32Array", "Float32Array", "Float64Array"];

function key(property) {
  return property.key && (property.key.name ?? property.key.value);
}
function property(object, name) {
  return object.properties.find(item => key(item) === name)?.value;
}
function text(node) {
  if (node?.type === "Literal") {
    return String(node.value);
  }
  if (node?.type === "TemplateLiteral") {
    return node.quasis.map(quasi => quasi.value.cooked).join("");
  }
  return undefined;
}
function oneLine(value) {
  return value.replace(/[\t\r\n]+/g, " ").trim();
}

// Whether a test's code runs source text: it calls eval, calls or constructs Function with
// arguments, constructs a subclass of Function, calls the constructor of a function expression
// (AsyncFunction, GeneratorFunction or AsyncGeneratorFunction) with arguments, or gives Function
// to Reflect.construct. jsn bans eval and these constructors (docs/scope.md), so such tests are
// left out. Function() with no arguments runs no source text and stays in.
function runsSourceText(code) {
  let tree;
  try {
    tree = acorn.parse("function __compatTest() {\n" + code + "\n}", { ecmaVersion: "latest" });
  } catch {
    return false;
  }
  const isName = (node, name) => node?.type === "Identifier" && node.name === name;
  const runs = node => {
    if (node.type === "CallExpression" || node.type === "NewExpression") {
      const callee = node.callee;
      if (isName(callee, "eval") || (isName(callee, "Function") && node.arguments.length > 0)) {
        return true;
      }
      if (callee.type === "MemberExpression" && !callee.computed && node.arguments.length > 0 &&
        callee.property.name === "constructor" && /Function/.test(callee.object.type)) {
        return true;
      }
      if (callee.type === "MemberExpression" && isName(callee.object, "Reflect") &&
        callee.property.name === "construct" && isName(node.arguments[0], "Function")) {
        return true;
      }
    }
    return (node.type === "ClassDeclaration" || node.type === "ClassExpression") &&
      isName(node.superClass, "Function");
  };
  const visit = node => runs(node) || Object.values(node).some(value =>
    Array.isArray(value) ? value.some(item => typeof item?.type === "string" && visit(item)) :
      typeof value?.type === "string" && visit(value));
  return visit(tree);
}

const jobs = [];
let count = 0;
let order = 0;
let leftOut = 0;
function addTest(category, name, code) {
  if (runsSourceText(code)) {
    leftOut++;
    return;
  }
  count++;
  const file = join(programsDirectory, String(count).padStart(5, "0") + ".js");
  writeFileSync(file, prelude + "function __compatTest() {\n" + code +
    "\n}\nvar __compatResult;\ntry {\n  __compatResult = __compatTest();\n} catch (error) {\n" +
    "  console.log(\"THREW \" + error);\n}\nif (__compatResult === true) {\n" +
    "  asyncTestPassed();\n}\n");
  jobs.push({ order, line: ["marker", category, oneLine(name), file].join("\t") });
}

for (const { file, category, order: orderOf } of files) {
  const source = readFileSync(join(tableDirectory, file), "utf8");
  const comments = [];
  const ast = acorn.parse(source, { ecmaVersion: "latest", onComment: comments });
  const code = exec => {
    const comment = comments.find(item => item.type === "Block" && item.start >= exec.body.start &&
      item.end <= exec.body.end);
    return comment ? comment.value : source.slice(exec.body.start + 1, exec.body.end - 1);
  };
  // The first `exports.tests = [...]`; a later assignment only sorts the list.
  const list = ast.body.find(statement => statement.type === "ExpressionStatement" &&
    statement.expression.type === "AssignmentExpression" &&
    source.slice(statement.expression.left.start, statement.expression.left.end) ===
      "exports.tests" && statement.expression.right.type === "ArrayExpression").expression.right;
  for (const node of list.elements) {
    const test = { name: text(property(node, "name")), category: text(property(node, "category")) };
    const label = category(test);
    if (label === null) {
      continue;
    }
    order = orderOf(test);
    const subtests = property(node, "subtests");
    if (!subtests) {
      addTest(label, test.name, code(property(node, "exec")));
    } else if (subtests.type === "ArrayExpression") {
      for (const subtest of subtests.elements) {
        addTest(label, test.name + " › " + text(property(subtest, "name")),
          code(property(subtest, "exec")));
      }
    } else if (test.name === "typed arrays") {
      // [subtests].concat([methods].map(...)): each method becomes a check that every typed
      // array has it.
      for (const subtest of subtests.callee.object.elements) {
        addTest(label, test.name + " › " + text(property(subtest, "name")),
          code(property(subtest, "exec")));
      }
      for (const method of subtests.arguments[0].callee.object.elements) {
        const name = text(property(method, "name"));
        addTest(label, test.name + " › %TypedArray%" + name, "return " +
          typedArrays.map(array => "typeof " + array + name + " === \"function\"").join(" && ") +
          ";");
      }
    } else if (test.name === "Math methods") {
      // (function () { var methods = {...}; return Object.keys(methods).map(...).concat(...) })():
      // each key of `methods` becomes a check that Math has it, then the concatenated subtests.
      const body = subtests.callee.body.body;
      const methods = body.find(statement => statement.type === "VariableDeclaration" &&
        statement.declarations[0].id.name === "methods").declarations[0].init;
      for (const method of methods.properties) {
        addTest(label, test.name + " › Math." + key(method),
          "return typeof Math." + key(method) + " === \"function\";");
      }
      const returned = body.find(statement => statement.type === "ReturnStatement").argument;
      for (const subtest of returned.arguments) {
        addTest(label, test.name + " › " + text(property(subtest, "name")),
          code(property(subtest, "exec")));
      }
    } else {
      throw new Error("The subtests of " + test.name + " in " + file + " are built in a way " +
        "this check does not know.");
    }
  }
}
jobs.sort((first, second) => first.order - second.order);
writeFileSync(jobsFile, jobs.map(job => job.line).join("\n") + "\n");
writeFileSync(removedFile, "`eval` and the `Function`, `AsyncFunction` and `GeneratorFunction`" +
  " constructors\t" + leftOut + "\n");
console.log("Listed " + count + " tests, leaving out " + leftOut + " that run source text.");
EOF

#
# Adds one `compare` job for each ES module check in compat/esm, named by the first line of its
# main.js, a `// ` comment.
#
for entry in "$repository_root"/compat/esm/*/main.js; do
  name=$(head -n 1 "$entry" | sed 's|^// *||')
  printf 'compare\tES modules\t%s\t%s\n' "$name" "$entry" >> "$jobs_file"
done

compat_run_jobs "$compiler" "$jobs_file" "$results_file" "$result_directory/work"
table_url="https://github.com/compat-table/compat-table/tree/$compat_table_commit"
description="The checks are every test of the [ECMAScript compatibility table]($table_url)"
description+=" for ES5 to ES2025, run as an ES module, and the ES module checks in"
description+=" [compat/esm]($(compat_repository_url compat/esm)), each run under node"
description+=" v$compat_node_major_version and compiled with jsn. A test of the table passes when"
description+=" it returns true and the program ends as node's does; a module check passes when jsn's"
description+=" output and exit code match node's."
description+=" The table's tests that run source text, with eval or a Function constructor, are left"
description+=" out, because jsn bans both ([docs/scope.md]($(compat_repository_url docs/scope.md)))."
compat_write_checklist "ESM JavaScript compatibility" "$description" "$results_file"
record_baseline compat-esm "$compiler" "$baseline_partial"
