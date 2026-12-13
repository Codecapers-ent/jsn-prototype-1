//
// Connects to a simulated database at its top level with an await of two ticks, so database.js,
// which imports it, runs only after the connection is made.
//

import { log } from "./log.js"
import { waitTicks } from "./ticks.js"

log("driver: starts connecting")
await waitTicks(2)

//
// The simulated connection, ready once the await above finishes.
//
export const connection = {
  name: "simulated connection",
}

log("driver: connected")
