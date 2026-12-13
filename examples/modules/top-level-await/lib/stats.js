//
// Counts the records of database.js and awaits a timer of its own, so its importer waits for both
// awaits.
//

import { records } from "./database.js"

console.log("stats.js starts after database.js")

//
// The number of records, set after this module's own await.
//
export const recordCount = await new Promise((resolve) => {
  setTimeout(() => {
    resolve(records.length)
  }, 20)
})

console.log("stats.js finished its own await")
