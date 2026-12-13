//
// Loads settings at its top level with an await of eight ticks, so the modules that do not
// import it run while it waits.
//

import { waitTicks } from "./ticks.js"

console.log("config: starts and waits for its settings")
await waitTicks(8)

//
// The settings every importer reads, set only once the await above finishes.
//
export const settings = {
  mode: "production",
}

console.log("config: finished")
