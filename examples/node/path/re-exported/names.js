// Exports node:path's join under another name, for main.js, which imports it by that name
// alone: jsn keeps join's code because this module exports it from node:path by its own name
// (docs/tree-shaking.md).
export { join as joinPaths } from "node:path";
