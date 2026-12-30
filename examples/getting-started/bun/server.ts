import { createServer } from "node:http";
import { json } from "node:stream/consumers";
import { DatabaseSync } from "node:sqlite";

const db = new DatabaseSync("notes.db");
db.exec("CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, text TEXT)");

const server = createServer(async (request, response) => {
  if (request.url !== "/notes") {
    response.writeHead(404).end("Not found");
    return;
  }
  if (request.method === "POST") {
    const { text } = (await json(request)) as { text: string };
    db.prepare("INSERT INTO notes (text) VALUES (?)").run(text);
  }
  response.writeHead(200, { "content-type": "application/json" });
  response.end(JSON.stringify(db.prepare("SELECT * FROM notes").all()));
});

server.listen(3000, "localhost", () => console.log("Listening on http://localhost:3000/"));
