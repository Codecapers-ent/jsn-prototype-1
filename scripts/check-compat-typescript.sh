#!/usr/bin/env bash
#
# Checks how much of TypeScript jsn gives, and writes the result as a collapsible checklist. jsn
# compiles part of TypeScript with its TypeScript parser, so the checklist measures how far it has
# come and how far it has to go. The checks come from two places:
#
# - The TypeScript checks in compat/typescript, a folder per chapter of the TypeScript Handbook
#   (https://www.typescriptlang.org/docs/handbook/), such as everyday-types or enums, with one
#   program per check that prints what the feature does at run time.
# - TypeScript's own conformance tests, tests/cases/conformance in microsoft/TypeScript at the
#   commit TYPESCRIPT_COMMIT names, the release whose compiler install-typescript.sh installs,
#   grouped by the language area of their folder, such as classes or es6. It takes each test that
#   is a single TypeScript file in which the compiler finds no syntax or grammar error, and uses
#   TypeScript's own syntax. A test whose only errors are type errors stays, since the compiler
#   still makes its JavaScript, and jsn, like node, erases types without checking them. It leaves
#   out the tests that acorn parses as plain JavaScript, which jsn would compile as
#   JavaScript and so measure nothing of TypeScript, those that test JavaScript files, helper
#   libraries or output files, and those that turn on a legacy feature, experimentalDecorators or
#   emitDecoratorMetadata, which jsn leaves out, as docs/scope.md lists.
#
# For each check, the TypeScript compiler's transpileModule makes the JavaScript, to ES2022 and ES
# modules, and node v26 runs it as the reference. jsn compiles the TypeScript file itself, and
# passes when its executable prints the same output and ends with the same exit code. A program
# node cannot load, because its JavaScript does not parse or link, is listed as one node fails too
# and left out of the count. A program that node loads and that then throws, such as a
# conformance test that uses a value it only declares a type for, stays a check: jsn passes it by
# throwing too, after the same output, with the same exit code.
#
# Most conformance tests print nothing, so a check of their output alone would pass whenever jsn
# compiled the test and ran it to exit code 0. Each conformance test therefore has code appended,
# to the TypeScript and to the JavaScript alike, that prints a description of the value of each
# variable, function and class it declares at the top level once it has run, and the check
# compares that output too. The checklist says how many tests it observes this way.
#
# A failed check never fails the script: it ends with code 0 once the checklist is written, and
# with code 1 only when the check cannot run. compat-lib.sh holds the steps it shares with
# check-compat-esm.sh, check-compat-node.sh and check-compat-stdlib.sh.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target compat-typescript "$0" "$@"
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"
baseline_partial=""
if [ -n "${TYPESCRIPT_COMMIT:-}" ]; then
  baseline_partial="it checked another commit of TypeScript than the one it pins"
fi

if [ "$#" -ne 2 ]; then
  echo "Usage: scripts/check-compat-typescript.sh <compiler> <result-directory>" >&2
  echo "Checks <compiler> against the TypeScript checks in compat/typescript and TypeScript's" >&2
  echo "conformance tests, and writes the checklist and the results to <result-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
source "$repository_root/scripts/compat-lib.sh"
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
result_directory=$(cd "$2" && pwd)

#
# The commit of TypeScript the conformance tests come from, the v6.0.3 tag, which matches the
# compiler install-typescript.sh installs. A newer commit can add or change tests, so it is
# pinned and moved on by hand, together with the compiler.
#
typescript_commit=${TYPESCRIPT_COMMIT:-050880ce59e30b356b686bd3144efe24f875ebc8}
typescript_version=6.0.3
typescript_directory="$result_directory/typescript"
tools_directory="$repository_root/tmp/node-tools"

compat_require_tools || exit 1
if ! command -v git > /dev/null; then
  echo "FAIL: The check fetches TypeScript's conformance tests with git, and git is not on the" \
    "PATH." >&2
  exit 1
fi
if [ ! -x "$compiler" ]; then
  echo "FAIL: The compiler $compiler does not exist. Build it with zig build." >&2
  exit 1
fi
if ! grep -q "\"version\": \"$typescript_version\"" \
  "$tools_directory/node_modules/typescript/package.json" 2> /dev/null; then
  bash "$repository_root/scripts/install-typescript.sh" "$tools_directory" > /dev/null
fi
if [ ! -d "$tools_directory/node_modules/acorn" ]; then
  bash "$repository_root/scripts/install-acorn.sh" "$tools_directory" > /dev/null
fi

#
# Checks out only the conformance tests and their error baselines. The patterns go on standard
# input, not as arguments, because Git Bash on Windows turns an argument that starts with a slash
# into a Windows path, which would match nothing.
#
set_sparse_checkout() {
  printf '%s\n' /tests/cases/conformance/ '/tests/baselines/reference/*.errors.txt' |
    git -C "$typescript_directory" sparse-checkout set --no-cone --stdin
}

#
# Fetches TypeScript's conformance tests at the pinned commit, unless the result directory has
# them from an earlier run. It fetches the commit's file tree without file contents, which keeps
# the fetch small, then checks out only tests/cases/conformance and the error baselines,
# tests/baselines/reference/*.errors.txt, which list the errors the compiler reports for each test.
#
if [ "$(git -C "$typescript_directory" rev-parse HEAD 2> /dev/null)" != \
  "$typescript_commit" ]; then
  echo "Fetching TypeScript's conformance tests at $typescript_commit..."
  rm -rf "$typescript_directory"
  git init --quiet "$typescript_directory"
  # Windows limits a path to 260 characters unless Git is told otherwise, and some of
  # TypeScript's test files have longer paths.
  git -C "$typescript_directory" config core.longpaths true
  git -C "$typescript_directory" fetch --quiet --depth 1 --filter=blob:none \
    https://github.com/microsoft/TypeScript "$typescript_commit"
  # The sparse checkout is set before the checkout, so only the tests the check reads are
  # written, never the whole repository.
  set_sparse_checkout
  git -C "$typescript_directory" checkout --quiet FETCH_HEAD
fi
set_sparse_checkout

programs_directory="$result_directory/programs"
jobs_file="$result_directory/jobs.tsv"
results_file="$result_directory/results.tsv"
rm -rf "$programs_directory"
mkdir -p "$programs_directory"
printf '{\n  "type": "module"\n}\n' > "$programs_directory/package.json"

#
# Lists the checks of compat/typescript and the conformance tests, writes the JavaScript the
# TypeScript compiler makes from each next to a copy of it in the programs directory, and writes
# one `transpiled` job for each to the jobs file.
#
listing_started=$SECONDS
echo "Listing the TypeScript checks and conformance tests..."
node --input-type=module - "$tools_directory/node_modules/typescript/lib/typescript.js" \
  "$tools_directory/node_modules/acorn/dist/acorn.mjs" \
  "$repository_root/compat/typescript" "$typescript_directory/tests/cases/conformance" \
  "$typescript_directory/tests/baselines/reference" \
  "$programs_directory" "$jobs_file" "$result_directory/removed.tsv" <<'EOF'
import { mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { basename, dirname, extname, join, relative } from "node:path";
import { pathToFileURL } from "node:url";

const [typescriptPath, acornPath, checksDirectory, conformanceDirectory, baselinesDirectory,
  programsDirectory, jobsFile, removedFile] = process.argv.slice(2);
const ts = createRequire(import.meta.url)(typescriptPath);
const acorn = await import(pathToFileURL(acornPath).href);

// Whether a source is plain JavaScript, which acorn parses as a module or a script. Such a test
// measures nothing of TypeScript, since jsn compiles it as JavaScript.
function isJavaScript(source) {
  for (const sourceType of ["module", "script"]) {
    try {
      acorn.parse(source, { ecmaVersion: "latest", sourceType });
      return true;
    } catch {}
  }
  return false;
}

// The chapters of the TypeScript Handbook and its Reference, in the order its contents list
// them, by the folder name of their checks in compat/typescript.
const chapters = [
  ["the-basics", "The Basics"],
  ["everyday-types", "Everyday Types"],
  ["narrowing", "Narrowing"],
  ["more-on-functions", "More on Functions"],
  ["object-types", "Object Types"],
  ["generics", "Generics"],
  ["keyof-type-operator", "Keyof Type Operator"],
  ["typeof-type-operator", "Typeof Type Operator"],
  ["indexed-access-types", "Indexed Access Types"],
  ["conditional-types", "Conditional Types"],
  ["mapped-types", "Mapped Types"],
  ["template-literal-types", "Template Literal Types"],
  ["classes", "Classes"],
  ["modules", "Modules"],
  ["utility-types", "Utility Types"],
  ["decorators", "Decorators"],
  ["declaration-merging", "Declaration Merging"],
  ["enums", "Enums"],
  ["iterators-and-generators", "Iterators and Generators"],
  ["jsx", "JSX"],
  ["mixins", "Mixins"],
  ["namespaces", "Namespaces"],
  ["symbols", "Symbols"],
  ["triple-slash-directives", "Triple-Slash Directives"],
  ["type-compatibility", "Type Compatibility"],
  ["type-inference", "Type Inference"],
  ["variable-declaration", "Variable Declaration"],
];

// The code appended to each conformance test, in TypeScript and JavaScript alike, that prints
// what the test's top-level bindings hold once it has run. Most conformance tests print nothing,
// so without it a check would pass whenever jsn compiled the test and ran it to exit code 0, and
// a binding with a wrong value would go unnoticed. The bindings are the variables, functions and
// classes the compiler's JavaScript declares at the top level, so a name only TypeScript's types
// know is never read. Each value is described from its own properties, read through their
// descriptors so no getter runs, two levels deep: a primitive as itself, a function by its name,
// length, own properties and prototype, an array or object by its own properties, and an
// instance by its class's name and own properties. A Map or Set adds its entries. The `stack`
// property of an error is left out, as each engine writes its own. A standard built-in, such as
// Object or Math.max's Math, and its prototype are written by their global name alone, because
// the order and set of a built-in's own properties differ between engines.
const observer = `
;{
  const { Object: __compatObject, Reflect: __compatReflect, JSON: __compatJSON,
    String: __compatString, Array: __compatArray, Map: __compatMap, Set: __compatSet } =
    globalThis;
  const __compatBuiltIns = new __compatMap();
  for (const name of ["globalThis", "Object", "Function", "Array", "Number", "Boolean", "String",
    "Symbol", "BigInt", "Date", "RegExp", "Error", "TypeError", "RangeError", "SyntaxError",
    "ReferenceError", "EvalError", "URIError", "AggregateError", "Map", "Set", "WeakMap",
    "WeakSet", "WeakRef", "FinalizationRegistry", "Promise", "Proxy", "Reflect", "JSON", "Math",
    "Intl", "Atomics", "ArrayBuffer", "SharedArrayBuffer", "DataView", "Int8Array", "Uint8Array",
    "Uint8ClampedArray", "Int16Array", "Uint16Array", "Int32Array", "Uint32Array",
    "Float32Array", "Float64Array", "BigInt64Array", "BigUint64Array", "Iterator", "console"]) {
    const value = globalThis[name];
    if ((typeof value !== "object" && typeof value !== "function") || value === null) continue;
    if (!__compatBuiltIns.has(value)) __compatBuiltIns.set(value, "global " + name);
    const prototype = __compatReflect.getOwnPropertyDescriptor(value, "prototype");
    if (prototype && typeof prototype.value === "object" && prototype.value !== null &&
      !__compatBuiltIns.has(prototype.value)) {
      __compatBuiltIns.set(prototype.value, "global " + name + ".prototype");
    }
  }
  const __compatDescribe = (value, depth, seen) => {
    switch (typeof value) {
      case "undefined": return "undefined";
      case "boolean": return __compatString(value);
      case "number": return __compatObject.is(value, -0) ? "-0" : __compatString(value);
      case "bigint": return __compatString(value) + "n";
      case "string": return __compatJSON.stringify(value);
      case "symbol": return "Symbol(" + __compatJSON.stringify(value.description) + ")";
    }
    if (value === null) return "null";
    if (__compatBuiltIns.has(value)) return __compatBuiltIns.get(value);
    if (seen.includes(value)) return "[circular]";
    if (depth > 2) return typeof value === "function" ? "[function]" : "[object]";
    seen = seen.concat([value]);
    let text = "object";
    if (typeof value === "function") {
      text = "function " + __compatJSON.stringify(value.name) + "/" + value.length;
    } else if (__compatArray.isArray(value)) {
      text = "array";
    } else {
      const prototype = __compatObject.getPrototypeOf(value);
      if (prototype === null) {
        text = "object with no prototype";
      } else if (prototype !== __compatObject.prototype) {
        const owner = __compatReflect.getOwnPropertyDescriptor(prototype, "constructor");
        const name = owner && typeof owner.value === "function" ? owner.value.name : "";
        text = "instance of " + __compatJSON.stringify(name);
      }
    }
    const parts = [];
    for (const key of __compatReflect.ownKeys(value)) {
      if (key === "stack") continue;
      if (typeof value === "function" && ["length", "name", "prototype", "arguments",
        "caller"].includes(key)) continue;
      const descriptor = __compatReflect.getOwnPropertyDescriptor(value, key);
      const label = typeof key === "symbol" ? "[" + __compatDescribe(key, 0, []) + "]" : __compatJSON.stringify(key);
      if ("value" in descriptor) {
        parts.push(label + ": " + __compatDescribe(descriptor.value, depth + 1, seen));
      } else {
        parts.push(label + ": accessor");
      }
      if (parts.length >= 40) {
        parts.push("...");
        break;
      }
    }
    if (value instanceof __compatMap || value instanceof __compatSet) {
      for (const entry of value) {
        parts.push("entry " + __compatDescribe(entry, depth + 1, seen));
      }
    }
    if (typeof value === "function") {
      const prototype = __compatReflect.getOwnPropertyDescriptor(value, "prototype");
      if (prototype && typeof prototype.value === "object" && prototype.value !== null) {
        parts.push("prototype: " + __compatDescribe(prototype.value, depth + 1, seen));
      }
    }
    return text + " {" + parts.join(", ") + "}";
  };
`;

// The names of the variables, functions and classes a JavaScript program declares at its top
// level, each once, in the order they are declared.
function topLevelNames(javaScript) {
  const file = ts.createSourceFile("program.js", javaScript, ts.ScriptTarget.ES2022, true,
    ts.ScriptKind.JS);
  const names = [];
  const add = name => {
    if (name && ts.isIdentifier(name) && !names.includes(name.text)) names.push(name.text);
  };
  const addBinding = name => {
    if (ts.isIdentifier(name)) {
      add(name);
      return;
    }
    for (const element of name.elements) {
      if (!ts.isOmittedExpression(element)) addBinding(element.name);
    }
  };
  for (const statement of file.statements) {
    if (ts.isVariableStatement(statement)) {
      for (const declaration of statement.declarationList.declarations) {
        addBinding(declaration.name);
      }
    } else if (ts.isFunctionDeclaration(statement) || ts.isClassDeclaration(statement)) {
      add(statement.name);
    }
  }
  return names;
}

// The code to append to a conformance test whose TypeScript is `source` and whose compiled
// JavaScript is `javaScript`: the observer and one line per top-level binding, or nothing when it
// declares none. Only a binding whose name stands in the TypeScript as a word is read, so a
// helper the compiler adds, such as __esDecorate, or a name it makes up, such as default_1, is
// left out, as jsn need not make them.
function observation(source, javaScript) {
  const inSource = name =>
    new RegExp("(^|[^\\w$])" + name.replace(/\$/g, "\\$") + "($|[^\\w$])").test(source);
  const names = topLevelNames(javaScript).filter(inSource);
  if (names.length === 0) return "";
  const lines = names.map(name =>
    `  globalThis["console"].log("[observed] ${name} = " + __compatDescribe(${name}, 0, []));`);
  return "\n" + observer + lines.join("\n") + "\n}\n";
}

// The JavaScript the compiler makes from a TypeScript source, with the syntax errors it finds,
// or null when the compiler itself throws on the source.
function transpile(source, compilerOptions, fileName) {
  try {
    return ts.transpileModule(source, { compilerOptions, fileName, reportDiagnostics: true });
  } catch {
    return null;
  }
}

// Whether the compiler finds a syntax error in a source, or cannot make its JavaScript. A type
// error is no reason to leave a test out: the compiler still makes the JavaScript, which runs the
// same, and jsn, which erases types without checking them as node does, compiles the source.
function hasSyntaxError(source, fileName) {
  const result = transpile(source,
    { target: ts.ScriptTarget.ES2022, module: ts.ModuleKind.ESNext }, fileName);
  return result === null || (result.diagnostics ?? []).length > 0;
}

const jobs = [];
const clean = text => text.replace(/[\t\r\n]+/g, " ").trim();
let count = 0;
let observedCount = 0;

// Writes a copy of a TypeScript file and the JavaScript the compiler makes from it to the
// programs directory, and adds the job. A check's compiler options are the `// @name: value`
// lines TypeScript's own tests use, of which only those that change the JavaScript count.
function addCheck(category, name, file, source, observe = false) {
  count++;
  const number = String(count).padStart(5, "0");
  const extension = extname(file);
  const entry = join(programsDirectory, number + extension);
  const output = join(programsDirectory, number + ".js");
  const settings = {};
  for (const match of source.matchAll(/^\/\/\s*@(\w+)\s*:\s*([^\r\n]*)/gm)) {
    settings[match[1].toLowerCase()] = match[2].split(",")[0].trim().toLowerCase();
  }
  const flag = name => settings[name] === undefined ? undefined : settings[name] === "true";
  const compilerOptions = {
    target: ts.ScriptTarget.ES2022,
    module: ts.ModuleKind.ESNext,
    experimentalDecorators: flag("experimentaldecorators"),
    emitDecoratorMetadata: flag("emitdecoratormetadata"),
    useDefineForClassFields: flag("usedefineforclassfields"),
    preserveConstEnums: flag("preserveconstenums"),
    verbatimModuleSyntax: flag("verbatimmodulesyntax"),
    jsx: extension === ".tsx" ? ts.JsxEmit.React : undefined,
  };
  for (const option of Object.keys(compilerOptions)) {
    if (compilerOptions[option] === undefined) delete compilerOptions[option];
  }
  const result = transpile(source, compilerOptions, basename(file));
  const observed = observe ? observation(source, result.outputText) : "";
  if (observed !== "") observedCount++;
  writeFileSync(entry, source + observed);
  writeFileSync(output, result.outputText + observed);
  jobs.push(["transpiled", category, clean(name), entry, output].join("\t"));
}

// The checks of compat/typescript: one folder per chapter, in the order of the Handbook, each
// file a check named by its first line, a `//` comment.
const folders = readdirSync(checksDirectory)
  .filter(folder => statSync(join(checksDirectory, folder)).isDirectory());
for (const folder of folders) {
  if (!chapters.some(([name]) => name === folder)) {
    throw new Error("compat/typescript/" + folder + " is not a chapter this check knows.");
  }
}
for (const [folder, title] of chapters) {
  if (!folders.includes(folder)) continue;
  for (const file of readdirSync(join(checksDirectory, folder)).sort()) {
    if (!/\.tsx?$/.test(file)) continue;
    const source = readFileSync(join(checksDirectory, folder, file), "utf8");
    const name = source.split("\n")[0].replace(/^\/\/\s*/, "");
    addCheck("Handbook: " + title, name, file, source);
  }
}
const handbookCount = count;

// The conformance tests, sorted by folder. A test is left out when the compiler finds a syntax
// or grammar error in it, when it is more than one file, or when it tests JavaScript files, a
// helper library or output files. A test with only type errors stays: TypeScript checks that its
// checker reports them, and the compiler still makes the JavaScript, whose run time behaviour jsn
// must match. A grammar error, such as a decorator on a function or a parameter property outside
// a constructor, makes the program one that is not TypeScript, which jsn may reject, though the
// compiler still makes JavaScript from it. The test's error baselines, `name.errors.txt` and its
// variants such as `name(target=es5).errors.txt`, give the codes of its errors: those below 2000
// and from 17000 on are syntax and grammar errors, and the rest type and option errors.
const errorCodes = new Map();
for (const file of readdirSync(baselinesDirectory)) {
  if (!file.endsWith(".errors.txt")) continue;
  const name = file.replace(/(\(.*\))?\.errors\.txt$/, "");
  const codes = errorCodes.get(name) ?? new Set();
  for (const match of readFileSync(join(baselinesDirectory, file), "utf8")
    .matchAll(/error TS(\d+):/g)) {
    codes.add(Number(match[1]));
  }
  errorCodes.set(name, codes);
}
const hasGrammarError = name =>
  [...(errorCodes.get(name) ?? [])].some(code => code < 2000 || code >= 17000);
const leftOutSettings = ["filename", "allowjs", "checkjs", "importhelpers", "noemithelpers",
  "outfile", "out", "emitdeclarationonly"];
// A setting that turns on a legacy feature, which jsn leaves out, so a test that sets it to true
// measures nothing jsn means to give.
const legacySetting = /^\/\/\s*@(experimentalDecorators|emitDecoratorMetadata)\s*:\s*true/im;
const files = [];
(function walk(folder) {
  for (const entry of readdirSync(folder).sort()) {
    const path = join(folder, entry);
    if (statSync(path).isDirectory()) walk(path);
    else if (entry.endsWith(".ts") && !entry.endsWith(".d.ts")) files.push(path);
  }
})(conformanceDirectory);
// The conformance tests that need a feature jsn bans, taken out of the checklist and counted in
// removed.tsv instead, as scope.md's "Skipped on purpose" table explains: printing a function
// prints its source text, which CLAUDE.md bans from a compiled program.
const bannedTests = new Map([
  ["additionOperatorWithAnyAndEveryType",
    "`Function.prototype.toString` giving a function's source text"],
]);
const removedCounts = new Map();
let leftOut = 0;
let syntaxErrors = 0;
let javaScript = 0;
let legacy = 0;
let random = 0;
for (const path of files) {
  const name = basename(path, ".ts");
  if (bannedTests.has(name)) {
    const feature = bannedTests.get(name);
    removedCounts.set(feature, (removedCounts.get(feature) ?? 0) + 1);
    continue;
  }
  const source = readFileSync(path, "utf8");
  const settings = [...source.matchAll(/^\/\/\s*@(\w+)\s*:/gm)]
    .map(match => match[1].toLowerCase());
  if (settings.some(setting => leftOutSettings.includes(setting)) ||
    /^\/\/\/\s*<reference\s+path=/m.test(source)) {
    leftOut++;
    continue;
  }
  if (hasGrammarError(name) || hasSyntaxError(source, basename(path))) {
    syntaxErrors++;
    continue;
  }
  if (isJavaScript(source)) {
    javaScript++;
    continue;
  }
  if (legacySetting.test(source)) {
    legacy++;
    continue;
  }
  // A test that calls Math.random prints values that differ from run to run, in node as in
  // jsn, so its output cannot be compared.
  if (/\bMath\.random\s*\(/.test(source)) {
    random++;
    continue;
  }
  const folders = relative(conformanceDirectory, dirname(path)).split("/");
  const area = folders[0] || name;
  const place = folders.slice(1).concat(name).join(" › ");
  addCheck("Conformance: " + area, place, path, source, true);
}
writeFileSync(jobsFile, jobs.join("\n") + "\n");
writeFileSync(removedFile, [...removedCounts].map(([feature, removed]) =>
  feature + "\t" + removed + "\n").join(""));
writeFileSync(join(programsDirectory, "left-out.txt"),
  leftOut + "\t" + javaScript + "\t" + legacy + "\t" + observedCount + "\t" + random + "\t" +
  syntaxErrors + "\n");
console.log("Listed " + handbookCount + " Handbook checks and " + (count - handbookCount) +
  " conformance tests, and left out " + leftOut + " conformance tests, " + syntaxErrors +
  " with a syntax or grammar error, " + javaScript + " that are plain JavaScript and " + legacy +
  " that turn on a legacy feature.");
EOF
IFS=$'\t' read -r left_out plain_javascript legacy_tests observed_tests random_tests \
  syntax_error_tests < \
  "$programs_directory/left-out.txt"
echo "Listed them in $((SECONDS - listing_started)) s."

compat_run_jobs "$compiler" "$jobs_file" "$results_file" "$result_directory/work"
handbook_url="https://www.typescriptlang.org/docs/handbook/"
tests_url="https://github.com/microsoft/TypeScript/tree/$typescript_commit/tests/cases/conformance"
description="The checks are the TypeScript checks in"
description+=" [compat/typescript]($(compat_repository_url compat/typescript)), one folder per"
description+=" chapter of the [TypeScript Handbook]($handbook_url), and every single-file"
description+=" [conformance test of TypeScript $typescript_version]($tests_url) that the compiler"
description+=" finds no syntax or grammar error in, including those whose only errors are type"
description+=" errors, since the compiler still makes their JavaScript. TypeScript's compiler makes"
description+=" the JavaScript of each, which node v$compat_node_major_version runs, and jsn compiles the TypeScript"
description+=" itself and passes when its output and exit code match node's, also when the program"
description+=" throws. Every check uses TypeScript's own syntax: $plain_javascript conformance tests"
description+=" that are plain JavaScript, which measure nothing of TypeScript, are left out, and so"
description+=" are $syntax_error_tests with a syntax or grammar error, $left_out that test JavaScript"
description+=" files, helpers or output files or are more than one file, and $legacy_tests that"
description+=" turn on TypeScript's legacy experimental decorators, which jsn leaves out, and"
description+=" $random_tests that call \`Math.random\`, whose output differs from run to run, as"
description+=" [scope.md]($(compat_repository_url docs/scope.md)) lists. Most conformance tests"
description+=" print nothing, so $observed_tests of them also print the value of each variable,"
description+=" function and class they declare at the top level once they have run, and the check"
description+=" compares those values too. The tests that need a feature jsn bans, such as a"
description+=" function's source text, are taken out, as scope.md explains."
compat_write_checklist "TypeScript compatibility" "$description" "$results_file"
record_baseline compat-typescript "$compiler" "$baseline_partial"
