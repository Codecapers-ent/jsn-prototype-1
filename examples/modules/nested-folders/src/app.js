//
// Builds the list of users and prints it through the views.
//

import { User } from "./models/user.js"
import { printTable } from "./views/table.js"
import { separator } from "../config.js"

console.log("app.js runs")

//
// Prints the table of the example users.
//
export function runApp() {
  printTable([new User("ada", "admin"), new User("grace", "editor"), new User("edsger", "viewer")])
  console.log(`the separator from config.js is "${separator}"`)
}
