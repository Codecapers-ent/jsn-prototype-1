import { DatabaseSync, constants } from "node:sqlite";

const db = new DatabaseSync(":memory:");
db.exec("CREATE TABLE t(a)");
const seen = [];
console.log(
  db.setAuthorizer((action, arg1, arg2, dbName) => {
    seen.push([action, arg1, arg2, dbName]);
    return constants.SQLITE_OK;
  }),
);
db.prepare("SELECT a FROM t");
console.log(seen);
db.setAuthorizer(() => constants.SQLITE_DENY);
try {
  db.prepare("SELECT a FROM t");
} catch (error) {
  console.log(error.code, error.errcode, error.message);
}
db.setAuthorizer(null);
console.log(db.prepare("SELECT 1 AS v").get().v);
console.log(db.enableDefensive(true));
try {
  db.enableLoadExtension(true);
} catch (error) {
  console.log(error.code, error.message);
}
try {
  db.loadExtension("missing.so");
} catch (error) {
  console.log(error.code, error.message);
}
db.close();

const ddl = new DatabaseSync(":memory:");
const ddlSeen = [];
ddl.setAuthorizer((action, arg1, arg2, dbName) => {
  ddlSeen.push([action, arg1, arg2, dbName]);
  return constants.SQLITE_OK;
});
ddl.exec("CREATE TABLE t(a INTEGER PRIMARY KEY, b)");
ddl.exec("CREATE INDEX i ON t(b)");
ddl.exec("DROP INDEX i");
ddl.exec("DROP TABLE t");
console.log(ddlSeen);
ddl.setAuthorizer((action) =>
  action === constants.SQLITE_INSERT ? constants.SQLITE_DENY : constants.SQLITE_OK,
);
try {
  ddl.exec("CREATE TABLE u(a)");
} catch (error) {
  console.log(error.code, error.errcode, error.message);
}
ddl.close();
