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
#   is a single TypeScript file the compiler accepts without an error, since a test with an error
#   baseline checks that the compiler rejects the program, and uses TypeScript's own syntax. It
#   leaves out the tests that acorn parses as plain JavaScript, which jsn would compile as
#   JavaScript and so measure nothing of TypeScript, those that test JavaScript files, helper
#   libraries or output files, and those that turn on a legacy feature, experimentalDecorators or
#   emitDecoratorMetadata, which jsn leaves out, as docs/scope.md lists.
#
# For each check, the TypeScript compiler's transpileModule makes the JavaScript, to ES2022 and ES
# modules, and node v26 runs it as the reference. jsn compiles the TypeScript file itself, and
# passes when its executable prints the same output and ends with the same exit code. A program
# node cannot run to the end, such as a conformance test that only declares types for values
# that do not exist, is listed as one node fails too and left out of the count.
#
# A failed check never fails the script: it ends with code 0 once the checklist is written, and
# with code 1 only when the check cannot run. compat-lib.sh holds the steps it shares with
# check-compat-esm.sh, check-compat-node.sh and check-compat-stdlib.sh.
#

set -euo pipefail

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
# Fetches TypeScript's conformance tests at the pinned commit, unless the result directory has
# them from an earlier run. It fetches the commit's file tree without file contents, which keeps
# the fetch small, then checks out only tests/cases/conformance, and lists the names of the
# baselines, so a test that has an error baseline can be left out.
#
if [ "$(git -C "$typescript_directory" rev-parse HEAD 2> /dev/null)" != \
  "$typescript_commit" ]; then
  echo "Fetching TypeScript's conformance tests at $typescript_commit..."
  rm -rf "$typescript_directory"
  git init --quiet "$typescript_directory"
  git -C "$typescript_directory" fetch --quiet --depth 1 --filter=blob:none \
    https://github.com/microsoft/TypeScript "$typescript_commit"
  git -C "$typescript_directory" sparse-checkout set --no-cone /tests/cases/conformance/
  git -C "$typescript_directory" checkout --quiet FETCH_HEAD
fi
baselines_file="$result_directory/baselines.txt"
git -C "$typescript_directory" ls-tree --name-only HEAD tests/baselines/reference/ |
  sed 's|.*/||' > "$baselines_file"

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
echo "Listing the TypeScript checks and conformance tests..."
node --input-type=module - "$tools_directory/node_modules/typescript/lib/typescript.js" \
  "$tools_directory/node_modules/acorn/dist/acorn.mjs" \
  "$repository_root/compat/typescript" "$typescript_directory/tests/cases/conformance" \
  "$baselines_file" "$programs_directory" "$jobs_file" <<'EOF'
import { mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { basename, dirname, extname, join, relative } from "node:path";
import { pathToFileURL } from "node:url";

const [typescriptPath, acornPath, checksDirectory, conformanceDirectory, baselinesFile,
  programsDirectory, jobsFile] = process.argv.slice(2);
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

const jobs = [];
const clean = text => text.replace(/[\t\r\n]+/g, " ").trim();
let count = 0;

// Writes a copy of a TypeScript file and the JavaScript the compiler makes from it to the
// programs directory, and adds the job. A check's compiler options are the `// @name: value`
// lines TypeScript's own tests use, of which only those that change the JavaScript count.
function addCheck(category, name, file, source) {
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
  const result = ts.transpileModule(source, { compilerOptions, fileName: basename(file) });
  writeFileSync(entry, source);
  writeFileSync(output, result.outputText);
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

// The conformance tests, sorted by folder. A test is left out when it has an error baseline,
// under its own name or one of its variants such as `name(target=es5).errors.txt`, when it is
// more than one file, or when it tests JavaScript files, a helper library or output files.
const baselines = new Set(readFileSync(baselinesFile, "utf8").split("\n"));
const withErrors = new Set([...baselines]
  .filter(name => name.endsWith(".errors.txt"))
  .map(name => name.replace(/(\(.*\))?\.errors\.txt$/, "")));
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
let leftOut = 0;
let javaScript = 0;
let legacy = 0;
for (const path of files) {
  const name = basename(path, ".ts");
  const source = readFileSync(path, "utf8");
  const settings = [...source.matchAll(/^\/\/\s*@(\w+)\s*:/gm)]
    .map(match => match[1].toLowerCase());
  if (withErrors.has(name) || settings.some(setting => leftOutSettings.includes(setting)) ||
    /^\/\/\/\s*<reference\s+path=/m.test(source)) {
    leftOut++;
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
  const folders = relative(conformanceDirectory, dirname(path)).split("/");
  const area = folders[0] || name;
  const place = folders.slice(1).concat(name).join(" › ");
  addCheck("Conformance: " + area, place, path, source);
}
writeFileSync(jobsFile, jobs.join("\n") + "\n");
writeFileSync(join(programsDirectory, "left-out.txt"),
  leftOut + "\t" + javaScript + "\t" + legacy + "\n");
console.log("Listed " + handbookCount + " Handbook checks and " + (count - handbookCount) +
  " conformance tests, and left out " + leftOut + " conformance tests, " + javaScript +
  " that are plain JavaScript and " + legacy + " that turn on a legacy feature.");
EOF
IFS=$'\t' read -r left_out plain_javascript legacy_tests < "$programs_directory/left-out.txt"

compat_run_jobs "$compiler" "$jobs_file" "$results_file" "$result_directory/work"
handbook_url="https://www.typescriptlang.org/docs/handbook/"
tests_url="https://github.com/microsoft/TypeScript/tree/$typescript_commit/tests/cases/conformance"
description="The checks are the TypeScript checks in"
description+=" [compat/typescript]($(compat_repository_url compat/typescript)), one folder per"
description+=" chapter of the [TypeScript Handbook]($handbook_url), and every single-file"
description+=" [conformance test of TypeScript $typescript_version]($tests_url) that the compiler"
description+=" accepts without an error. TypeScript's compiler makes the JavaScript of each, which"
description+=" node v$compat_node_major_version runs, and jsn compiles the TypeScript itself and"
description+=" passes when its output and exit code match node's. Every check uses TypeScript's"
description+=" own syntax: $plain_javascript conformance tests that are plain JavaScript, which"
description+=" measure nothing of TypeScript, are left out, and so are $left_out that expect a"
description+=" compile error or test JavaScript files, helpers or output files, and $legacy_tests that"
description+=" turn on TypeScript's legacy experimental decorators, which jsn leaves out, as"
description+=" [scope.md]($(compat_repository_url docs/scope.md)) lists."
compat_write_checklist "TypeScript compatibility" "$description" "$results_file"
