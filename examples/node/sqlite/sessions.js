import { DatabaseSync, constants } from "node:sqlite";

const source = new DatabaseSync(":memory:");
source.exec("CREATE TABLE t(a INTEGER PRIMARY KEY, b)");
source.exec("INSERT INTO t VALUES (1, 'one'), (2, 'two')");
const session = source.createSession();
source.exec("UPDATE t SET b = 'uno' WHERE a = 1");
source.exec("DELETE FROM t WHERE a = 2");
source.exec("INSERT INTO t VALUES (3, 'three')");
const changeset = session.changeset();
console.log(changeset instanceof Uint8Array, changeset.length > 0);
console.log(session.patchset().length > 0);
session.close();

const target = new DatabaseSync(":memory:");
target.exec("CREATE TABLE t(a INTEGER PRIMARY KEY, b)");
target.exec("INSERT INTO t VALUES (1, 'one'), (2, 'two')");
console.log(target.applyChangeset(changeset));
console.log(target.prepare("SELECT a, b FROM t ORDER BY a").all());
console.log(target.applyChangeset(changeset));
const conflicts = [];
console.log(
  target.applyChangeset(changeset, {
    onConflict: (type) => {
      conflicts.push(type);
      return constants.SQLITE_CHANGESET_OMIT;
    },
  }),
  conflicts.length > 0,
);
source.close();
target.close();
