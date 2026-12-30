# Getting started for Node.js users

jsn runs the programs you write for Node.js, and compiles them to native executables that need no Node.js to run. It follows Node.js v26: the same modules, globals, event order and `console.log` output. What changes is the tools around your program, which are one file named `jsn`.

This guide tries jsn on a project you have, then builds a small command-line tool from an empty folder to an executable. [Get jsn](getting-started.md#get-jsn) first.

## The commands you know

| With Node.js | With jsn |
| --- | --- |
| `node main.js` | `jsn run main.js` |
| `node --watch main.js` | `jsn run main.js --watch` |
| `npm run build` | `jsn run build` |
| `npm run build --workspace api` | `jsn run --filter api build` |
| `npm install`, `npm ci` | `jsn install`, `jsn ci` |
| `npm install zod`, `npm install --save-dev vitest` | `jsn add zod`, `jsn add --dev vitest` |
| `npx cowsay hello` | `jsn x cowsay hello` |
| `node --test`, `jest`, `vitest`, `mocha` | `jsn test` |
| `prettier --write .` | `jsn fmt` |
| Copying the source and `node_modules` to a server | `jsn main.js app`, then copying `app` |

## Try it on a project you have

```sh
cd my-project
jsn install
jsn run main.js
jsn test
```

- `jsn install` reads your `package.json` and installs into `node_modules`. The first time, it converts your `package-lock.json`, `yarn.lock` or `pnpm-lock.yaml` to `bun.lock`, the lockfile jsn shares with Bun.
- `jsn run` takes a file or the name of a script in `package.json`, so `jsn run dev` does what `npm run dev` does.
- `jsn test` runs tests written for Jest, Vitest, Mocha or `node:test` as they are, in parallel.

ES modules and CommonJS both work, and are told apart by Node.js's own rules: `.mjs` and `.cjs`, the `"type"` in `package.json`, and otherwise the file's syntax. TypeScript files run directly, `enum` and `namespace` included, which Node.js's own TypeScript support leaves out. [What to check in your code](#what-to-check-in-your-code) lists what can need a change.

## From an empty folder

This tool lists the largest files in a folder. It uses `node:` modules, a package from npm and two files.

```sh
mkdir -p largest/lib
cd largest
jsn add picocolors
```

Open the `package.json` that made, and add a type and a script:

```json
{
  "name": "largest",
  "type": "module",
  "scripts": {
    "start": "jsn run largest.js"
  },
  "dependencies": {
    "picocolors": "^1.1.1"
  }
}
```

`lib/files.js`:

```js
import { readdir, stat } from "node:fs/promises";
import { join } from "node:path";

export async function listFiles(folder) {
  const entries = await readdir(folder, { recursive: true, withFileTypes: true });
  const files = entries.filter((entry) => entry.isFile());
  return Promise.all(
    files.map(async (entry) => {
      const path = join(entry.parentPath, entry.name);
      return { path, size: (await stat(path)).size };
    }),
  );
}
```

`largest.js`:

```js
import { parseArgs } from "node:util";
import pc from "picocolors";
import { listFiles } from "./lib/files.js";

const { values, positionals } = parseArgs({
  options: { count: { type: "string", short: "c", default: "5" } },
  allowPositionals: true,
});

const files = await listFiles(positionals[0] ?? ".");
files.sort((a, b) => b.size - a.size);
for (const { path, size } of files.slice(0, Number(values.count))) {
  console.log(`${pc.bold(String(size).padStart(10))}  ${path}`);
}
```

Run it on its own packages:

```sh
jsn run largest.js --count 2 node_modules
```

```
      2663  node_modules/picocolors/picocolors.js
      1013  node_modules/picocolors/types.d.ts
```

`jsn run start --count 2 node_modules` does the same through the script. Then build it:

```sh
jsn largest.js largest
./largest --count 2 node_modules
```

The whole program is in [examples/getting-started/nodejs](../examples/getting-started/nodejs). The executable `largest` runs without `package.json`, `node_modules` or the source files. `jsn --target x86_64-windows largest.js largest.exe` builds it for Windows from any machine, and the [targets](../README.md#platforms) cover Linux and macOS on both processors.

### Arguments

Under `jsn run`, `process.argv` is Node.js's: the path of `jsn`, the path of the script, then the arguments. An executable has no script, so there `process.argv` is the executable's path and then the arguments, and the usual `process.argv.slice(2)` loses the first one.

`parseArgs` from `node:util`, as `largest.js` calls it, finds the right arguments in both. For code that reads `process.argv` itself, this line does, under Node.js too:

```js
const args = process.argv.slice(process.argv[1] === import.meta.filename ? 2 : 1);
```

Put it in the file the program starts from, since `import.meta.filename` is the file it is written in, and use `__filename` in a CommonJS file. Give the list to a package that would read `process.argv`, such as Commander: `program.parse(args, { from: "user" })`.

## What to check in your code

| If your program | With jsn |
| --- | --- |
| Uses `eval`, `new Function("...")`, `node:vm` or WebAssembly | They don't work, in your code or a package's, because jsn compiles everything before the program runs. |
| Has `require(name)` or `import(name)` with a name worked out while it runs | It finds only modules the program also names in plain text somewhere, such as `import("./plugins/csv.js")`. |
| Uses a native addon, a `.node` file | It doesn't load. Look for a version of the package in plain JavaScript, or the `node:` module that does the job, such as `node:sqlite` in place of `better-sqlite3`. |
| Opens `https:` addresses, or uses `node:tls` | There is no TLS yet. `http:` works, both ways. |
| Uses public-key cryptography, such as RSA or Ed25519 signatures | It isn't there yet. Hashes, HMAC, AES, key derivation, Diffie-Hellman and ECDH are. |
| Reads files beside its source through `import.meta.dirname` or `__dirname` | In an executable these are the folders the source was in when you built it. [Import the file](data-imports.md) to build it in, or read from `process.cwd()`. |
| Uses something Node.js deprecates, such as `url.parse()` or `new Buffer()` | It is left out. [scope.md](scope.md#left-out-because-nodejs-deprecates-them) lists each one, with what to use in its place. |
| Asks `Intl` for a language other than English | It gets English. |

A static import of a missing file, or of a name the file doesn't export, stops the compile, so you learn of it before you ship.

## Where to go next

| To | Read |
| --- | --- |
| See each Node.js module, and where jsn differs | [scope.md](scope.md#node-modules) and [node-modules.md](node-modules.md) |
| Learn how packages, ES modules and CommonJS are found and mixed | [module-formats.md](module-formats.md) |
| Run scripts across workspaces | [run.md](run.md#packagejson-scripts) and [package-manager.md](package-manager.md#workspaces) |
| Mock modules in tests | [test-runner.md](test-runner.md#mocking-modules) |
| Share work between processor cores | [threads.md](threads.md), or `Worker` in [worker-threads.md](worker-threads.md) |
| See how jsn is measured against Node.js | [compatibility.md](compatibility.md) |
