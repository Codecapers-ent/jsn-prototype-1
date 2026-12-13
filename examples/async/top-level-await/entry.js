//
// Imports a graph of modules where some await at their top level, and prints the order they run
// in. A module that awaits lets the modules that do not depend on it run while it waits, and a
// module runs only after every module it imports has finished, so the entry module runs last. The
// entry module then awaits at its own top level too.
//

import { settings } from "./lib/config.js"
import "./lib/plain.js"
import { query } from "./lib/database.js"

console.log("entry: runs after every import has finished")
console.log(`entry: settings has mode ${settings.mode}`)
console.log(`entry: ${query("SELECT 1")}`)

const answer = await new Promise((resolve) => {
  setTimeout(() => {
    resolve(42)
  }, 10)
})
console.log(`entry: awaited ${answer} at the top level`)

const late = await import("./lib/late.js")
console.log(`entry: the dynamically imported module exported ${late.message}`)

for (const step of ["one", "two"]) {
  await null
  console.log(`entry: awaited inside a loop at the top level, step ${step}`)
}
console.log("entry: done")
