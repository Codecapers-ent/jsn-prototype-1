// Named imports and exports, with renaming on both sides
//
// Imports declarations exported by name, under their own names and under new ones.
//

import { answer, greet, Point as P, renamedInside } from "./lib.js"

console.log(answer, greet("module"), new P(1, 2).sum(), renamedInside)
