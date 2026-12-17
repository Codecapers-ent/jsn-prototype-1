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
