import { DatabaseSync, constants } from "node:sqlite";

const db = new DatabaseSync(":memory:");
console.log(db.isOpen, db.isTransaction, db.location());
db.exec("CREATE TABLE users(id INTEGER PRIMARY KEY, name TEXT, score REAL, data BLOB)");
const insert = db.prepare("INSERT INTO users(name, score, data) VALUES (?, ?, ?)");
console.log(insert.run("alice", 1.5, new Uint8Array([1, 2, 255])));
console.log(insert.run("bob", 2, null));
const query = db.prepare("SELECT id, name, score, data FROM users ORDER BY id");
for (const row of query.all()) {
  console.log(row.id, row.name, row.score, row.data === null ? null : [...row.data]);
}
console.log(query.get().name, Object.getPrototypeOf(query.get()));
console.log(query.columns().map((column) => column.name + ":" + column.type).join(","));
console.log([...db.prepare("SELECT name FROM users ORDER BY id").iterate()].map((row) => row.name));
console.log(constants.SQLITE_OK, constants.SQLITE_INSERT, constants.SQLITE_CHANGESET_OMIT);
console.log(db.limits.column, db.limits.variableNumber);
db.close();
console.log(db.isOpen);
