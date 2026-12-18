import { DatabaseSync } from "node:sqlite";

const closed = new DatabaseSync(":memory:", { open: false });
console.log(closed.isOpen);
closed.open();
console.log(closed.isOpen, closed.location());
closed.close();

const db = new DatabaseSync("", { readBigInts: true });
db.exec("CREATE TABLE t(a)");
db.prepare("INSERT INTO t VALUES (?)").run(5n);
const row = db.prepare("SELECT a FROM t").get();
console.log(row.a, typeof row.a);
console.log(db.location());
db.close();

const bare = new DatabaseSync(":memory:");
const statement = bare.prepare("SELECT $a AS v");
statement.setAllowBareNamedParameters(false);
try {
  console.log(statement.get({ a: 1 }));
} catch (error) {
  console.log(error.code, error.message);
}
console.log(statement.get({ $a: 2 }).v);
statement.setAllowUnknownNamedParameters(true);
console.log(statement.get({ $a: 3, $b: 4 }).v);
console.log(Object.keys(bare.limits).length, bare.limits.length);
bare.limits.column = 10;
console.log(bare.limits.column);
try {
  bare.limits.column = -1;
} catch (error) {
  console.log(error.constructor.name, error.code, error.message);
}
bare.close();
