import { DatabaseSync } from "node:sqlite";

const db = new DatabaseSync(":memory:");
db.function("double_it", (value) => value * 2);
console.log(db.prepare("SELECT double_it(21) AS v").get().v);
db.function("add_all", { varargs: true }, (...values) => values.reduce((sum, v) => sum + v, 0));
console.log(db.prepare("SELECT add_all(1, 2, 3, 4) AS v").get().v);
db.function("kind_of", (value) => (value === null ? "null" : typeof value));
console.log(db.prepare("SELECT kind_of(NULL) AS a, kind_of(1) AS b, kind_of('x') AS c").get());
db.aggregate("total", {
  start: 0,
  step: (acc, value) => acc + value,
  result: (acc) => acc * 10,
});
console.log(db.prepare("SELECT total(a) AS v FROM (SELECT 1 AS a UNION SELECT 2)").get().v);
db.aggregate("count_rows", { start: () => 100, step: (acc) => acc + 1 });
db.exec("CREATE TABLE t(a); INSERT INTO t VALUES (1), (2), (3)");
console.log(db.prepare("SELECT count_rows() AS v FROM t").get().v);
db.function("boom", () => {
  throw new RangeError("kaboom");
});
try {
  db.prepare("SELECT boom() AS v").get();
} catch (error) {
  console.log(error.constructor.name, error.message);
}
const store = db.createTagStore();
console.log(store.get`SELECT ${41 + 1} AS v`.v);
console.log(store.all`SELECT ${1} AS v UNION SELECT ${2}`.map((row) => row.v));
console.log(store.run`INSERT INTO t VALUES (${4})`.changes);
console.log(store.capacity, store.size, store.db === db);
store.clear();
console.log(store.size);
db.close();
