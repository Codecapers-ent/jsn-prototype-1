# Bun's standard library

jsn aims to give all of Bun's standard library, beside Node.js's, so a program written for Bun compiles to a native executable that does what it does under Bun. The maintainer set this goal on 27 December 2026, leaving out dynamic code, deprecated features and what jsn bans. This doc says what the goal covers, how it is measured, what is left out and what is still open. None of Bun's API is built yet: this is the list of work, and [check-compat-bun.sh](../scripts/check-compat-bun.md) ticks each item as jsn gives it.

## What the goal covers

The reference is Bun 1.4.5, the release [install-bun.sh](../scripts/install-bun.md) pins. Its standard library is what a running program can reach that Bun gives and node does not:

- the `Bun` global, which `import "bun"` gives too;
- the `bun:sqlite`, `bun:test`, `bun:jsc` and `bun:bundle` modules, and the `undici` and `ws` packages Bun has built in;
- what Bun adds to the global object, such as `HTMLRewriter`, the web `Worker`, `alert` and `Headers.prototype.toJSON`, to `process` and to `import.meta`;
- importing `.toml`, `.yaml`, `.jsonc`, `.json5`, `.xml`, `.txt`, `.html` and `bun.lock` files, and a file by its path, as text or as a SQLite database.

Bun's command line is not part of this goal, because its commands are tools, not an API of a running program. jsn has its own commands that follow Bun's: [`jsn run`](run.md), the [package manager](package-manager.md), [`jsn test`](test-runner.md) and [`jsn fmt`](formatter.md). Bun's bundler and macros have no counterpart in jsn. The `bun:test` module that a test imports is part of the goal, and so are the imports of data files, which [data-imports.md](data-imports.md) explains.

| Part | Checks |
| --- | --- |
| `bun:test`: `expect` and its matchers, `mock`, `spyOn`, `jest`, `vi` and the test functions | 242 |
| `Bun.RedisClient` and `Bun.redis` | 206 |
| The functions and constants of the `Bun` global itself, with its behaviour checks | 149 |
| `bun:sqlite` | 119 |
| `Bun.listen`, `Bun.connect` and `Bun.udpSocket`: the sockets and listeners | 104 |
| `Bun.serve`: servers, requests, WebSockets and cookies | 74 |
| `Bun.SQL`, its transactions and its errors | 73 |
| The global object and `process` | 72 |
| The hashes and `Bun.password` | 63 |
| `bun:jsc` | 45 |
| `Bun.spawn`, `Bun.spawnSync` and `Bun.Terminal` | 44 |
| `HTMLRewriter` | 42 |
| `Bun.$`, the shell | 35 |
| `Bun.S3Client` and its files | 29 |
| `Bun.Image` | 25 |
| `Bun.WebView` | 23 |
| Imports of other kinds of file | 9 |
| `import.meta` | 6 |
| The rest: `Bun.file`, the file system router, archives, cron, dns, the data formats, Markdown and the other small parts | 104 |

The counts, 1,464 in all with 65 behaviour checks among them, are from 27 December 2026. The checklist gives the current ones.

The maintainer postponed `bun:test`, `bun:sqlite`, `bun:jsc`, `Bun.RedisClient`, `Bun.SQL`, `Bun.S3Client`, `Bun.serve`, the sockets, the hashes, `Bun.password`, `HTMLRewriter`, `Bun.$`, `Bun.Image` and `Bun.WebView`, which are on the list of [postponed features](future-features.md#postponed-features).

The first parts of the `Bun` global are built, and [bun-global.md](bun-global.md) explains them.

## How it is measured

The list of names comes from Bun's own type definitions, the `bun-types` package of the same release, which [bun-api.mjs](../scripts/bun-api.md) reads. Only a few entries are added by hand, such as `import "ws"`, which the definitions leave out. Bun runs a program that reads every name, and jsn passes a name when its executable gives the same type and the function is not a stub. The behaviour checks in [compat/bun](../compat/bun) compare what the API does. [compatibility.md](compatibility.md) explains why a pass can be trusted.

```mermaid
flowchart LR
    types["Bun's type definitions"] --> list["Every name they declare"]
    list -->|"marked @deprecated"| deprecated["Left out"]
    list -->|"banned"| removed["Taken out and counted<br/>as removed"]
    list --> bun{"Does Bun give it<br/>to a running program?"}
    bun -->|no| absent["Left out, in absent.txt"]
    bun -->|yes| node{"Does node v26<br/>give it too?"}
    node -->|yes| shared["Left out, in shared.txt:<br/>node's names count in<br/>the other checklists"]
    node -->|no| check["A check"]
```

### What node has too

A name counts once. Bun gives most of node's modules and of the web's globals as well, so its definitions declare names such as `Blob`, `console.log` and `structuredClone`. node runs the same program, and every name node gives is left out of Bun's checklist, because the Node.js, standard library and JavaScript conformance checklists are where node's names are measured.

Node stays the reference for all of these. The maintainer's rule is that whatever works in node works the same in jsn, so where Bun and node do different things under one name, jsn does what node does. `console.log({ a: 1 })` is the clearest case: Bun prints the object over several lines and node prints `{ a: 1 }`. `Bun.inspect` gives Bun's form, and has a check. The checks in `compat/bun` print only text and numbers through `console.log`, so none of them depends on the difference.

### Members of an instance

Many of Bun's types are no class a program can name: a file, a server or a socket is an object that a call gives. [bun-api.mjs](../scripts/bun-api.md) holds one expression for each, such as `Bun.file(import.meta.path)`, and the check looks for the member on what that expression makes. The checklist names such a member after its type, such as `Bun.BunFile.prototype.exists`.

Three types need a real server on the network, so their members are not checked yet: `NetworkSink`, the writer of an S3 file, and `ReservedSQL` and `SQL.ListenSubscription`, which only a Postgres or MySQL connection gives. `unreached.tsv` in the result directory lists them, with the types whose methods the program itself writes, such as a `SocketHandler`.

## What is left out

| Left out | Rule |
| --- | --- |
| `bun:ffi`, `Database.setCustomSQLite` and `Database.prototype.loadExtension` | FFI is banned: each loads a native library and calls into it. |
| `Bun.build` and `Bun.Transpiler` | They parse and print source text while a program runs, and [CLAUDE.md](../CLAUDE.md) allows no parser for source text in the runtime. |
| `ShadowRealm` | Its `evaluate` compiles and runs source text. `WebAssembly`, which Bun's definitions declare too, is left out of the Node.js checklist. |
| What the definitions mark `@deprecated` | [scope.md](scope.md#left-out-because-bun-deprecates-them) lists each one. |

[scope.md](scope.md#skipped-on-purpose) records the banned ones with the rest of what jsn skips on purpose.

## Open questions

These stay in the checklist, because no rule names them outright. Each may turn out to need something CLAUDE.md bans, and only the maintainer can leave one out:

- **`Bun.plugin`:** a plugin can give a module's source text, which jsn could not compile while a program runs. A plugin that gives an object needs no compiler, and that is what the behaviour check does.
- **`Bun.ModuleGraph`:** it loads modules again, by a name computed at run time. jsn could do so only for modules compiled into the program.
- **Importing an `.html` file:** Bun bundles the scripts and styles the page names when it serves it. jsn would have to do that at compile time.
- **The JIT controls of `bun:jsc` and `Bun.unsafe`:** `noFTL`, `optimizeNextInvocation`, `numberOfDFGCompiles`, `setJITPolicy` and the like steer a compiler jsn does not have. They could only be functions that do nothing.
- **`Bun.WebView`:** it drives a browser the system has, WebKit or Chrome, which jsn may not load as a library.
- **`process.isBun` and `process.versions.bun`:** packages read them to choose their Bun code. Giving them makes such a package use Bun's API wherever it has a choice.

## How to build it

- Bun's API is Zig, C++ and TypeScript in Bun's repository. The rule on libraries and faithful ports holds for it as for node: port Bun's own source at the pinned release, or use an unmodified library that gives the same results, and never write code to match its output.
- Much of it sits on code jsn has: `Bun.listen` and `Bun.serve` on the sockets of [networking.md](networking.md), `bun:sqlite` on [sqlite.md](sqlite.md), the zlib and zstd functions on [zlib.md](zlib.md) and `Worker` on [worker-threads.md](worker-threads.md).
- Give each module a doc here, a unit test and examples, as for a Node.js module. The smoke tests compare an example with node, which has no `Bun` global, so a behaviour of Bun's gets a check in `compat/bun` until the smoke tests can run Bun.
- Start with what other parts need: the `Bun` global and `import "bun"`, then `Bun.file` and `Bun.write`, `Bun.spawn` and the data formats.
