# Getting started for web developers

If you write JavaScript for web pages, you already know most of what you need to write a web server. This guide builds a small website with jsn: a page, its style and its script, and the server behind them, ending in one executable file that holds the whole site.

jsn makes programs that run on a computer, not in a browser. It compiles the server. The JavaScript in your pages still runs in your visitors' browsers, and the server sends it to them as it is. [Get jsn](getting-started.md#get-jsn) first.

## What is the same, and what isn't

| In the browser | In a jsn program |
| --- | --- |
| `fetch`, `Request`, `Response`, `Headers`, `FormData` | The same, for `http:` addresses. `https:` isn't there yet. |
| `URL`, `URLSearchParams`, `TextEncoder`, `AbortController`, streams, `Blob` | The same. |
| `setTimeout`, promises, `async` and `await`, modules | The same. |
| `console.log` | Prints to the terminal. |
| `crypto.randomUUID()`, `crypto.subtle.digest()` | The same. |
| `document`, `window`, the DOM, `alert` | Not there: a server has no page. |
| `localStorage` | Not there. Keep data in a file with `node:fs`, or in a database with `node:sqlite`. |
| | `node:http`, `node:fs` and the rest of [Node.js's modules](scope.md#node-modules), for serving pages and reading files. |

## Make the page

The site is a guest book. Make a folder with a `page` folder in it, and three files there. `page/index.html`:

```html
<!doctype html>
<html lang="en">
  <head>
    <meta charset="utf-8" />
    <title>Guest book</title>
    <link rel="stylesheet" href="/style.css" />
  </head>
  <body>
    <h1>Guest book</h1>
    <form>
      <input name="name" placeholder="Your name" required />
      <button>Sign</button>
    </form>
    <ul></ul>
    <script type="module" src="/app.js"></script>
  </body>
</html>
```

`page/style.css`:

```css
body {
  max-width: 30rem;
  margin: 3rem auto;
  font-family: system-ui, sans-serif;
}
```

`page/app.js`, which asks the server for the names and sends it new ones:

```js
const form = document.querySelector("form");
const list = document.querySelector("ul");

async function show(response) {
  const names = await response.json();
  list.replaceChildren(
    ...names.map((name) => {
      const item = document.createElement("li");
      item.textContent = name;
      return item;
    }),
  );
}

form.addEventListener("submit", async (event) => {
  event.preventDefault();
  const name = new FormData(form).get("name");
  await show(await fetch("/api/names", { method: "POST", body: JSON.stringify({ name }) }));
  form.reset();
});

await show(await fetch("/api/names"));
```

## Write the server

`server.js`, beside the `page` folder:

```js
import { createServer } from "node:http";
import { json } from "node:stream/consumers";
import page from "./page/index.html" with { type: "text" };
import style from "./page/style.css" with { type: "text" };
import script from "./page/app.js" with { type: "text" };

const files = {
  "/": ["text/html", page],
  "/style.css": ["text/css", style],
  "/app.js": ["text/javascript", script],
};
const names = [];

const server = createServer(async (request, response) => {
  if (request.url === "/api/names") {
    if (request.method === "POST") {
      const { name } = await json(request);
      names.push(name);
    }
    response.writeHead(200, { "content-type": "application/json" });
    response.end(JSON.stringify(names));
    return;
  }
  const file = files[request.url];
  if (!file) {
    response.writeHead(404).end("Not found");
    return;
  }
  const [type, text] = file;
  response.writeHead(200, { "content-type": type });
  response.end(text);
});

server.listen(3000, "localhost", () => console.log("Open http://localhost:3000"));
```

- The function given to `createServer` runs once for each request. `request.url` says what the browser asked for, and `response` is what goes back.
- `/api/names` is the address `page/app.js` fetches. The server answers it with JSON, and every other address with a file.
- An import `with { type: "text" }` gives a file's text as a string, so the page travels inside the program.

Run it, and open <http://localhost:3000>:

```sh
jsn run server.js --watch
```

Type a name and press Sign. With `--watch`, jsn starts the server again each time you save the server or one of the page's files, so reload the browser to see a change. The names are kept in memory, so they go when the server restarts.

## Keep the names

`node:sqlite` is a database in a file, with nothing to install. In `server.js`, add the import and open the database:

```js
import { DatabaseSync } from "node:sqlite";

const db = new DatabaseSync("guests.db");
db.exec("CREATE TABLE IF NOT EXISTS guests (name TEXT)");
```

Take out `const names = [];`, and change the part that answers `/api/names`:

```js
  if (request.url === "/api/names") {
    if (request.method === "POST") {
      const { name } = await json(request);
      db.prepare("INSERT INTO guests (name) VALUES (?)").run(name);
    }
    const names = db.prepare("SELECT name FROM guests").all().map((row) => row.name);
    response.writeHead(200, { "content-type": "application/json" });
    response.end(JSON.stringify(names));
    return;
  }
```

The names are now in `guests.db`, and still there after a restart.

## Put it online

```sh
jsn --target x86_64-linux server.js guestbook
```

`guestbook` is the whole site in one file: the server, the page, the style and the script. Copy it to a Linux server and run it. There is no Node.js to install there, and no folder of packages to copy. Without `--target`, jsn builds for the computer you are on.

jsn has no TLS yet, so the program speaks `http:` only. For an `https:` site, put it behind something that handles HTTPS and passes the requests on, such as Caddy, nginx or your hosting service's own proxy.

The server listens on `localhost`, which only programs on the same machine can reach. That suits a proxy beside it. In a container, or behind a proxy on another machine, listen on `"0.0.0.0"` instead.

## Packages and frameworks

`jsn add <package>` installs a package from npm, and `jsn install` installs what a project's `package.json` lists.

[Hono](https://hono.dev) is a framework that runs on jsn. Add it with `jsn add hono @hono/node-server`, and the server is a list of routes:

```js
import { serve } from "@hono/node-server";
import { Hono } from "hono";

const app = new Hono();
app.get("/", (c) => c.html("<h1>Hello!</h1>"));
app.get("/api/hello/:name", (c) => c.json({ hello: c.req.param("name") }));

serve({ fetch: app.fetch, port: 3000, hostname: "localhost" }, () => {
  console.log("Open http://localhost:3000");
});
```

This server is in [examples/getting-started/web/hono](../examples/getting-started/web/hono).

Express 5 runs on jsn, as `examples/web/express` and `scripts/test-express.sh` show: routes, route parameters, JSON bodies, middleware, error handlers and static files work as under node. Express 4, Koa and Fastify don't. Express 4 and Koa load versions of depd that make functions from text while they run (Express 4 with `new Function`, Koa through http-assert's depd 1.1 with `eval`), and Fastify makes functions from text too, which jsn doesn't allow, as [scope.md](scope.md#skipped-on-purpose) says.

jsn doesn't bundle or minify the code that goes to the browser. For a page built with React, Vue or Svelte, keep the build tool you use, such as Vite, and serve the files it writes.

## Where to go next

| To | Read |
| --- | --- |
| Learn the rest of jsn's commands: testing, formatting, data files | [getting-started.md](getting-started.md) |
| See every option of `jsn run`, and how `--watch` works | [run.md](run.md) |
| Learn what the HTTP server and `fetch` do | [http.md](http.md) and [fetch.md](fetch.md) |
| Store data | [sqlite.md](sqlite.md) and [file-system.md](file-system.md) |
| Import other kinds of file | [data-imports.md](data-imports.md) |
