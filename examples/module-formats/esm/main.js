// An ES module program that imports CommonJS modules, by default and by name, JSON, and makes a
// require of its own with createRequire.
import legacy, { greet, version } from "./legacy.cjs";
import * as namespace from "./legacy.cjs";
import compiled from "./compiled.cjs";
import { helper } from "./compiled.cjs";
import data from "./data.json" with { type: "json" };
import { createRequire, isBuiltin, builtinModules } from "node:module";
import path from "node:path";

console.log(greet("jsn"), version, legacy.version === version);
console.log("namespace", Object.keys(namespace).sort(), namespace["module.exports"] === legacy);
console.log("compiled", typeof compiled, compiled.helper === helper, helper());
console.log("data", data.items.join(","));
const require = createRequire(import.meta.url);
console.log("require", require("./legacy.cjs") === legacy, require("./data.json") === data);
console.log("plain", require("./plain.cjs").answer);
console.log("builtin", isBuiltin("node:path"), isBuiltin("fs/promises"), isBuiltin("nothing"), builtinModules.includes("path"));
console.log("meta", path.basename(import.meta.filename), path.basename(import.meta.dirname), import.meta.url.startsWith("file:///"));
