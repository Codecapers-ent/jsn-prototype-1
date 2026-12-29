# What is left to do

This is the one place that shows everything still to do before jsn is finished: how much is left, how big each part is, and where its detailed list is. It counts and sizes the work. The lists it links to hold the items themselves. Everything here was counted, and checked to be still open, on 28 December 2026.

jsn is finished when every compatibility checklist passes, those of Bun and of the top npm packages included, every planned feature is built, and every list below is empty.

## The order of work

The maintainer set this order on 29 December 2026:

1. Tree shaking: the small pieces now, the big stages after 3 January 2027.
2. The getting-started guide's examples (`examples/getting-started`, `scripts/test-getting-started.sh`), with their two fixes: TypeScript's CommonJS read and node:net listening again.
3. Garbage collection tests.
4. 100% compatibility: Bun's standard library, the Node.js checks, the JavaScript conformance failures and the TypeScript check that fail.
5. The rest of the top npm packages.

## At a glance

jsn passes 50,823 of its 52,392 compatibility checks on CI's Linux runner, or 97.0%; a run on another machine can count a few more Bun checks, as the Bun row below says. That figure makes the end look closer than it is, because it counts only what the checklists measure. JavaScript, TypeScript and most of Node.js are done by those checks. What is left is mostly large new work: Bun's standard library and the 13 planned features, neither started, and bringing the Node.js code already written into line with node's own source.

| Part | Left | Size | The list |
| --- | --- | --- | --- |
| [Checks off in CI on Windows and the Macs](#checks-off-in-ci-on-windows-and-the-macs) | Conformance, the five checklists and the completion on both Macs; the five checklists and the completion on Windows | Not known | below |
| [Bun's standard library](#buns-standard-library) | All of its checks: 1,460 on CI's Linux runner and 1,464 on the development machine and a Mac, since the checklist leaves out the names Bun itself does not give a running program on that machine, 61 on CI's runner and 57 on the others | Very large | [bun.md](bun.md) |
| [Planned features](#planned-features) | All 13 | Very large | [future-features.md](future-features.md) |
| [Top npm packages](#top-npm-packages) | All 11, and their checklist | Large | below |
| [Faithful ports](#faithful-ports) | 96 of 171 items, and the list still grows | Very large | [faithful-port-audit.md](faithful-port-audit.md) |
| [Node.js parts put off](#nodejs-parts-put-off) | 104 of 1,685 checks | Large | [HANDOVER.md](HANDOVER.md#dropped-to-pick-up-later) |
| [Differences no check sees](#differences-no-check-sees) | 14 known problems, and 84 differences noted in 12 docs | Large | [HANDOVER.md](HANDOVER.md#known-problems) |
| [A stricter mode](#a-stricter-mode) | 52 entries, nothing designed yet | Large | [design-flaws.md](design-flaws.md), [security.md](security.md) |
| [Tests](#tests) | 20,842 of 211,042 lines not covered, garbage collection under load, and cross compiling | Large | [TODO.md](../TODO.md) |
| [Tree shaking](#tree-shaking) | 6 of 8 stages, most of them partly built | Medium | [tree-shaking.md](tree-shaking.md#stages) |
| [Executables](#executables) | 5 items | Medium | [TODO.md](../TODO.md) |
| [The last language checks](#the-last-language-checks) | 5 of 48,338 checks | Small | below |

Some parts overlap, so the counts can't be added up: 32 of the open audit items are in the crypto and SQLite code that moves onto OpenSSL and SQLite, for example.

### What the sizes mean

A size is the amount of code a part is likely to change or add, with its tests and docs, judged from work of the same kind already in this repository:

| Size | Lines changed or added | Work of that size already done |
| --- | --- | --- |
| Small | Under 500 | One bug fixed, with its tests |
| Medium | 500 to 6,000 | Diffie-Hellman, 2,500. ECDH, 5,500. The linker's part of tree shaking, 3,500. |
| Large | 6,000 to 30,000 | `node:http2`, about 25,000 without its tests |
| Very large | Over 30,000 | The audit batch of 27 December 2026, 31,000: node's errors, zlib, assert, diff and performance modules |

They are judgements, not measurements, and they say nothing about how long anything takes. Every size but Tests, Executables and the last checks could be off by one step, and Bun's library and the planned features, which have no code to compare with yet, are the least certain.

## What waits on what

Four pieces hold up the rest. The largest gains come from doing them first:

```mermaid
flowchart LR
    openssl["OpenSSL,<br>linked unmodified"] --> tls["TLS and https:"]
    openssl --> keys["Public-key crypto"]
    tls --> pm["Package manager"]
    tls --> bunnet["Bun.serve, SQL, Redis<br>and S3 over TLS"]
    frames["Call frames in<br>compiled code"] --> errors["Readable errors<br>and call stacks"]
    frames --> profiler["V8's profilers,<br>getCallSites"]
    run["jsn run"] --> watch["Live reload"]
    run --> test["jsn test"]
    buntest["bun:test"] --> test
    test --> mocks["Module mocking"]
    shell["Bun.$"] --> scripts["package.json scripts<br>on Windows"]
    run --> scripts
```

- **OpenSSL** gives TLS, the 78 failing checks of TLS and crypto, and `https:` for `fetch`. Without it the package manager can download nothing.
- **Call frames** give errors a useful call stack. V8's call sites for compiled frames are done ([call-sites.md](call-sites.md)), which Express 5 needs as it loads; frames inside built-in functions, Node.js modules and async functions are still to come.
- **`jsn run`** comes before live reload and `jsn test`, which start programs the same way.
- **`bun:test`**, about 240 of Bun's checks, is also the matchers and mocks that `jsn test` needs.

## The parts

### Checks off in CI on Windows and the Macs

These are off for now and have to come back, at the maintainer's word of 29 December 2026: JavaScript conformance, the five compatibility checklists and the completion figure on both Macs, and the five checklists and the completion figure on Windows. Each was turned off because it did not fit its time limit there, not because a check failed. Measured: conformance ran about 5 tests a second on the Intel Mac against about 31 on Linux, 46,331 tests in all, about 2.5 hours; the TypeScript checklist ran past its 720-second target on the Intel Mac and, on some runs, on Windows, where its 2,377 programs took 525 s against 324 s on Linux; on Windows the ES module checklist took 344 to 506 s of its 720. The cause of the slowness is not known. Each workflow keeps the steps or the job commented out with a TODO that says how to turn them back on ([test-compiler.md](workflows/test-compiler.md)).

### Bun's standard library

None of it is built. [bun.md](bun.md) gives the count for each of its 19 parts, the largest being `bun:test` (242), Redis (206), the `Bun` global (149), `bun:sqlite` (119) and sockets (104), and says where to start. Several parts sit on code jsn has, such as sockets, SQLite and zlib. Others need an engine jsn has nothing of: `HTMLRewriter`, `Bun.Image`, `Bun.WebView`, and the Postgres, MySQL and Redis clients.

### Planned features

[future-features.md](future-features.md) describes each, with where jsn stands today. The other docs describe them as if they worked.

| Feature | Size | Why |
| --- | --- | --- |
| Package manager | Very large | A port of Bun's: the registry, version resolution, the lockfile, about 15 commands. Needs TLS. |
| Code formatter | Very large | Prettier's output for JavaScript, TypeScript, CSS, HTML, Markdown and more. jsn's parsers drop the comments and layout it needs. |
| Run a program directly | Large | Modules arrive one at a time, and compiled files are cached. |
| Test runner | Large | Finds and runs files in parallel, with Jest's, Vitest's, Mocha's and Bun's APIs. |
| Readable errors and call stacks | Large | Every compile error and run-time error changes, and compiled code must record its calls. |
| Threads | Large | The runtime is built for one thread. |
| Start as fast as Node.js and Bun | Medium | The cache, the background compiling and the measurements that hold it there. |
| Live reload | Medium | File events from each of the three operating systems. |
| Run package.json scripts | Medium | Large with `Bun.$`, which Windows needs. |
| Workspaces | Medium | Part of the package manager, with `--filter`. |
| Module mocking | Medium | Each import goes through a slot that a mock can fill. |
| Importing data files | Medium | YAML, TOML, CSV, XML and JSON5 parsers in the compiler. |
| Zero configuration | Small | It comes with the others. |

### Top npm packages

The maintainer set this goal on 28 December 2026: 11 of the most used npm packages are tested and work, counting React's two as one. They are packages that server and command line programs import, chosen by how many packages depend on them. Browser frameworks such as Vue are left out, and React is in for rendering pages on the server, not for the browser. A seventh compatibility checklist will run a real program for each package under node and compiled by jsn, and count toward the completion percentage. It isn't built yet, so the 97.0% leaves it out.

| Package | Direct dependents |
| --- | --- |
| `react` with `react-dom/server`, for server-side rendering | 227,799 and 201,107 |
| `lodash` | 146,984 |
| `axios` | 117,617 |
| `chalk` | 110,936 |
| `inquirer` | 86,385 |
| `commander` | 82,387 |
| `express`, version 5 | 74,483 |
| `fs-extra` | 61,366 |
| `uuid` | 45,610 |
| `dotenv` | 40,317 |
| `zod` | 16,447 |

The measure is how many published packages name each one as a dependency of their own, from [npm-most-depended-upon](https://github.com/dasfreak/npm-most-depended-upon), read in December 2026. Its data is from 13 January 2025, the newest full ranking found, so the order may have moved since. The list isn't strictly the top of that ranking. It leaves out `next`, a framework whose compiler is a native addon, which jsn can't load; `tslib`, `core-js` and `debug`, which other packages mostly pull in; `typescript`, a tool; and `moment` and `request`, whose authors no longer develop them. `zod` was 61st in January 2025, and is in as a package new programs pick.

Only Express has been tried so far. Version 5 runs, and `scripts/test-express.sh` checks it. Express 4 and Koa are left out, because the version of depd they use builds functions from text at run time, which is banned ([scope.md](scope.md)).

### Faithful ports

Every part of jsn that does what another project's code does has to be a faithful port of it or an unmodified library. [faithful-port-audit.md](faithful-port-audit.md) lists each place that is neither, with the source it has to match: 75 are done and 96 are open.

| Kind of item | Open |
| --- | --- |
| Whole modules to re-translate from their source, such as streams, URL, Web Streams and `util.inspect` | 23 |
| Places where the code says it does something other than node | 35 |
| Files with functions of node's that have no counterpart | 31 |
| Code to replace with OpenSSL and SQLite | 5 |
| Two others, in AbortSignal and the report of an uncaught error | 2 |

The open items are in 60 files that hold about 176,000 lines between them, 25,000 of them jsn's own SQLite engine, which the real SQLite replaces. The audit isn't finished either: this count grew by two on 28 December 2026.

### Node.js parts put off

The maintainer put these off on 23 December 2026, to be picked up later. They are every Node.js check that fails:

| Part | Failing checks | Size |
| --- | --- | --- |
| TLS: `node:tls`, `node:https` and `http2.createSecureServer` | 42 | Large |
| Public-key crypto: keys, signing, X.509, `createMac` and `parsePKCS12` | 36 | Large |
| `node:inspector` | 20 | Medium |
| V8's profilers, coverage and heap limits | 6 | Medium, once compiled code records its calls |

Moving the crypto and SQLite code onto unmodified OpenSSL and SQLite goes with them. OpenSSL was part done when it stopped, and [HANDOVER.md](HANDOVER.md#dropped-to-pick-up-later) says where that work is kept.

### Differences no check sees

A Node.js check looks at whether a name is there and isn't a stub, so a function can pass and still act differently. Two lists hold what is known:

- **[Known problems](HANDOVER.md#known-problems):** 14 entries. The ones a program is likeliest to meet are that every program on Linux runs in UTC, that `util.inspect` ignores nearly all of its options, and that `process.stdout` is not a stream.
- **The module docs:** 84 differences, in the sections named "What differs from node" and the like of [crypto](crypto.md), [dgram](dgram.md), [dns](dns.md), [encoding](encoding.md), [file-system](file-system.md), [http2](http2.md), [import-attributes](import-attributes.md), [module-formats](module-formats.md), [sqlite](sqlite.md), [test](test.md), [v8](v8.md) and [zlib](zlib.md). A few more are in prose in other docs. Some can never go, because a rule bans what they need or because they describe V8 itself. The rest go as the port audit reaches their module.

### A stricter mode

A mode is planned that fixes JavaScript's known problems. [design-flaws.md](design-flaws.md) has 43 entries and [security.md](security.md) 9, each with what the mode could do about it. Nothing says yet what the mode is called, how a program turns it on or which entries it takes, so its size is the roughest here.

### Tests

- **Coverage:** 90.12% of `src/` runs under the unit tests, where the goal is 100%. The largest gaps are code only compiled programs run, and the macOS and Windows platform layers, which can't run on the Linux machine that measures.
- **Garbage collection:** it has unit tests and an example of the weak collections. No test runs a compiled program for a long time to check that its memory stays flat, and none collects at every allocation, which would catch values the collector can't see. A bug of that second kind, in `RegExp.prototype[Symbol.replace]`, turned up by chance on 26 December 2026.
- **Cross compiling:** no test runs an executable on a platform other than the one that compiled it.

### Tree shaking

Hello world is under 1 MB on every platform, and a test holds it there. Being worked on now: Node.js modules' functions, plain values, and names worked out while the program runs. After that come the platform layers of the other operating systems and showing which line of the program brought each part in. `require(name)` with a name worked out as the program runs now loads any built-in module, as in node. [tree-shaking.md](tree-shaking.md#stages) has the stages.

### Executables

From the review of 17 December 2026, in [TODO.md](../TODO.md#from-the-binary-layout-review-17-december-2026):

1. Load at a random address on Linux and Windows, as macOS does.
2. Keep constants out of the segment that can be executed.
3. Make the runtime's pointer tables read-only once the program has started.
4. Stop writing the source files' full paths into the executable.
5. Correct the comment on the layout at the top of `src/lib/linker.zig`.

The sizes in [binary-layout.md](binary-layout.md) also need measuring again, since they are from before tree shaking.

### The last language checks

- **JavaScript conformance:** 4 of 45,133 fail. One, `built-ins/Function/prototype/toString/method-computed-property-name.js`, can't pass: it needs a compiled program to hold its functions' source text, which CLAUDE.md bans. The other 3 crash the compiler with `panic: @memcpy arguments alias`, a bug to fix: `block-await-expr-nested.js`, `export-dft-class-decl-await-expr-nested.js` and `for-await-expr-nested.js` in `language/module-code/top-level-await/syntax`.
- **TypeScript:** 1 of 2,272 fails, `es2020IntlAPIs`. It needs locale data for German, Spanish, Chinese and Indonesian, and jsn has English only, on purpose.

## Decisions for the maintainer

Work on these can't be finished until someone chooses:

- **How `jsn run` loads code.** It compiles files while the program runs. [CLAUDE.md](../CLAUDE.md#no-dynamically-compiled-code) bans a JIT, and bans a runtime that writes machine code into memory. [run.md](run.md#how-it-starts-fast) doesn't say how the new code gets into the running program.
- **How far the rule on ports reaches.** The audit covers Node.js's code. The regular expression engine, `Intl` and Temporal also do what V8 and ICU do, and are jsn's own code. If the rule holds for them too, that is another very large part.
- **Two checks that can't pass** as the rules stand: the conformance test that needs functions' source text, and the TypeScript test that needs more locales. Either the rule changes or the check is left out.
- **What an executable says of its source files:** what `import.meta.url` and error messages show once full paths are gone.
- **Bun:** the 6 open questions in [bun.md](bun.md#open-questions).
- **Planned features:** the 6 open questions in [future-features.md](future-features.md#open-questions).

## On no list yet

Nothing in the repository plans these, and a finished compiler may want them. None is counted above:

- **Releases:** jsn is built from source. There are no downloads, version numbers or release notes.
- **A license:** the repository has no license file.
- **Other npm packages:** beyond the [top 11](#top-npm-packages), no check is planned, so how many work is unmeasured. Koa and Fastify don't run today, as [getting-started-web.md](getting-started-web.md) explains. Fastify makes functions from text at run time, which is banned, so it can't run as it is.
- **The speed of compiled programs:** the performance tests measure the compiler. None measures how fast a compiled program runs beside Node.js or Bun.

## Keeping this current

The detailed lists stay the source. This doc holds only counts, sizes and what waits on what, so a change to a list means at most a number here:

- **A commit that finishes, adds or drops an item** changes the count here in the same commit, as step 8 of the [method of working](HANDOVER.md#method-of-working) says.
- **New work** goes on the list of its part first. A part with no list gets a row here.
- **When a count and its list disagree,** the list is right. These give today's counts:

| Count | Where it comes from |
| --- | --- |
| Compatibility checks | The Project completion job of the latest [Test x86_64-linux run](https://github.com/codecapers-ent/jsn-prototype-1/actions/workflows/test-x86_64-linux.yaml), or `scripts/check-completion.sh` |
| Port audit, open and done | `grep -c '^- \[ \]' docs/faithful-port-audit.md` and `grep -c '^- \[x\]' docs/faithful-port-audit.md` |
| npm packages | The table [above](#top-npm-packages), until the checklist is built |
| Planned features | The table at the top of [future-features.md](future-features.md) |
| Known problems | `sed -n '/^## Known problems/,$p' docs/HANDOVER.md \| grep -c '^- '` |
| Stricter mode | `grep -c '^### ' docs/design-flaws.md` and `grep -c '^## ' docs/security.md` |
| Coverage | The Coverage job of the latest run |
| TODO.md | `grep -c '^- \[ \]' TODO.md` |
