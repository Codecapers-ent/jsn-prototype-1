//
// Defines users. It imports the helpers through a path that goes up into src and back down.
//

import { padRight } from "../util/index.js"

console.log("models/user.js runs")

//
// A user with a name and a role.
//
export class User {
  //
  // Stores the name and the role.
  //
  constructor(name, role) {
    this.name = name
    this.role = role
  }

  //
  // Returns the name padded to ten characters, for table rows.
  //
  paddedName() {
    return padRight(this.name, 10)
  }
}
