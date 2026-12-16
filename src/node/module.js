// node:module: the Module class of CommonJS modules, createRequire, builtinModules and isBuiltin,
// from jsn's CommonJS loader (src/node/internal/commonjs.js). See docs/module-formats.md.

import {
  Module,
  builtinModules,
  createRequire,
  isBuiltin,
} from "node:internal/commonjs";

Module.Module = Module;
Module.createRequire = createRequire;
Module.isBuiltin = isBuiltin;

export default Module;
export { Module, builtinModules, createRequire, isBuiltin };
