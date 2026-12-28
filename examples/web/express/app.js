//
// An Express 5 app, installed from npm with scripts/test-express.sh, that serves requests to
// itself and prints each response: a route, route parameters and a query, a JSON body, a
// middleware that sets a header, an error handler, a static file and a missing page. Express 5
// loads depd, which reads V8's call sites (docs/call-sites.md) as it starts.
//

const express = require("express");
const http = require("http");
const path = require("path");

const app = express();
app.use((req, res, next) => { res.set("X-Seen", "yes"); next(); });
app.use(express.json());
app.use("/static", express.static(path.join(__dirname, "public")));
app.get("/", (req, res) => res.send("home"));
app.get("/users/:id", (req, res) => res.json({ id: req.params.id, q: req.query.q }));
app.post("/echo", (req, res) => res.json({ got: req.body }));
app.get("/fail", () => { throw new Error("boom"); });
app.use((err, req, res, next) => res.status(500).json({ error: err.message }));

function request(server, method, url, body) {
  return new Promise((resolve, reject) => {
    const req = http.request({ port: server.address().port, host: "127.0.0.1", method, path: url, headers: body ? { "content-type": "application/json" } : {} }, (res) => {
      let data = "";
      res.setEncoding("utf8");
      res.on("data", (chunk) => { data += chunk; });
      res.on("end", () => resolve(`${method} ${url} ${res.statusCode} ${res.headers["x-seen"]} ${data.trim()}`));
    });
    req.on("error", reject);
    if (body) req.write(JSON.stringify(body));
    req.end();
  });
}

const server = app.listen(0, "127.0.0.1", async () => {
  console.log(await request(server, "GET", "/"));
  console.log(await request(server, "GET", "/users/42?q=x"));
  console.log(await request(server, "POST", "/echo", { a: 1 }));
  console.log(await request(server, "GET", "/fail"));
  console.log(await request(server, "GET", "/static/hello.txt"));
  console.log(await request(server, "GET", "/missing"));
  server.close();
});
