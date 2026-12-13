//
// Prints users as table rows. It reaches the helpers by a path through models/, which names the
// same util/index.js that models/user.js already imported.
//

import { joinFields } from "../models/../util/index.js"
import { User } from "../models/user.js"

console.log("views/table.js runs")

//
// Prints one row for each user.
//
export function printTable(users) {
  for (const user of users) {
    if (!(user instanceof User)) {
      throw new TypeError("printTable takes users only")
    }
    console.log(joinFields([user.paddedName(), user.role]))
  }
}
