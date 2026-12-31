//
// Requires with names worked out as the program runs that name packages, files and folders, found as
// node's require finds them, through the "exports", "imports" and "main" fields of a package.json.
// Each module that loads is in the program because a literal require names it too.
//
const path = require("node:path");
require("toolbox");
require("toolbox/tools/hammer");
require("plain-main");
require("plain-main/other");
require("@scope/kit");
require("index-only");
require("#inside");
require("#lib/helper");
require("./lib/plain");
require("./lib/data");
require("./lib/folder");
require("./other/node_modules/elsewhere");

//
// Returns `text` without the folder the program is in, with `/` between folders on every system.
//
function shown(text) {
  return String(text).replaceAll(__dirname, "...").replaceAll("\\", "/");
}

//
// Prints what `load` gives, or its error.
//
function report(name, load) {
  try {
    const value = load();
    console.log(`${name}: ${shown(typeof value === "string" ? value : Object.keys(value)[0])}`);
  } catch (error) {
    console.log(`${name}: ${error.name} ${error.code}: ${shown(error.message)}`);
    if (error.requireStack !== undefined) console.log(`  required from ${error.requireStack.map(shown)}`);
    if (error.path !== undefined) console.log(`  the path is ${shown(error.path)}`);
  }
}

const names = [
  "toolbox",
  "toolbox/tools/hammer",
  "plain-main",
  "plain-main/other",
  "plain-main/other.js",
  "@scope/kit",
  "index-only",
  "index-only/index",
  "#inside",
  "#lib/helper",
  "#toolbox",
  "computed-requires/own",
  "./lib/plain",
  "./lib/plain.js",
  "./lib/data",
  "./lib/folder",
  "./lib/folder/",
  "./lib/../lib/plain",
  path.join(__dirname, "lib", "plain"),
  "path",
  "node:path",
  "toolbox/lib/index.js",
  "toolbox/gone",
  "toolbox/outside",
  "computed-requires",
  "#missing",
  "#",
  "missing-package",
  "@scope",
  "./lib/missing",
  "./lib",
  "node:missing",
  "file:///nowhere.js",
];
for (const name of names) {
  report(`require(${shown(name)})`, () => require(name));
}
for (const name of names) {
  report(`require.resolve(${shown(name)})`, () => require.resolve(name));
}

const other = path.join(__dirname, "other");
for (const [name, options] of [
  ["elsewhere", { paths: [other] }],
  ["elsewhere", { paths: [path.join(other, "deeper", "still")] }],
  ["elsewhere", { paths: [__dirname, other] }],
  ["elsewhere", { paths: [] }],
  ["elsewhere", {}],
  ["elsewhere", undefined],
  ["elsewhere", null],
  ["./plain", { paths: [path.join(__dirname, "lib")] }],
  ["./plain", { paths: [other, path.join(__dirname, "lib")] }],
  ["./plain", { paths: ["lib"] }],
  ["toolbox/tools/hammer", { paths: [__dirname] }],
  ["toolbox", { paths: [other] }],
  ["path", { paths: [other] }],
  ["node:path", { paths: "text" }],
  ["toolbox", { paths: "text" }],
  ["toolbox", { paths: null }],
  ["toolbox", { paths: 5 }],
  ["toolbox", { paths: [5] }],
  ["./plain", { paths: [5] }],
  [".toolbox", { paths: [__dirname] }],
]) {
  report(`require.resolve(${name}, ${shown(JSON.stringify(options))})`, () => require.resolve(name, options));
}
for (const name of ["", 5, undefined]) {
  report(`require.resolve(${JSON.stringify(name)})`, () => require.resolve(name));
}
console.log(`${require.resolve.name} takes ${require.resolve.length} arguments`);

// The module object's own require, and one made for a file elsewhere, find names the same way.
report("module.require", () => module.require(names[1]));
const { createRequire } = require("module");
const requireFromOther = createRequire(path.join(other, "file.js"));
report("a created require", () => requireFromOther("elsewhere"));
report("a created require of a package above", () => requireFromOther("toolbox/tools/hammer"));

// What createRequire takes: a file URL, as text or an object, a path, and a folder with a separator at
// its end.
const { pathToFileURL } = require("node:url");
for (const [name, filename] of [
  ["a URL", pathToFileURL(path.join(other, "file.js"))],
  ["a URL's text with a query", `${pathToFileURL(path.join(other, "a b.js"))}?query`],
  ["a folder's URL", `${pathToFileURL(other)}/`],
  ["a folder", other + path.sep],
  ["a folder with no separator", other],
  ["a relative path", "./file.js"],
  ["a URL with another scheme", "https://example.com/file.js"],
  ["an encoded separator", `${pathToFileURL(other)}%2Ffile.js`],
  ["a number", 5],
  ["an object with an href", { href: `${pathToFileURL(other)}/file.js` }],
  ["nothing", undefined],
]) {
  report(`createRequire of ${name}`, () => createRequire(filename)("elsewhere"));
  report(`resolve.paths from ${name}`, () => createRequire(filename).resolve.paths("./a")[0]);
}
console.log(module.paths.slice(0, 2).map(shown));
