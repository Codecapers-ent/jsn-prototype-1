// The native built-in modules: node:module, node:path/posix, node:path/win32, node:timers and
// node:util/types are implemented in Zig in the runtime, and the Buffer global is defined by a
// native module too. Each gives the same values as the module it assembles its exports from.
import Module, { builtinModules, createRequire, isBuiltin } from "node:module";
import path from "node:path";
import posix, { sep as posixSep } from "node:path/posix";
import win32, { sep as win32Sep } from "node:path/win32";
import timers from "node:timers";
import types, { isMap } from "node:util/types";
import { Buffer as ModuleBuffer } from "node:buffer";

console.log(Module.Module === Module, Module.createRequire === createRequire);
console.log(Module.isBuiltin === isBuiltin, isBuiltin("node:path"), isBuiltin("path"));
console.log(builtinModules.includes("node:path"), builtinModules.includes("node:timers"));
console.log(typeof createRequire(import.meta.url));
console.log(posix === path.posix, win32 === path.win32, posixSep, win32Sep);
console.log(posix.join("a", "b"), win32.join("a", "b"));
console.log(Object.keys(timers).join(" "));
console.log(timers.setTimeout === globalThis.setTimeout);
console.log(isMap(new Map()), types.isMap === isMap, types.isDate(new Date(0)));
console.log(Buffer === ModuleBuffer);
const descriptor = Object.getOwnPropertyDescriptor(globalThis, "Buffer");
console.log(descriptor.enumerable, descriptor.configurable);
const required = createRequire(import.meta.url)("node:path/posix");
console.log(required === posix, required.sep);
const loaded = await import("node:util/types");
console.log(loaded.default === types, loaded.isMap === isMap);

// The source map settings: node:module keeps them as a frozen object, which
// process.sourceMapsEnabled and process.setSourceMapsEnabled read and set too.
const { getSourceMapsSupport, setSourceMapsSupport } = await import("node:module");
console.log(Module.getSourceMapsSupport === getSourceMapsSupport, getSourceMapsSupport());
for (const settings of [[1], [true, 5], [true, { nodeModules: 1 }]]) {
  try {
    setSourceMapsSupport(...settings);
  } catch (error) {
    console.log(error.code, error.message);
  }
}
setSourceMapsSupport(true, { nodeModules: true });
console.log(getSourceMapsSupport(), process.sourceMapsEnabled, Object.isFrozen(getSourceMapsSupport()));
process.setSourceMapsEnabled(false);
console.log(getSourceMapsSupport(), process.sourceMapsEnabled);

// syncBuiltinESMExports brings each built-in module's named exports up to date with its
// default object: a replaced property reaches the named import, and a deleted one leaves
// it undefined.
const querystring = await import("node:querystring");
const { escape, unescape } = querystring.default;
querystring.default.escape = "replaced";
delete querystring.default.unescape;
console.log(querystring.escape === escape, typeof querystring.unescape);
Module.syncBuiltinESMExports();
console.log(querystring.escape, typeof querystring.unescape, Module.syncBuiltinESMExports.length);
querystring.default.escape = escape;
querystring.default.unescape = unescape;
Module.syncBuiltinESMExports();
console.log(querystring.escape === escape, querystring.unescape === unescape);

// SourceMap decodes a source map's mappings and finds the original position of a
// generated one; findSourceMap finds no map for a module that has none.
const { SourceMap, findSourceMap } = await import("node:module");
const map = new SourceMap(
  {
    version: 3,
    sources: ["a.js", "b.js"],
    names: ["foo", "bar"],
    mappings: "AAAA,SAASA;;IACC,CAAC,EAAE;ACAH,GAAGC",
  },
  { lineLengths: [10, 0, 20] },
);
console.log(map.payload.sources, map.lineLengths);
console.log(map.findEntry(0, 9), map.findEntry(3, 3), map.findEntry(-1, 0));
console.log(map.findOrigin(1, 10), map.findOrigin(4, 1), map.findOrigin(0, 0));
console.log(findSourceMap(import.meta.filename), Module.SourceMap === SourceMap);
try {
  new SourceMap(5);
} catch (error) {
  console.log(error.code, error.message);
}
