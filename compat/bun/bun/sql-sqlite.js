// Behaviour: Bun.SQL over SQLite, with queries and transactions
//
// Runs tagged queries, helpers, a transaction that rolls back, and an error.
//

const sql = new Bun.SQL("sqlite://:memory:")
await sql`create table users (id integer primary key, name text)`
await sql`insert into users ${sql([{ id: 1, name: "a" }, { id: 2, name: "b" }])}`
const rows = await sql`select * from users where id in ${sql([1, 2])} order by id`
console.log(rows.count, rows.command, JSON.stringify(rows))
console.log(JSON.stringify(await sql`select name, id from users`.values()))
await sql.begin(async transaction => {
  await transaction`insert into users values (3, 'c')`
  throw new Error("undo")
}).catch(error => console.log(error.message))
console.log(JSON.stringify(await sql`select count(*) as total from users`))
await sql`select * from missing`.catch(error =>
  console.log(error.name, error.code, error instanceof Bun.SQL.SQLiteError))
console.log(JSON.stringify(await sql.unsafe("select ? as value", [5])))
await sql.close()
