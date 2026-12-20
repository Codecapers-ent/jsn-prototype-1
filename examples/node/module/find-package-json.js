// module.findPackageJSON: the package.json that governs a relative, absolute or URL
// specifier, the nearest one above the file it resolves to, and the one of the package a
// bare specifier names, found in the nearest node_modules folder, with the package itself
// answering for its own name. The fixtures are in the find-package-json folder; paths are
// printed relative to this file's folder, which the example runs from, with forward
// slashes, so the output is the same wherever and on whatever system the example runs.
import Module, { findPackageJSON } from "node:module";
import path from "node:path";
import { pathToFileURL } from "node:url";

const here = process.cwd();
const fixture = path.join(here, "find-package-json");
const base = pathToFileURL(path.join(fixture, "main.js"));
const appBase = new URL("./app/src/entry.cjs", base);

function shown(text) {
  return String(text).split(here).join("<here>").split(path.sep).join("/");
}

function find(...args) {
  try {
    const found = findPackageJSON(...args);
    console.log(typeof found === "string" ? path.relative(here, found).split(path.sep).join("/") : found);
  } catch (error) {
    console.log(error.name, error.code, shown(error.message));
  }
}

console.log(Module.findPackageJSON === findPackageJSON, findPackageJSON.name, findPackageJSON.length);
find("./index.cjs", base);
find("./app/src/entry.cjs", base);
find("./folder", base);
find("./folder/", base);
find("./index.cjs", base.href);
find("./src/entry.cjs", path.join(fixture, "app", "package.json"));
find(new URL("./app/src/entry.cjs", base));
find(pathToFileURL(path.join(here, "find-package-json.js")).href);
find("dep", base);
find("dep/lib/main.cjs", base);
find("dep", appBase);
find("@scope/tool", base);
find("fixture-root", base);
find("fixture-root/sub", base);
find("./missing.cjs", base);
find("missing-package", base);
find(".hidden", base);
find("@scope", base);
find("%41", base);
find("node:fs", base);
find("data:text/javascript,0", base);
find("./x.cjs");
find("x");
find();
find(Symbol("s"), base);
find("./index.cjs", 42);
find("./index.cjs", "not a url");
