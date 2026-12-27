// Behaviour: the bun module's exports are the Bun global's members
//
// Imports names from "bun" and compares each with the global.
//

import bun, { file, serve, spawn, sleep, version, SQL, $ } from "bun"

console.log(bun === Bun, file === Bun.file, serve === Bun.serve, spawn === Bun.spawn, sleep === Bun.sleep)
console.log(version === Bun.version, SQL === Bun.SQL, $ === Bun.$)
