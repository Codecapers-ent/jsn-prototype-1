//
// Reads users from database.js. It runs only after the await in database.js finishes.
//

import { records } from "./database.js"

console.log(`users.js runs with ${records.length} records`)

//
// Returns the user names in upper case.
//
export function userNames() {
  return records.map((name) => name.toUpperCase())
}
