#!/usr/bin/env bash
#
# Checks how much of the JavaScript standard library jsn gives, and writes the result as a
# collapsible checklist. The checks are every built-in object, constructor, function, method and
# property that MDN's browser compatibility data (https://github.com/mdn/browser-compat-data)
# lists under javascript.builtins and marks as on the standards track: the list behind MDN's
# JavaScript reference, with ECMAScript's built-ins and ECMA-402's Intl. It downloads the data's
# npm package at BCD_VERSION, checks it against BCD_SHA256 and reads its data.json as JSON.
#
# Each built-in, such as Array or Intl.Collator, is one category, with one program that looks up
# each of its members where the specification puts it, on the constructor or on its prototype,
# and prints what it is: a function with its name and length, an accessor with its getter and
# setter, a value's type, or missing, and the property's writable, enumerable and configurable
# attributes. It reads the property's descriptor and never calls a getter, so it checks how each
# member is defined and not what it does, which check-conformance.sh measures. Node runs each program
# first, and a member node
# v26 does not have, such as one of a proposal node does not ship yet, is left out. jsn passes a
# check when its executable prints the same as node for that member.
#
# A failed check never fails the script: it ends with code 0 once the checklist is written, and
# with code 1 only when the check cannot run. compat-lib.sh holds the steps it shares with the
# other compatibility checks.
#

set -euo pipefail

# Fails when the suite runs past its target time (scripts/test-targets.tsv).
source "$(dirname "$0")/test-target-lib.sh"
run_within_target compat-stdlib "$0" "$@"
# Records the target's what-changed baseline as the last step of a full run that passed.
source "$(dirname "$0")/baseline-lib.sh"
baseline_partial=""
if [ -n "${BCD_VERSION:-}" ] || [ -n "${BCD_SHA256:-}" ]; then
  baseline_partial="it checked another version of browser-compat-data than the one it pins"
fi

if [ "$#" -ne 2 ]; then
  echo "Usage: scripts/check-compat-stdlib.sh <compiler> <result-directory>" >&2
  echo "Checks <compiler> against every built-in of the JavaScript standard library that MDN's" >&2
  echo "browser compatibility data lists, and writes the checklist and the results to" >&2
  echo "<result-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
source "$repository_root/scripts/compat-lib.sh"
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
result_directory=$(cd "$2" && pwd)

#
# The version of MDN's browser compatibility data the checks come from, and the SHA-256 of its
# npm package. A newer version can add or change entries, so it is pinned and moved on by hand.
#
bcd_version=${BCD_VERSION:-8.1.13}
bcd_sha256=${BCD_SHA256:-de2b65fdcaed8d3bac82339f83448fd518e5d90636ceabb8253ad22a6e3a446b}
bcd_url="https://registry.npmjs.org/@mdn/browser-compat-data/-/browser-compat-data-$bcd_version.tgz"
data_file="$result_directory/browser-compat-data-$bcd_version.json"

compat_require_tools || exit 1
for tool in curl tar sha256sum; do
  if ! command -v "$tool" > /dev/null; then
    echo "FAIL: The check downloads MDN's browser compatibility data with curl, tar and" \
      "sha256sum, and $tool is not on the PATH." >&2
    exit 1
  fi
done
if [ ! -x "$compiler" ]; then
  echo "FAIL: The compiler $compiler does not exist. Build it with zig build." >&2
  exit 1
fi

#
# Downloads the data's npm package and takes data.json out of it, unless the result directory
# has it from an earlier run.
#
if [ ! -s "$data_file" ]; then
  echo "Downloading MDN's browser compatibility data $bcd_version..."
  package_file="$result_directory/browser-compat-data-$bcd_version.tgz"
  curl --fail --silent --show-error --location --retry 3 --output "$package_file" "$bcd_url"
  if [ "$(sha256sum "$package_file" | cut -d ' ' -f 1)" != "$bcd_sha256" ]; then
    echo "FAIL: The package at $bcd_url does not have the SHA-256 $bcd_sha256." >&2
    exit 1
  fi
  tar -xzf "$package_file" -O package/data.json > "$data_file.part"
  mv "$data_file.part" "$data_file"
  rm -f "$package_file"
fi

programs_directory="$result_directory/programs"
jobs_file="$result_directory/jobs.tsv"
results_file="$result_directory/results.tsv"
rm -rf "$programs_directory"
mkdir -p "$programs_directory"
printf '{\n  "type": "module"\n}\n' > "$programs_directory/package.json"

#
# Reads javascript.builtins and writes one program for each built-in, `<n>.js`, with its category
# in `<n>.category`.
#
echo "Listing the built-ins MDN's browser compatibility data names..."
node --input-type=module - "$data_file" "$programs_directory" <<'EOF'
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [dataFile, programsDirectory] = process.argv.slice(2);
const builtins = JSON.parse(readFileSync(dataFile, "utf8")).javascript.builtins;

// The built-ins that are not global properties, and the expression that reaches each. A root
// that holds only a prototype is an object with that prototype as its `prototype`.
const roots = {
  AsyncFunction: "Object.getPrototypeOf(async function () {}).constructor",
  AsyncGeneratorFunction: "Object.getPrototypeOf(async function* () {}).constructor",
  GeneratorFunction: "Object.getPrototypeOf(function* () {}).constructor",
  AsyncGenerator: "Object.getPrototypeOf(async function* () {})",
  Generator: "Object.getPrototypeOf(function* () {})",
  TypedArray: "Object.getPrototypeOf(Int8Array)",
  AsyncIterator: "({ prototype: Object.getPrototypeOf(" +
    "Object.getPrototypeOf(async function* () {}).prototype) })",
  "Intl.Segments": "({ prototype: Object.getPrototypeOf(new Intl.Segmenter().segment(\"\")) })",
};
// The built-ins whose members are built-ins of their own, such as Intl.Collator.
const namespaces = new Set(["Intl", "Temporal"]);

const standard = entry => entry?.__compat?.status?.standard_track === true;
const anchor = entry => String([entry.__compat.spec_url ?? ""].flat()[0]).replace(/^.*#/, "")
  .toLowerCase();
// Whether the specification puts a member on the prototype, as its section's anchor says, such
// as `sec-array.prototype.at`, `sec-asyncgenerator-prototype-next` or
// `sec-%iteratorprototype%-@@dispose`, but not
// `sec-object.getprototypeof`.
const isOnPrototype = entry => /[.%-]prototype([.%-]|$)|prototype%/.test(anchor(entry));
// A key in snake case, such as `constructor_without_parameters`, names a behaviour the data
// tracks, not a property, so it is left out.
const members = entry => Object.keys(entry)
  .filter(key => key !== "__compat" && !/^[a-z][a-z0-9]*(_[a-z0-9]+)+$/.test(key));

// The checks of one built-in: [display name, kind, key, symbol] where kind is `root` for the
// built-in itself, `static` for a member of the constructor and `prototype` for a member of its
// prototype. A key that starts with @@ is a well-known symbol, such as @@iterator.
const programs = [];
const globals = [];
function addBuiltin(name, entry) {
  const checks = [];
  for (const key of members(entry)) {
    const member = entry[key];
    if (!standard(member)) continue;
    if (key === name.split(".").pop()) {
      checks.push([name, "root", null, false]);
      continue;
    }
    const symbol = key.startsWith("@@");
    // The data names a legacy property such as __proto__ or __defineGetter__ without its
    // underscores, which the anchor keeps.
    const property = symbol ? key.slice(2) :
      anchor(member).includes("__" + key.toLowerCase() + "__") ? "__" + key + "__" : key;
    const onPrototype = isOnPrototype(member);
    const display = name + (onPrototype ? ".prototype" : "") +
      (symbol ? "[Symbol." + property + "]" : "." + property);
    checks.push([display, onPrototype ? "prototype" : "static", property, symbol]);
  }
  if (!checks.some(check => check[1] === "root")) {
    checks.unshift([name, "root", null, false]);
  }
  programs.push({ category: name, root: roots[name] ?? globalPath(name), checks });
}
const globalPath = name => "globalThis" + name.split(".").map(part => "." + part).join("");

for (const name of Object.keys(builtins)) {
  const entry = builtins[name];
  if (!standard(entry)) continue;
  if (members(entry).length === 0 || /^[a-z]/.test(name)) {
    globals.push([name, "static", name, false]);
  } else if (namespaces.has(name)) {
    const own = [[name, "root", null, false]];
    const program = { category: name, root: globalPath(name), checks: own };
    programs.push(program);
    for (const key of members(entry)) {
      if (!standard(entry[key])) continue;
      if (/^[A-Z]/.test(key)) addBuiltin(name + "." + key, entry[key]);
      else own.push([name + "." + key, "static", key, false]);
    }
  } else {
    addBuiltin(name, entry);
  }
}
programs.unshift({ category: "Global functions and values", root: "globalThis", checks: globals });

// Each program prints `<name> <tab> <what it is>` for each check: `missing`, `throws` when
// reaching it throws, or the property as the specification defines it. That is `accessor` with
// `get` and `set` for the functions it has, or the type of a data property's value, and for a
// function its name and length, then the property's attributes, `w` for writable, `e` for
// enumerable and `c` for configurable, or `-` for each it lacks.
const lookup = `function attributes(descriptor) {
  return (descriptor.writable ? "w" : "-") + (descriptor.enumerable ? "e" : "-") +
    (descriptor.configurable ? "c" : "-");
}
function describeFunction(value) {
  const name = Object.getOwnPropertyDescriptor(value, "name");
  const length = Object.getOwnPropertyDescriptor(value, "length");
  return "function " + JSON.stringify(name ? name.value : null) + "/" +
    (length ? length.value : "none");
}
function describe(holder, key) {
  for (let object = holder; object !== null && object !== undefined;
    object = Object.getPrototypeOf(object)) {
    const descriptor = Object.getOwnPropertyDescriptor(object, key);
    if (descriptor) {
      if (descriptor.get || descriptor.set) {
        return "accessor" + (descriptor.get ? " get" : "") + (descriptor.set ? " set" : "") +
          " " + attributes(descriptor).slice(1);
      }
      const value = descriptor.value;
      const kind = typeof value === "function" ? describeFunction(value) : typeof value;
      return kind + " " + attributes(descriptor);
    }
  }
  return "missing";
}
function check(root, kind, key, symbol) {
  const holder = kind === "prototype" ? root().prototype : root();
  if (kind === "root") {
    if (holder === undefined) return "missing";
    return typeof holder === "function" ? describeFunction(holder) : typeof holder;
  }
  if (holder === undefined || holder === null) return "missing";
  return describe(Object(holder), symbol ? Symbol[key] : key);
}
`;
programs.forEach((program, index) => {
  const source = lookup + `const root = () => ${program.root};
const checks = ${JSON.stringify(program.checks).replaceAll("],[", "],\n  [")};
for (const [name, kind, key, symbol] of checks) {
  let result;
  try {
    result = check(root, kind, key, symbol);
  } catch {
    result = "throws";
  }
  console.log(name + "\\t" + result);
}
`;
  const file = join(programsDirectory, String(index + 1).padStart(3, "0"));
  writeFileSync(file + ".js", source);
  writeFileSync(file + ".category", program.category + "\n");
});
console.log("Listed " + programs.reduce((total, program) => total + program.checks.length, 0) +
  " members of " + programs.length + " built-ins.");
EOF

#
# Runs each program under node, which gives the expected result of each member, and keeps the
# members node has. Adds one `typeof` job for each program.
#
echo "Reading the built-ins with node..."
: > "$jobs_file"
left_out=0
for program in "$programs_directory"/*.js; do
  (cd "$programs_directory" && timeout "$compat_time_limit" node "$(basename "$program")" \
    > "${program%.js}.node" 2> /dev/null < /dev/null) || true
  awk -F '\t' 'NF == 2 && $2 != "missing" && $2 != "throws"' \
    "${program%.js}.node" > "${program%.js}.expected"
  left_out=$((left_out + $(wc -l < "${program%.js}.node") - $(wc -l < "${program%.js}.expected")))
  if [ -s "${program%.js}.expected" ]; then
    printf 'typeof\t%s\t-\t%s\t%s\n' "$(cat "${program%.js}.category")" "$program" \
      "${program%.js}.expected" >> "$jobs_file"
  fi
done
echo "Left out $left_out members that node does not have."

compat_run_jobs "$compiler" "$jobs_file" "$results_file" "$result_directory/work"
data_url="https://github.com/mdn/browser-compat-data/tree/v$bcd_version/javascript/builtins"
description="The checks are every built-in object, constructor, function, method and property"
description+=" that [MDN's browser compatibility data $bcd_version]($data_url) lists as standard:"
description+=" ECMAScript's built-ins and ECMA-402's Intl. Each is looked up where the"
description+=" specification puts it, on the constructor or its prototype, and passes when jsn"
description+=" finds the same property as node v$compat_node_major_version: a function of the same"
description+=" name and length, an accessor with the same getter and setter, or a value of the same"
description+=" type, with the same writable, enumerable and configurable attributes. It checks how"
description+=" each member is defined, not what it does; Test262's run-time tests measure that."
description+=" $left_out listed members that node itself does not have, such as those of proposals"
description+=" node does not ship yet, are left out."
compat_write_checklist "JavaScript standard library compatibility" "$description" "$results_file"
record_baseline compat-stdlib "$compiler" "$baseline_partial"
