import { DatabaseSync, StatementSync, Session } from "node:sqlite";

function show(label, run) {
  try {
    run();
    console.log(label, "no error");
  } catch (error) {
    console.log(label, error.constructor.name, error.code, error.message);
  }
}

show("path", () => new DatabaseSync(42));
show("options", () => new DatabaseSync(":memory:", { readOnly: "yes" }));
show("statement", () => new StatementSync());
show("session", () => new Session());
const db = new DatabaseSync(":memory:");
show("syntax", () => db.prepare("SELEC 1"));
show("empty", () => db.prepare(""));
show("bind", () => db.prepare("SELECT ?").get(Symbol("s")));
show("unknown", () => db.prepare("SELECT $a").get({ $b: 1 }));
db.close();
show("closed", () => db.exec("SELECT 1"));
show("close again", () => db.close());
db.open();
console.log("reopened", db.isOpen);
show("open again", () => db.open());
db.close();
