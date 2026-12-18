import { DatabaseSync, backup } from "node:sqlite";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const lines = [];
const log = (...args) => log(args);
const file = path.join(os.tmpdir(), "jsn-sqlite-example.db");
const backupFile = path.join(os.tmpdir(), "jsn-sqlite-example-backup.db");
fs.rmSync(file, { force: true });
fs.rmSync(backupFile, { force: true });

const db = new DatabaseSync(file);
db.exec("CREATE TABLE notes(id INTEGER PRIMARY KEY, body TEXT)");
db.prepare("INSERT INTO notes(body) VALUES (?)").run("first");
db.exec("BEGIN");
db.prepare("INSERT INTO notes(body) VALUES (?)").run("second");
log(db.isTransaction);
db.exec("COMMIT");
log(db.location().endsWith("jsn-sqlite-example.db"));
const pages = await backup(db, backupFile, { rate: 1 });
log(typeof pages, pages > 0);
db.close();

const reopened = new DatabaseSync(file, { readOnly: true });
log(reopened.prepare("SELECT body FROM notes ORDER BY id").all().map((row) => row.body));
try {
  reopened.exec("INSERT INTO notes(body) VALUES ('third')");
} catch (error) {
  log(error.code, error.errcode, error.message);
}
reopened.close();

const restored = new DatabaseSync(backupFile, { readOnly: true });
log(restored.prepare("SELECT count(*) AS c FROM notes").get().c);
restored.close();

const memory = new DatabaseSync(":memory:");
memory.exec("CREATE TABLE t(a)");
memory.prepare("INSERT INTO t VALUES (?)").run(7);
const image = memory.serialize();
log(image instanceof Uint8Array, image.length > 0);
const copy = new DatabaseSync(":memory:");
copy.deserialize(image);
log(copy.prepare("SELECT a FROM t").get().a);
memory.close();
copy.close();

fs.rmSync(file, { force: true });
fs.rmSync(backupFile, { force: true });
for (const line of lines) {
  console.log(...line);
}
