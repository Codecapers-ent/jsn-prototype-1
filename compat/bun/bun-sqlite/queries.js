// Behaviour: bun:sqlite, tables, parameters and results
//
// Runs statements with each kind of parameter and reads rows, values and changes.
//

import { Database } from "bun:sqlite"

const show = value => console.log(JSON.stringify(value))
const database = new Database(":memory:")
database.run("create table items (id integer primary key, name text, data blob)")
const insert = database.prepare("insert into items (name, data) values ($name, $data)")
show(insert.run({ $name: "a", $data: new Uint8Array([1, 2]) }))
show(database.run("insert into items (name) values (?), (?)", ["b", "c"]))
const query = database.query("select id, name from items where id > ?")
show([query.all(1), query.get(2), query.values(1), query.get(9)])
show([query.columnNames, query.paramsCount, query.toString()])
for (const row of database.query("select name from items").iterate()) {
  console.log(row.name)
}
console.log(database.query("select data from items").get().data.join())
class Item {
  get upper() {
    return this.name.toUpperCase()
  }
}
console.log(database.query("select name from items").as(Item).get().upper)
database.close()
