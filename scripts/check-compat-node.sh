#!/usr/bin/env bash
#
# Checks how much of Node.js v26, as an ES module program sees it, jsn gives, and writes the
# result as a collapsible checklist. The checks come from two places:
#
# - Node.js's own API documentation, the all.json of the node version on the PATH, which it
#   fetches from nodejs.org: every module, class, method and property the docs name, such as
#   fs.readFile, Buffer.from or import.meta.dirname, grouped by the module the docs page is about.
#   Each is checked to exist with the same type as in node: one program per docs page reads every
#   name the page documents and prints its typeof, or for a member of a class whether the class's
#   prototype has it. Node runs each program first, and a name that node itself cannot reach from
#   an ES module, such as require or __dirname, is left out, and so is everything the docs mark
#   deprecated (stability 0), such as node:punycode, or that node's list of deprecated APIs gives
#   a deprecation of its own, such as util.toUSVString, because jsn leaves out what node deprecates.
# - The behaviour checks in compat/node, one program per check, in a folder per module, whose
#   output node gives as the reference. jsn passes one when its executable prints the same output
#   and exit code.
#
# A failed check never fails the script: it ends with code 0 once the checklist is written, and
# with code 1 only when the check cannot run. compat-lib.sh holds the steps it shares with
# check-compat-esm.sh, check-compat-stdlib.sh and check-compat-typescript.sh.
#

set -euo pipefail

if [ "$#" -ne 2 ]; then
  echo "Usage: scripts/check-compat-node.sh <compiler> <result-directory>" >&2
  echo "Checks <compiler> against the Node.js API that node's documentation lists and the" >&2
  echo "behaviour checks in compat/node, and writes the checklist and the results to" >&2
  echo "<result-directory>." >&2
  exit 2
fi
repository_root=$(cd "$(dirname "$0")/.." && pwd)
source "$repository_root/scripts/compat-lib.sh"
compiler=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"
result_directory=$(cd "$2" && pwd)

compat_require_tools || exit 1
if ! command -v curl > /dev/null; then
  echo "FAIL: The check fetches node's API documentation with curl, and curl is not on the" \
    "PATH." >&2
  exit 1
fi
if [ ! -x "$compiler" ]; then
  echo "FAIL: The compiler $compiler does not exist. Build it with zig build." >&2
  exit 1
fi

#
# Fetches the API documentation of the node on the PATH, unless the result directory has it from
# an earlier run.
#
node_version=$(node --version)
documentation_file="$result_directory/node-$node_version-all.json"
if [ ! -s "$documentation_file" ]; then
  echo "Fetching the API documentation of node $node_version..."
  curl --fail --silent --show-error --location --retry 3 \
    --output "$documentation_file.part" "https://nodejs.org/docs/$node_version/api/all.json"
  mv "$documentation_file.part" "$documentation_file"
fi

programs_directory="$result_directory/programs"
jobs_file="$result_directory/jobs.tsv"
results_file="$result_directory/results.tsv"
rm -rf "$programs_directory"
mkdir -p "$programs_directory"
printf '{\n  "type": "module"\n}\n' > "$programs_directory/package.json"

#
# Reads every section of the documentation and writes one program for each docs page that names
# anything an ES module can reach, `<n>.js`, with its category in `<n>.category`.
#
echo "Listing the API that node's documentation names..."
node --input-type=module - "$documentation_file" "$programs_directory" <<'EOF'
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { builtinModules } from "node:module";
import { basename, join } from "node:path";

const [documentationFile, programsDirectory] = process.argv.slice(2);
const documentation = JSON.parse(readFileSync(documentationFile, "utf8"));

const builtins = new Set(builtinModules.map(name => name.replace(/^node:/, ""))
  .filter(name => !name.startsWith("_")));
// The docs pages whose name is not the module they document.
const pageModules = {
  "asynchronous_context_tracking": "async_hooks", "Events": "events", "http/2": "http2",
  "modules:_`node:module`_api": "module", "performance_measurement_apis": "perf_hooks",
  "single_executable_applications": "sea", "test_runner": "test", "tls_(ssl)": "tls",
  "webassembly_system_interface_(wasi)": "wasi", "Process": "process",
};
// The names the docs give some modules in their examples.
const aliases = {
  fsPromises: "fs/promises", dnsPromises: "dns/promises", timersPromises: "timers/promises",
  readlinePromises: "readline/promises", streamPromises: "stream/promises",
  perf_hooks: "perf_hooks", inspectorPromises: "inspector/promises",
};
const titles = { "Global objects": "Globals", "Modules: ECMAScript modules": "ECMAScript modules" };

const namespaces = new Map();
async function namespaceOf(id) {
  if (!namespaces.has(id)) {
    namespaces.set(id, await import("node:" + id).catch(() => null));
  }
  return namespaces.get(id);
}

// The name an entry documents, such as fs.readFile for "`fs.readFile(path, callback)`", or null
// for an event, a constructor or a heading that names no API. Entries in the lists of classes,
// methods and properties name an API with the first quoted name in their title. A section names
// one only when its title is just a quoted name, such as "`process`".
function documentedName(entry, list) {
  const title = entry.textRaw ?? "";
  if (["modules", "miscs", "globals"].includes(list)) {
    const quoted = /^`([A-Za-z_$][\w$]*(\.[A-Za-z_$][\w$]*)*)`$/.exec(title);
    return quoted ? quoted[1] : null;
  }
  const quoted = /`([^`]+)`/.exec(title);
  if (!quoted || quoted[1].startsWith("new ")) {
    return null;
  }
  const name = /^[A-Za-z_$][\w$]*(\.[A-Za-z_$][\w$]*)*/.exec(quoted[1]);
  return name ? name[0] : null;
}

// Finds where a name is reached from in an ES module: a module, import.meta or the global
// object, and the property path from there. Inside a class, a two-part name such as dir.close in
// fs.Dir is a member of the class's prototype. Inside a section about an object, such as
// navigator, a one-part name is a property of that object.
async function resolve(name, pageModule, context) {
  const parts = name.split(".");
  if (parts[0] === "import" && parts[1] === "meta" && parts.length > 2) {
    return { kind: "meta", root: "", path: parts.slice(2), how: "typeof", display: name };
  }
  // Inside a class, a two-part name that starts in lower case, such as hash.digest in
  // crypto.Hash, names a member of an instance, even when the module also exports a function of
  // that name, such as crypto.hash, or a module has that name, such as url.toString in URL. A
  // global of that name, such as console.log in Console, is still the global. A name that
  // starts with the class's own name, such as ECDH.convertKey, is a static member, which the
  // module's namespace finds below.
  if (context?.how === "class" && parts.length === 2 && /^[a-z_$]/.test(parts[0]) &&
    parts[0] !== context.path[context.path.length - 1] && !(parts[0] in globalThis)) {
    return {
      ...context, path: [...context.path, "prototype", parts[1]], how: "in", display: name,
    };
  }
  const moduleId = aliases[parts[0]] ?? (builtins.has(parts[0]) ? parts[0] : null);
  if (moduleId && parts.length > 1 && await namespaceOf(moduleId)) {
    return { kind: "module", root: moduleId, path: parts.slice(1), how: "typeof", display: name };
  }
  if (parts[0] in globalThis) {
    return { kind: "global", root: "", path: parts, how: "typeof", display: name };
  }
  const namespace = pageModule ? await namespaceOf(pageModule) : null;
  if (namespace && parts[0] in namespace) {
    return { kind: "module", root: pageModule, path: parts, how: "typeof", display: name };
  }
  if (context?.how === "class" && parts.length === 2) {
    return {
      ...context, path: [...context.path, "prototype", parts[1]], how: "in", display: name,
    };
  }
  if (context?.how === "object" && parts.length === 1) {
    return {
      ...context, path: [...context.path, parts[0]], how: "typeof",
      display: context.display + "." + parts[0],
    };
  }
  return null;
}

const pages = [
  ...documentation.globals.map(page => ({ page, id: pageModules[page.name] })),
  ...documentation.miscs.map(page => ({ page, id: null })),
  ...documentation.modules.map(page => ({
    page, id: pageModules[page.name] ?? (builtins.has(page.name) ? page.name : null),
  })),
];
const programs = new Map();
// The names left out because the docs mark them deprecated (stability 0), as jsn leaves out
// whatever node deprecates.
const deprecated = new Set();
// The names node's list of deprecated APIs gives a deprecation of their own, such as
// "DEP0175: `util.toUSVString`", unless the deprecation was revoked. A page can document a
// deprecated name without marking it stability 0, so these are left out too.
const listedDeprecations = new Set();
for (const misc of documentation.miscs) {
  if (misc.textRaw !== "Deprecated APIs") {
    continue;
  }
  for (const list of misc.miscs ?? []) {
    for (const deprecation of list.modules ?? []) {
      const listed = /^DEP\d+: `([A-Za-z_$][\w$]*(\.[A-Za-z_$][\w$]*)*)(\(\))?`$/.exec(deprecation.textRaw);
      if (listed && !/Type: (Revoked|Deprecation revoked)/.test(deprecation.desc ?? "")) {
        listedDeprecations.add(listed[1]);
      }
    }
  }
}
for (const { page, id } of pages) {
  if (page.stability === 0) {
    deprecated.add(id ? "node:" + id : page.textRaw);
    continue;
  }
  const category = id ? "node:" + id : titles[page.textRaw] ?? page.textRaw;
  if (!programs.has(category)) {
    programs.set(category, { items: [], names: new Set() });
  }
  const program = programs.get(category);
  const walk = async (section, context) => {
    for (const list of ["modules", "miscs", "globals", "classes", "methods", "properties",
      "classMethods"]) {
      for (const entry of section[list] ?? []) {
        const name = documentedName(entry, list);
        if (entry.stability === 0 || listedDeprecations.has(name)) {
          deprecated.add(name ?? entry.textRaw);
          continue;
        }
        let target = null;
        if (name) {
          target = await resolve(name, id, context);
          if (target && !program.names.has(target.display)) {
            program.names.add(target.display);
            program.items.push([target.display, target.kind, target.root, target.path,
              target.how]);
          }
        }
        let inner = context;
        if (list === "classes") {
          inner = target ? { ...target, how: "class" } : null;
        } else if (target && ["modules", "miscs", "globals"].includes(list)) {
          inner = { ...target, how: "object" };
        }
        await walk(entry, inner);
      }
    }
  };
  if (id && await namespaceOf(id)) {
    program.items.unshift(["import \"node:" + id + "\"", "module", id, [], "typeof"]);
    program.names.add("import \"node:" + id + "\"");
  }
  await walk(page, null);
}

// The features jsn bans, whose checks are taken out of the checklist and counted in removed.tsv
// instead: those that turn source text or other code into code while a program runs, which
// CLAUDE.md bans, as scope.md's "Skipped on purpose" table explains. A feature names whole
// categories, names in a category, or both.
const banned = [
  {
    feature: "`node:vm` and `node:repl`, which compile and run source text",
    categories: ["VM (executing JavaScript)", "node:repl"],
  },
  {
    feature: "`WebAssembly` and `node:wasi`, which compile WebAssembly code while a program runs",
    categories: ["node:wasi"], names: [["Globals", "WebAssembly"]],
  },
  {
    feature: "`module.stripTypeScriptTypes`, which needs a parser for source text in the runtime",
    names: [["node:module", "module.stripTypeScriptTypes"]],
  },
  {
    feature: "`node:ffi` and `process.dlopen`, which load native libraries and call into them, " +
      "which jsn bans",
    categories: ["node:ffi"], names: [["node:process", "process.dlopen"]],
  },
];
// Each program reads every item and prints `<name> <tab> <typeof or true/false>`, or `throws`
// when reading it throws. Its import() calls name their modules with string literals. With
// `probe` set, it is the stub probe of the same items instead, which probeSource describes.
function programSource(items, probe = false) {
  const modules = [...new Set(items.filter(item => item[1] === "module").map(item => item[2]))];
  return `const loaders = {
${modules.map(id => `  ${JSON.stringify(id)}: () => import(${JSON.stringify("node:" + id)}),`)
    .join("\n")}
};
const loaded = new Map();
async function root(kind, id) {
  if (kind === "module") {
    if (!loaded.has(id)) {
      loaded.set(id, loaders[id]().then(value => ({ value }), error => ({ error })));
    }
    const result = await loaded.get(id);
    if (result.error) {
      throw result.error;
    }
    return result.value;
  }
  return kind === "meta" ? import.meta : globalThis;
}
const items = ${JSON.stringify(items, null, 0).replaceAll("],[", "],\n  [")};
${probe ? probeLoop : typeofLoop}`;
}

// The loop of a program that prints the type of each item.
const typeofLoop = `for (const [name, kind, id, path, how] of items) {
  let result;
  try {
    let value = await root(kind, id);
    if (path.length === 0) {
      result = typeof value;
    } else {
      for (const key of path.slice(0, -1)) {
        value = value[key];
      }
      const last = path[path.length - 1];
      result = how === "in" ? String(last in Object(value)) : typeof value[last];
    }
  } catch {
    result = "throws";
  }
  console.log(name + "\\t" + result);
}
globalThis.process?.exit?.(0);
`;

// The loop of a stub probe. A name that exists with node's type can still be a stub: a function
// jsn defines with node's name and length that throws ERR_NOT_IMPLEMENTED whenever it is called,
// such as crypto.generateKeyPair until jsn has asymmetric keys. Such a name must not pass, so
// jsn runs this probe too, and never node. It calls each item that is a function with no
// arguments, and constructs it with none, and prints `STUB <tab> <name>` when either throws an
// error whose code is ERR_NOT_IMPLEMENTED, or gives a promise that rejects with one within a
// moment. A member of a class is called on the class's prototype. jsn's stubs throw before they
// look at their arguments, so a call with none reaches them, and a function that works throws an
// argument error or returns, whatever its arguments. Before each call it prints `TRY <tab>
// <name>`, and it prints `DONE` at the end, so a probe that ends early shows where. It skips the
// few functions that end or copy the program when called with no arguments. It writes through
// the standard output's own write method, kept before any call, since a call such as
// console.group changes what console.log writes.
const probeLoop = `const skip = new Set(["process.exit", "process.abort", "process.reallyExit",
  "cluster.fork"]);
const write = process.stdout.write.bind(process.stdout);
const say = line => write(line + "\\n");
process.on("unhandledRejection", () => {});
process.on("uncaughtException", () => {});
const notImplemented = error => error !== null && typeof error === "object" &&
  error.code === "ERR_NOT_IMPLEMENTED";
async function stubbed(run) {
  try {
    const result = run();
    if (result !== null && typeof result === "object" && typeof result.then === "function") {
      let reason;
      await Promise.race([Promise.resolve(result).then(() => {}, error => { reason = error; }),
        new Promise(resolve => setTimeout(resolve, 20))]);
      return notImplemented(reason);
    }
  } catch (error) {
    return notImplemented(error);
  }
  return false;
}
for (const [name, kind, id, path] of items) {
  if (skip.has(name)) {
    continue;
  }
  let holder;
  let value;
  try {
    value = await root(kind, id);
    for (const key of path) {
      holder = value;
      value = Object(value)[key];
    }
  } catch {
    continue;
  }
  if (typeof value !== "function") {
    continue;
  }
  say("TRY\\t" + name);
  if (await stubbed(() => Reflect.apply(value, holder, [])) ||
    await stubbed(() => Reflect.construct(value, []))) {
    say("STUB\\t" + name);
  }
}
say("DONE");
process.exit(0);
`;

// Takes the banned features' items out of their programs and writes them to one program per
// feature in removed/, which node runs below only to count the names it gives, as for the rest.
const removedItems = banned.map(() => []);
for (const [category, program] of programs) {
  program.items = program.items.filter(item => {
    const index = banned.findIndex(({ categories = [], names = [] }) =>
      categories.includes(category) ||
      names.some(([bannedCategory, bannedName]) =>
        bannedCategory === category && bannedName === item[0]));
    if (index === -1) {
      return true;
    }
    removedItems[index].push(item);
    return false;
  });
}
mkdirSync(join(programsDirectory, "removed"));
mkdirSync(join(programsDirectory, "probes"));
banned.forEach(({ feature }, index) => {
  const file = join(programsDirectory, "removed", String(index + 1).padStart(3, "0"));
  writeFileSync(file + ".js", programSource(removedItems[index]));
  writeFileSync(file + ".feature", feature + "\n");
});

let count = 0;
for (const [category, { items }] of [...programs].sort(([a], [b]) => {
  const rank = name => name === "Globals" ? 0 : name === "ECMAScript modules" ? 1 :
    name.startsWith("node:") ? 2 : 3;
  return rank(a) - rank(b) || a.localeCompare(b);
})) {
  if (items.length === 0) {
    continue;
  }
  count++;
  const file = join(programsDirectory, String(count).padStart(3, "0"));
  writeFileSync(file + ".js", programSource(items));
  writeFileSync(file + ".category", category + "\n");
  writeFileSync(join(programsDirectory, "probes", basename(file) + ".js"),
    programSource(items, true));
}
writeFileSync(join(programsDirectory, "deprecated.count"), deprecated.size + "\n");
console.log("Listed " + programs.size + " docs pages in " + count + " programs, leaving out " +
  deprecated.size + " deprecated ones and names.");
EOF

#
# Runs each program under node, which gives the expected result of each name, and keeps the
# names node can reach: those whose type is not undefined, that do not throw, and whose class
# prototype has them. Adds one `typeof` job for each program.
#
echo "Reading the API with node..."
: > "$jobs_file"
left_out=0
for program in "$programs_directory"/*.js; do
  (cd "$programs_directory" && timeout "$compat_time_limit" node "$(basename "$program")" \
    > "${program%.js}.node" 2> /dev/null < /dev/null) || true
  awk -F '\t' 'NF == 2 && $2 != "undefined" && $2 != "throws" && $2 != "false"' \
    "${program%.js}.node" > "${program%.js}.expected"
  left_out=$((left_out + $(wc -l < "${program%.js}.node") - $(wc -l < "${program%.js}.expected")))
  printf 'typeof\t%s\t-\t%s\t%s\n' "$(cat "${program%.js}.category")" "$program" \
    "${program%.js}.expected" >> "$jobs_file"
done
echo "Left out $left_out documented names that node does not give an ES module."

#
# Runs each banned feature's program under node the same way, and writes to removed.tsv each
# feature with the number of its names node gives, the checks taken out of the checklist.
#
removed_file="$result_directory/removed.tsv"
: > "$removed_file"
for program in "$programs_directory"/removed/*.js; do
  (cd "$programs_directory" && timeout "$compat_time_limit" node "removed/$(basename "$program")" \
    > "${program%.js}.node" 2> /dev/null < /dev/null) || true
  removed_count=$(awk -F '\t' 'NF == 2 && $2 != "undefined" && $2 != "throws" && $2 != "false"' \
    "${program%.js}.node" | wc -l | tr -d ' ')
  printf '%s\t%s\n' "$(cat "${program%.js}.feature")" "$removed_count" >> "$removed_file"
done

#
# Adds one `compare` job for each behaviour check in compat/node, in the category of the folder
# it is in, named by its first line, a `// ` comment.
#
for entry in "$repository_root"/compat/node/*/*.js; do
  [ -f "$entry" ] || continue
  folder=$(basename "$(dirname "$entry")")
  category="node:$folder"
  if [ "$folder" = "globals" ]; then
    category="Globals"
  fi
  name=$(head -n 1 "$entry" | sed 's|^// *||')
  printf 'compare\t%s\t%s\t%s\n' "$category" "$name" "$entry" >> "$jobs_file"
done

compat_run_jobs "$compiler" "$jobs_file" "$results_file" "$result_directory/work"

#
# Runs the stub probe of each program with jsn, never node, and fails every name it finds that
# throws ERR_NOT_IMPLEMENTED, which otherwise passes for having node's name and type. A probe that
# does not reach its end is run again without the name it stopped at, which is listed as left
# unprobed, so one bad call does not hide the rest of its module.
#
echo "Probing the API for stubs that throw ERR_NOT_IMPLEMENTED..."
probes_directory="$programs_directory/probes"
cp "$programs_directory/package.json" "$probes_directory/package.json"
stubs_file="$result_directory/stubs.tsv"
unprobed_file="$result_directory/unprobed.tsv"
: > "$stubs_file"
: > "$unprobed_file"
run_probe() {
  local probe=$1 category skips="" attempt output stopped
  category=$(cat "${probe%/probes/*}/$(basename "${probe%.js}").category")
  output="${probe%.js}.out"
  for attempt in 1 2 3 4 5; do
    (cd "$(dirname "$probe")" &&
      timeout "$compat_time_limit" "$compat_compiler" "$(basename "$probe")" "${probe%.js}.bin" \
      > /dev/null 2>&1 &&
      timeout "$compat_time_limit" "${probe%.js}.bin" > "$output" 2> /dev/null < /dev/null) || true
    if grep -qx 'DONE' "$output" 2> /dev/null || [ ! -s "$output" ]; then
      break
    fi
    stopped=$(grep '^TRY' "$output" | tail -n 1 | cut -f 2)
    printf '%s\t%s\n' "$category" "$stopped"
    # Written to a new file, since the `sed -i` of macOS and that of GNU take different arguments.
    sed "s|^const skip = new Set(\[|const skip = new Set([\"$stopped\", |" "$probe" > "$probe.part"
    mv "$probe.part" "$probe"
    if [ "$attempt" -eq 5 ]; then
      : > "$output"
    fi
  done > "${probe%.js}.unprobed"
  if ! grep -qx 'DONE' "$output" 2> /dev/null; then
    printf '%s\t%s\n' "$category" "the whole module: its probe did not run" >> \
      "${probe%.js}.unprobed"
  fi
  grep '^STUB' "$output" 2> /dev/null | cut -f 2 | sed "s|^|$category\t|" > "${probe%.js}.stubs" ||
    true
  rm -f "${probe%.js}.bin"
}
export -f run_probe
export compat_compiler="$compiler" compat_time_limit
find "$probes_directory" -maxdepth 1 -name '[0-9]*.js' -print0 |
  xargs -0 -n 1 -P "$(getconf _NPROCESSORS_ONLN)" bash -c 'run_probe "$1"' _
cat "$probes_directory"/*.stubs > "$stubs_file" 2> /dev/null || true
cat "$probes_directory"/*.unprobed > "$unprobed_file" 2> /dev/null || true
awk -F '\t' -v OFS='\t' '
  NR == FNR { stub[$1 "\t" $2] = 1; next }
  $3 == "PASS" && ($5 "\t" $6) in stub {
    $3 = "FAIL"
    $7 = "a stub: jsn gives it with node'"'"'s name and type, but it throws ERR_NOT_IMPLEMENTED"
  }
  { print }' "$stubs_file" "$results_file" > "$results_file.part"
mv "$results_file.part" "$results_file"
stub_count=$(wc -l < "$stubs_file" | tr -d ' ')
echo "Found $stub_count stubs that throw ERR_NOT_IMPLEMENTED, now counted as failures."
if [ -s "$unprobed_file" ]; then
  echo "These names stopped their probe, so they were not probed:"
  sed 's/^/  /' "$unprobed_file"
fi

docs_url="https://nodejs.org/docs/$node_version/api/"
repository_url=$(compat_repository_url compat/node)
description="The checks are every module, class, method and property that the"
description+=" [Node.js $node_version API documentation]($docs_url) names and that an ES module can"
description+=" reach in node, each checked to exist with the same type as in node, and the"
description+=" behaviour checks in [compat/node]($repository_url), whose output and exit code must"
description+=" match node's. $left_out documented names that node itself does not give an ES"
description+=" module, such as \`require\`, are left out, and so are the $(cat "$programs_directory/deprecated.count")"
description+=" modules and names the documentation marks deprecated, such as \`node:punycode\`,"
description+=" because jsn leaves out what node deprecates. The checks of $(awk -F '\t' '{ total += $2 } END { print total + 0 }' "$removed_file")"
description+=" names that need code made while a program runs, which jsn bans, such as \`node:vm\`,"
description+=" are taken out too, as [scope.md]($(compat_repository_url docs/scope.md)) explains."
description+=" A name passes only when it works: $stub_count names that jsn gives with node's name"
description+=" and type but that throw \`ERR_NOT_IMPLEMENTED\` when called, such as"
description+=" \`crypto.generateKeyPair\` before jsn had asymmetric keys, fail, as a probe that"
description+=" calls each function with no arguments in jsn finds."
compat_write_checklist "Node.js compatibility" "$description" "$results_file"
