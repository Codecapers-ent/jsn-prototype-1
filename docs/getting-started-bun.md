# Getting started for Bun users

jsn's commands are Bun's, with `jsn` in place of `bun`. It installs packages from the same `bun.lock`, runs TypeScript directly, runs your `bun:test` tests and builds single-file executables. What it doesn't have yet is Bun's own API: there is no `Bun` global, and no `bun:sqlite`.

So a Bun project that uses Node.js's modules and the web's APIs moves over as it is, and one that uses `Bun.serve` and the like needs those calls changed first. This guide shows both. [Get jsn](getting-started.md#get-jsn) first.

## The commands you know

| With Bun | With jsn |
| --- | --- |
| `bun run main.ts`, `bun main.ts` | `jsn run main.ts` |
| `bun --watch main.ts` | `jsn run main.ts --watch` |
| `bun run dev` | `jsn run dev` |
| `bun run --filter '*' build` | `jsn run --filter '*' build` |
| `bun install`, `bun add`, `bun remove`, `bun update` | `jsn install`, `jsn add`, `jsn remove`, `jsn update` |
| `bunx cowsay hello` | `jsn x cowsay hello` |
| `bun test` | `jsn test` |
| `bun fmt` | `jsn fmt` |
| `bun build --compile main.ts --outfile app` | `jsn main.ts app` |
| `bun build --compile --target=bun-linux-arm64 main.ts` | `jsn --target aarch64-linux main.ts app` |

Two differences to watch for: `jsn main.ts` alone doesn't run a file, because `jsn` followed by a file is the command that builds an executable, and `jsn test` runs test files in parallel without being asked.

`bun --hot`, `bun -e`, `bun repl`, `bun init` and the bundler have no jsn command.

## Try it on a project you have

```sh
cd my-project
jsn install
jsn run dev
jsn test
```

Your `package.json`, `bun.lock`, `bunfig.toml`, `.npmrc` and workspaces stay as they are, and Bun goes on working beside jsn. Imports of `.json`, `.yaml`, `.toml` and `.txt` files work as they do in Bun, and `.csv` files import too.

## Move a program off the `Bun` global

This is a small notes server as you might write it for Bun, with `Bun.serve` and `bun:sqlite`:

```ts
import { Database } from "bun:sqlite";

const db = new Database("notes.db");
db.run("CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, text TEXT)");

const server = Bun.serve({
  port: 3000,
  async fetch(request) {
    const { pathname } = new URL(request.url);
    if (pathname !== "/notes") return new Response("Not found", { status: 404 });
    if (request.method === "POST") {
      const { text } = await request.json();
      db.query("INSERT INTO notes (text) VALUES (?)").run(text);
    }
    return Response.json(db.query("SELECT * FROM notes").all());
  },
});
console.log(`Listening on ${server.url}`);
```

And this is the same server on Node.js's modules. Save it as `server.ts`:

```ts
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
```

```sh
jsn run server.ts
```

In another terminal:

```sh
curl localhost:3000/notes -d '{"text":"Try jsn"}'
```

```
[{"id":1,"text":"Try jsn"}]
```

The new version, which is in [examples/getting-started/bun](../examples/getting-started/bun), runs under Bun and Node.js too, so you can change a program a piece at a time and keep testing it with Bun.

| Instead of | Use |
| --- | --- |
| `Bun.serve` | `createServer` from `node:http` |
| `bun:sqlite` | `DatabaseSync` from `node:sqlite` |
| `Bun.file(path).text()`, `Bun.write` | `readFile` and `writeFile` from `node:fs/promises` |
| `Bun.spawn`, `Bun.$` | `spawn` and `execFile` from `node:child_process` |
| `Bun.Glob` | `glob` from `node:fs/promises` |
| `Bun.password` | `scrypt` from `node:crypto` |
| `Bun.CryptoHasher` | `createHash` from `node:crypto` |
| `Bun.gzipSync` | `gzipSync` from `node:zlib` |
| `Bun.env`, `Bun.argv` | `process.env`, `process.argv` |
| `Bun.sleep` | `setTimeout` from `node:timers/promises` |
| `Bun.inspect` | `inspect` from `node:util` |
| `import.meta.dir`, `import.meta.path` | `import.meta.dirname`, `import.meta.filename` |

A password hash that `Bun.password` made can't be checked with `scrypt`, so a program that has stored some needs a package written in plain JavaScript that reads argon2 or bcrypt.

[bun.md](bun.md) lists what of Bun's standard library is planned.

## Build an executable

```sh
jsn server.ts notes
./notes
```

`bun build --compile` puts Bun itself and your source into the file. jsn compiles the program to machine code and adds only the parts of its runtime that the program uses. For `console.log("Hello, world!")` on Linux on x86_64, Bun 1.4.5 writes an executable of 109 MB, and jsn one of 0.9 MB.

In an executable, `process.argv` holds the executable's path and then the arguments, so the first argument is `process.argv[1]`, where Bun gives `process.argv[2]`. The Node.js guide shows [one line that works in both](getting-started-node.md#arguments).

## What works differently

| In Bun | In jsn |
| --- | --- |
| `import "./helper"` finds `helper.ts`. | An import names the file in full, `./helper.ts`, as in Node.js. |
| `paths` in `tsconfig.json` are followed. | They aren't read. Use `"imports"` in `package.json`, such as `"#lib/*": "./src/lib/*"`. |
| `.env` is read without being asked. | jsn reads it only with `--env-file .env`, as Node.js does. |
| `console.log({ a: 1 })` prints over several lines. | It prints `{ a: 1 }`, as in Node.js. |
| JSX uses `react/jsx-runtime` by itself, and has fragments, `<>...</>`. | JSX calls `React.createElement`, or the function a `/** @jsx h */` comment names, and there are no fragments yet. [typescript-jsx.md](typescript-jsx.md) has the details. |
| `eval`, `new Function("...")`, `bun:ffi` and native addons work. | They don't, by design: [scope.md](scope.md#skipped-on-purpose) gives the reasons. |
| `fetch("https://...")` works. | There is no TLS yet, so only `http:` addresses work. |

## Where to go next

| To | Read |
| --- | --- |
| See every option of `jsn run`, and the `--filter` patterns | [run.md](run.md) |
| See every package command | [package-manager.md](package-manager.md) |
| Use `__mocks__` folders and automatic mocks, which Bun doesn't have | [test-runner.md](test-runner.md#mocking-modules) |
| Run functions on several processor cores | [threads.md](threads.md) |
| Know which settings of `bunfig.toml` jsn reads | [configuration.md](configuration.md) |
