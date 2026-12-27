// Behaviour: bun:sqlite, transactions, strict parameters and errors
//
// Commits, rolls back, and copies a database through its bytes.
//

import { constants, Database, SQLiteError } from "bun:sqlite"

const database = new Database(":memory:", { strict: true, safeIntegers: true })
database.run("create table numbers (n integer unique)")
const add = database.query("insert into numbers values ($n)")
const addAll = database.transaction(numbers => {
  for (const n of numbers) {
    add.run({ n })
  }
  return numbers.length
})
console.log(addAll([1, 2]), database.inTransaction)
try {
  addAll.immediate([3, 1])
} catch (error) {
  console.log(error instanceof SQLiteError, error.code, error.errno)
}
console.log(database.query("select n from numbers order by n").all().map(row => typeof row.n + row.n).join())
try {
  add.run({})
} catch (error) {
  console.log(error.constructor.name)
}
const copy = Database.deserialize(database.serialize())
console.log(copy.query("select count(*) as total from numbers").get().total)
console.log(constants.SQLITE_OPEN_READONLY)
copy.close()
database.close()
