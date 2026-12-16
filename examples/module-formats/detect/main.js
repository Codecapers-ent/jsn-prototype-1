// A .js file whose package.json has no "type": node reads it as CommonJS, since it has no
// import or export, and reads a .js file with import or export as an ES module.
const { shout } = require("./module-syntax.js");
const plain = require("./plain.js");
console.log(shout("detected"), plain.kind, typeof module, typeof exports);
