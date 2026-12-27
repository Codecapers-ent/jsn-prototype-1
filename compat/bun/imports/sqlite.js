// Behaviour: importing a SQLite database
//
// An import with { type: "sqlite" } gives an open Database.
//

import { Database } from "bun:sqlite"
import database from "./data/items.db" with { type: "sqlite" }

console.log(database instanceof Database, JSON.stringify(database.query("select * from items").all()))
