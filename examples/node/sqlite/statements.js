import { DatabaseSync } from "node:sqlite";

const db = new DatabaseSync(":memory:");
db.exec("CREATE TABLE t(a, b)");
const named = db.prepare("INSERT INTO t VALUES ($a, :b)");
console.log(named.run({ $a: 1, ":b": "one" }).changes);
console.log(named.run({ a: 2, b: "two" }).changes);
console.log(db.prepare("SELECT a, b FROM t ORDER BY a").all().map((row) => row.a + row.b));
const missing = db.prepare("SELECT ? AS x, ? AS y");
console.log(missing.get(10));
const arrays = db.prepare("SELECT 1 AS x, 2 AS y");
arrays.setReturnArrays(true);
console.log(arrays.get(), arrays.all());
db.exec("CREATE TABLE big(a)");
db.prepare("INSERT INTO big VALUES (?)").run(9007199254740993n);
const big = db.prepare("SELECT a FROM big");
try {
  big.get();
} catch (error) {
  console.log(error.code, error.message);
}
big.setReadBigInts(true);
console.log(big.get().a, typeof big.get().a);
const counted = db.prepare("SELECT a FROM t");
counted.all();
console.log(counted.stat("run") > 0, counted.stat("sort"));
counted.resetStats();
console.log(counted.stat("run"));
console.log(counted.sourceSQL);
const expanded = db.prepare("SELECT ? AS v");
expanded.get("hi");
console.log(expanded.expandedSQL);
try {
  db.prepare("SELECT $a AS v").get({ $a: 1, $b: 2 });
} catch (error) {
  console.log(error.code, error.message);
}
db.close();
