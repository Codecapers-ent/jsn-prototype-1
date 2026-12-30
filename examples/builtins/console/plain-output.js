// A program of plain console output: only console.log, info, warn, error and debug of literals
// with no `%`. jsn leaves out the prototypes of the primitives and the JSON the console's %j
// writes for such a program (docs/tree-shaking.md), and it must print exactly what node prints.
"use strict";
console.log("Hello, world!");
console.info("numbers", 1, 2.5, 0, 1e21);
console.warn("booleans", true, false, null);
console.error("to standard error");
console.debug("debug", 0);
console.log();
