//
// Runs queries over the connection driver.js makes. It awaits nothing itself, but it imports a
// module that does, so it runs only after driver.js finishes.
//

import { connection } from "./driver.js"
import { log } from "./log.js"

log(`database: runs once the driver is ready, with the ${connection.name}`)

//
// Runs the query on the simulated connection and returns a description of the result.
//
export function query(text) {
  return `${text} ran on the ${connection.name}`
}
