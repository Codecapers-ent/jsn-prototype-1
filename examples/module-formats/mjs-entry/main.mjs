// An .mjs entry is an ES module whatever its package.json says; it imports a .cjs module and a
// .js module that its package.json makes CommonJS.
import cjs from "./helper.cjs";
import js from "./helper.js";
console.log(cjs, js, typeof require);
