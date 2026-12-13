//
// Imports two modules that both import a module with top-level await, plus one that imports
// nothing. The awaited module runs once, its importers wait for it in the order this module
// imports them, and this module runs after all of them. A module whose top-level await rejects
// makes its import() reject.
//

import { userNames } from "./lib/users.js"
import { recordCount } from "./lib/stats.js"
import "./lib/independent.js"

console.log(`top-level-await.js runs: ${userNames().join(", ")} (${recordCount} records)`)

try {
  await import("./lib/failing.js")
} catch (error) {
  console.log(`import() of failing.js rejected: ${error.message}`)
}
