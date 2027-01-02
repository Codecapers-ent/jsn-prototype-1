# Future features

This is the list of features planned for jsn that are not built yet. The maintainer named them on 28 December 2026. To help plan them, the [README](../README.md) and the other docs already describe each one as if it worked, so this list, and the note in [CLAUDE.md](../CLAUDE.md#docs-that-describe-planned-features), are what say otherwise. **Nothing on this page works today.** When a doc describes something this page lists, believe this page.

Each section says what the feature does, gives its commands and options, and ends with where jsn stands today. The commands, options and defaults here are the ones every doc uses: change them here first, then in the doc the section names. When a feature is built, take its section off this page in the same commit.

| Feature | Command | Described in |
| --- | --- | --- |
| [Run a program directly](#run-a-program-directly) | `jsn run main.ts` | [run.md](run.md) |
| [Live reload](#live-reload) | `jsn run main.ts --watch` | [run.md](run.md#live-reload) |
| [Start as fast as Node.js and Bun](#start-as-fast-as-nodejs-and-bun) | `jsn run main.ts` | [run.md](run.md#how-it-starts-fast) |
| [Run package.json scripts](#run-packagejson-scripts) | `jsn run <script>`, `--filter` | [run.md](run.md#packagejson-scripts) |
| [Package manager](#package-manager) | `jsn install`, `jsn add` and the rest | [package-manager.md](package-manager.md) |
| [Workspaces](#workspaces) | `"workspaces"`, `--filter` | [package-manager.md](package-manager.md#workspaces) |
| [Code formatter](#code-formatter) | `jsn fmt` | [formatter.md](formatter.md) |
| [Test runner](#test-runner) | `jsn test` | [test-runner.md](test-runner.md) |
| [Module mocking](#module-mocking) | `jest.mock`, `__mocks__` | [test-runner.md](test-runner.md#mocking-modules) |
| [Threads](#threads) | `import { spawn } from "jsn:threads"` | [threads.md](threads.md) |
| [Readable errors and call stacks](#readable-errors-and-call-stacks) | every command | [errors.md](errors.md), [error-handling.md](error-handling.md) |
| [Importing data files](#importing-data-files) | `import rows from "./rows.csv"` | [data-imports.md](data-imports.md) |
| [Zero configuration](#zero-configuration) | every command | [configuration.md](configuration.md) |
| [Opting in to banned features](#opting-in-to-banned-features) | `--allow=<feature>` | Only here |

## How they fit together

jsn is one file, and every command is built into it. There is one compiler, one way to find a module and one set of errors, and each command uses them:

```mermaid
flowchart TD
    source["Source files, packages<br>and data files"] --> compiler["The jsn compiler"]
    install["jsn install"] -->|"puts packages in node_modules"| source
    fmt["jsn fmt"] -->|"rewrites"| source
    compiler --> build["jsn main.ts app<br>writes an executable"]
    compiler --> run["jsn run<br>runs the program now"]
    run --> watch["--watch<br>runs it again on each change"]
    run --> scripts["package.json scripts,<br>--filter across workspaces"]
    run --> test["jsn test<br>runs each test file, in parallel"]
    test --> mocks["Module mocks"]
```

- `jsn run` and `jsn test` run a program without a build step. `jsn <source> <executable>`, which works today, stays the way to build an executable to ship, and does the same thing with the program.
- `jsn test` runs each test file the way `jsn run` runs a program, so the two start equally fast and give the same errors.
- `--filter` takes the same patterns in `jsn run`, `jsn install` and the other package commands.
- Data file imports, threads and readable errors work the same under `jsn run`, in `jsn test` and in an executable.

A first argument that names a command, such as `run`, `test`, `fmt`, `install` or `add`, starts that command. To compile a file that has a command's name, write its path: `jsn ./run out`.

## Run a program directly

```sh
jsn run main.ts
jsn run main.ts --port 3000
```

`jsn run <file>` compiles the program and runs it at once, and writes no executable. It takes JavaScript and TypeScript files, passes the arguments after the file to the program, and exits with the program's exit code. `process.argv` is node's: the path of `jsn`, the path of the file, then the arguments.

jsn takes its own options before the file or straight after it. The first argument after the file that jsn doesn't know, and everything after that, belongs to the program. `--` ends jsn's options by itself, so `jsn run main.ts -- --watch` gives `--watch` to the program. `--env-file <file>` sets environment variables from a file first, as in Node.js and Bun.

**Today:** jsn only compiles: `jsn main.ts app`, then `./app`.

## Live reload

```sh
jsn run main.ts --watch
jsn test --watch
```

`--watch` runs the program, watches every file it uses, source files and imported data files alike, and starts it again when one changes. Only the changed files are compiled again. The options are Bun's:

| Option | What it does |
| --- | --- |
| `--watch` | Restarts the program when a file it uses changes. |
| `--watch-kill-signal <signal>` | The signal whose handlers run before a restart. The default is `SIGTERM`. |
| `--no-clear-screen` | Keeps the output of the runs before. |

A compile error, or a program that ends or crashes, doesn't end the watch: jsn shows what happened and waits for the next change.

**Today:** nothing watches files. `node:fs`'s `watch` works by polling, which is too slow for this, so it needs the system's own file events: inotify on Linux, FSEvents or kqueue on macOS and `ReadDirectoryChangesW` on Windows.

## Start as fast as Node.js and Bun

A program run with `jsn run` must start at least as fast as under Node.js v26 or Bun 1.4.5 on the same machine, compile time included. That is measured from starting the command to the program's first line of output, for a one-line program and for one that imports a large tree of packages, with an empty cache and with a full one.

The plan is to compile as little as possible before the program starts:

1. **Read the static imports.** jsn parses the entry file and the files it imports statically, on every processor core, and links their names. A syntax error or a missing export is reported before the program's first line runs, as in node.
2. **Compile the entry file, and make the rest stubs.** Only the entry file is turned into machine code before the start. Each `import` and `require` of another file is a stub.
3. **Compile a file when its stub is hit.** For a static `import` that is when node's evaluation order reaches the module, and for `require()` and `import()` it is when the call runs. The order in which modules run is always node's.
4. **Compile everything else in the background.** Threads of the compiler compile the remaining files while the program runs, the likeliest next ones first, so most stubs find their file already compiled.
5. **Keep the results.** Machine code goes in a cache in the user's cache folder, keyed by the file's content, the compiler's version and the target, so an unchanged file is compiled once, whichever command compiles it.

The compiler works from the program's source files on disk. An executable that jsn writes is compiled whole, ahead of time, and holds no compiler, as now.

**Today:** hello world compiles in at most 0.05 s, the target in [performance.md](performance.md), and the compiler already loads files in parallel, but it compiles the whole program before anything runs. What is missing is a way to run a program whose modules arrive one at a time, with a runtime that isn't cut down to what one program reaches, and the cache.

## Run package.json scripts

```sh
jsn run                                   # list the scripts
jsn run dev                               # run the "dev" script
jsn run --filter '*' build                # run "build" in every workspace package
jsn run --parallel --filter 'api*' test lint
```

`jsn run <name>` finds `<name>` the way `bun run` does: a script in `package.json`, then a source file, then a command an installed package gives, then a system command. A script's `pre` and `post` scripts run around it, and `node_modules/.bin` is on its `PATH`. Everything after a script's name goes to the script, so jsn's own options come before it.

| Option | What it does |
| --- | --- |
| `--filter <pattern>`, `-F` | Runs the script in each workspace package the pattern selects. Can be repeated. |
| `--workspaces` | Runs the script in every workspace package. |
| `--parallel` | Runs several scripts at once, each line of output starting with the package's and the script's name. |
| `--sequential` | The same, one after another. |
| `--no-exit-on-error` | With `--parallel` or `--sequential`, carries on when a script fails. |
| `--if-present` | Succeeds when the script or file isn't there. |
| `--elide-lines <count>` | With `--filter`, shows only the last lines of each script's output. The default, 0, shows them all. |
| `--silent` | Doesn't print the command before running it. |
| `--shell <system or bun>` | The shell that runs scripts. The default is the system's on Linux and macOS, and Bun's shell language on Windows, as in Bun. |
| `--jsn` | Runs a package's command with jsn when its first line asks for `node`. It is Bun's `--bun`. |

The patterns, which the package commands share:

| Pattern | Selects |
| --- | --- |
| `api`, `@acme/*` | The packages whose name matches. |
| `./packages/api`, `./packages/**` | The packages in the matching folders. |
| `{packages}` | Every package in that folder or below it. |
| `web...`, `web^...` | `web` and the packages it depends on, or only those. |
| `...ui`, `...^ui` | `ui` and the packages that depend on it, or only those. |
| `!docs` | Takes `docs` out of what the other patterns select. |

A package's script waits for the same script in the packages it depends on.

**Today:** jsn runs no scripts. Bun's shell language, which Windows needs, is `Bun.$`, part of [Bun's standard library](bun.md).

## Package manager

```sh
jsn install
jsn add zod
jsn add --dev typescript
jsn remove zod
jsn x cowsay hello
```

The package manager is Bun's, ported: the same commands, options, `package.json` fields and results, with `jsn` in place of `bun`. It installs from the npm registry and from git, tarballs and local folders, reads `.npmrc`, and keeps its lockfile in Bun's own format and file, `bun.lock`, so a project can move from Bun to jsn, or use both, with no change. A project with a `package-lock.json`, `yarn.lock` or `pnpm-lock.yaml` and no `bun.lock` is converted on its first install.

| Command | What it does |
| --- | --- |
| `jsn install`, `jsn i` | Installs everything `package.json` asks for. |
| `jsn ci` | Installs exactly what the lockfile holds, and fails when it and `package.json` disagree. |
| `jsn add <package>` | Adds a package: `--dev`, `--optional`, `--peer`, `--exact`, `--global`. |
| `jsn remove <package>` | Removes a package. |
| `jsn update [<package>]` | Moves to the newest versions the ranges allow, or past them with `--latest`. |
| `jsn outdated` | Lists packages that have newer versions. |
| `jsn why <package>` | Says why a package is installed. |
| `jsn info <package>` | Shows a package's details from the registry. |
| `jsn audit` | Checks for known security problems. `jsn audit fix` updates what it can. |
| `jsn dedupe`, `jsn prune` | Takes duplicate versions out of the lockfile, and unused packages out of `node_modules`. |
| `jsn link`, `jsn unlink` | Uses a package from a local folder while working on it. |
| `jsn patch <package>` | Keeps a change to an installed package as a patch file. |
| `jsn publish` | Publishes a package to the registry. |
| `jsn pm <command>` | The smaller tools, such as `pack`, `ls`, `cache`, `version` and `trust`. |
| `jsn x <package>` | Runs a package's command, fetching the package if it isn't installed. It is Bun's `bunx`. |

Packages' own install scripts don't run unless `package.json` names the package in `"trustedDependencies"`. The packages are kept once per machine, in `~/.jsn/install/cache`.

**Today:** jsn reads packages from a `node_modules` folder that npm, Bun or another package manager made. Downloading packages needs TLS, which jsn doesn't have yet. The compiler doesn't resolve symbolic links, which workspaces and Bun's isolated installs rely on, as [module-formats.md](module-formats.md#what-jsn-cannot-do) says.

## Workspaces

```json
{
  "name": "shop",
  "workspaces": ["packages/*"]
}
```

One repository can hold several packages. The root `package.json` lists their folders, with `*`, `**` and `!` patterns, one `jsn install` installs them all, and there is one `bun.lock` at the root. A package depends on another with `"workspace:*"`, and imports it by name. Shared versions go in `"catalog"` and are used with `"catalog:"`. `jsn publish` writes real version numbers in place of both.

`jsn run --filter`, `jsn install --filter`, `jsn add --filter` and the other package commands act on some of the packages.

**Today:** nothing reads `"workspaces"`.

## Code formatter

```sh
jsn fmt                  # format the files in this folder and below
jsn fmt src test/a.ts    # format these
jsn fmt --check          # change nothing, fail when a file needs formatting
```

`jsn fmt` is Bun's `bun fmt`, whose output is Prettier's. It formats JavaScript, TypeScript, JSX, JSON, CSS, HTML, Markdown, YAML and the other languages `bun fmt` takes, and leaves out `node_modules`, lockfiles and what `.gitignore` names. With no settings it uses Prettier's defaults. A project that has a Prettier config or an `.editorconfig` gets the formatting those ask for.

| Option | What it does |
| --- | --- |
| `--check`, `-c` | Writes nothing, and exits with code 1 when a file needs formatting. |
| `--list-different`, `-l` | Like `--check`, but prints only the file names. |
| `--staged` | Formats the files staged in Git and stages them again. |
| `--changed[=<ref>]` | Formats the files that differ from a Git ref, or from the default branch. |
| `--stdin-filepath <path>` | Formats standard input as that file would be, and prints it. |
| `--ignore-pattern <glob>` | Leaves out matching files. |
| `--print-width`, `--tab-width`, `--use-tabs`, `--no-semi`, `--single-quote`, `--trailing-comma` | Prettier's options, under Prettier's names. |
| `--sort-imports` | Sorts and groups the imports. |

It exits with code 0 when all is well, 1 when `--check` found a file to format, and 2 when a file could not be read or parsed.

**Today:** there is no formatter. jsn's parsers drop comments and the source's layout, which a formatter must keep.

## Test runner

```sh
jsn test                       # every test file
jsn test cart checkout         # the test files whose path has one of these words in it
jsn test -t "adds tax"         # the tests whose name matches
jsn test --watch
jsn test --coverage
```

`jsn test` finds the files named `*.test.*`, `*_test.*`, `*.spec.*` and `*_spec.*`, compiles them and runs them. Tests written for another runner run as they are:

| Written for | What works |
| --- | --- |
| Jest | The globals, `@jest/globals`, `expect` with its matchers, `jest.fn`, `jest.spyOn`, `jest.mock`, fake timers and snapshots. |
| Vitest | `import { test, expect, vi } from "vitest"`, with `vi.fn`, `vi.mock` and `vi.hoisted`. |
| Bun | `bun:test`. |
| Mocha | `describe` and `it`, `context` and `specify`, `before` and `after`, the `suite` and `test` style, `this.timeout()` and `done` callbacks, with Chai or `node:assert`. |
| Node.js | `node:test`. |

Test files run in parallel, one worker for each processor core, with no option needed. Each file runs in a process of its own, so no file sees another's globals, modules or mocks. The tests in one file run in order, unless they are marked `test.concurrent`.

| Option | What it does |
| --- | --- |
| `--parallel=<count>` | How many files run at once. The default is the number of processor cores, and 1 runs them one after another. |
| `--test-name-pattern <regex>`, `-t` | Runs only the tests whose full name matches. |
| `--watch` | Runs the tests a change affects each time a file changes. |
| `--timeout <ms>` | The time each test has. The default is 5000. |
| `--bail[=<count>]` | Stops after that many failures, or after one. |
| `--retry <count>` | Runs a failed test again, up to that many times. |
| `--concurrent`, `--max-concurrency <count>` | Treats every test as `test.concurrent`, and sets how many run at once, 20 by default. |
| `--randomize`, `--seed <number>` | Runs the tests in a random order, or in the order a seed gives. |
| `--update-snapshots`, `-u` | Writes the snapshots again. |
| `--coverage` | Reports which lines and functions ran, as text or, with `--coverage-reporter=lcov`, as a file. |
| `--reporter <junit or dots>`, `--reporter-outfile <file>` | Another form of report. |
| `--shard=<index>/<count>` | Runs one part of the test files, to split them over several machines. |
| `--preload <file>` | Runs a file before each test file. |

**Today:** `node:test` works in a compiled program, as [test.md](test.md) explains, but it runs only the one program. `bun:test` is part of [Bun's standard library](bun.md) and isn't built.

## Module mocking

```ts
import { sendEmail } from "./email.ts";
import { signUp } from "./sign-up.ts";

jest.mock("./email.ts", () => ({ sendEmail: jest.fn() }));

test("sends a welcome email", async () => {
  await signUp("sam@example.com");
  expect(sendEmail).toHaveBeenCalledTimes(1);
});
```

A test can replace any module, one of the project's files, a package or a `node:` module, for itself and for everything it imports. There are two ways, both Jest's:

- **In code.** `jest.mock(path, factory)` uses what the factory returns. `vi.mock` is the same, and Bun's `mock.module` works as in Bun. `jest.mock` and `vi.mock` calls run before the file's imports, wherever they are written. `jest.requireActual` and `vi.importActual` give the real module.
- **In a `__mocks__` folder.** `jest.mock("./email.ts")` with no factory uses `__mocks__/email.ts` beside the module. A package's mock goes in a `__mocks__` folder beside `node_modules`, such as `__mocks__/stripe.ts`, and is used without any call.

With no factory and no file in `__mocks__`, `jest.mock` makes the mock itself: the module's functions become mock functions that return `undefined`, and its other values stay in shape. A mock lasts for its test file.

This goes further than Bun, which has no `__mocks__` folder and makes no automatic mocks.

**Today:** there is no module mocking. `node:test`'s `mock` replaces functions, methods, properties and timers. In a program compiled for `jsn test`, each import has to go through a slot that a mock can fill, which an executable has no need of.

## Threads

```ts
import { spawn, channel, Mutex } from "jsn:threads";

const thread = spawn((limit: number) => countPrimes(limit), 10_000_000);
console.log(await thread.join());
```

A program can run its functions on several processor cores at once, inside one process. Threads are protected from each other: each has its own memory, and nothing one thread does can change an object another is using, so there are no data races in ordinary JavaScript code. Threads share data in three ways:

| Way | What it is for |
| --- | --- |
| Arguments and results | `spawn(work, ...args)` copies the arguments into the thread, and `thread.join()` gives a promise for what it returns or throws. |
| `channel()` | Sends messages. It gives a sender and a receiver, either of which can go to another thread. `await sender.send(value)` copies the value, and `for await (const value of receiver)` reads each one. |
| `Mutex` | Keeps one value for all threads. `await mutex.update(fn)` gives `fn` the value and stores what it returns, one thread at a time, and `await mutex.read()` gives a copy. |

Values are copied by the rules of `structuredClone`, and an `ArrayBuffer` can be moved instead with `{ transfer: [buffer] }`. A `SharedArrayBuffer` is shared, not copied, for code that uses `Atomics`.

The compiler checks the function given to `spawn`. It can use its parameters, imports, and the functions and constants at the top level of its module, of which the thread has a copy of its own. Using any other variable from outside is a compile error that names the variable and suggests passing it as an argument.

`Worker` from `node:worker_threads` stays as it is, for code written for Node.js.

**Today:** no JavaScript runs on more than one thread. A `Worker` is a process of its own, as [worker-threads.md](worker-threads.md) explains, and shares no `SharedArrayBuffer` with its parent. The runtime is built with `-fsingle-threaded`, and its event loop, collector and built-ins assume one thread, though all of its state is in one `Runtime`, so each thread could have one.

## Readable errors and call stacks

Every error says what went wrong in plain words, shows the code, and suggests a fix when there is a likely one, in the manner of Rust and Elm. A compile error:

```
error: "./cart.ts" has no export named "total"
  --> src/main.ts:1:10
   |
 1 | import { total } from "./cart.ts";
   |          ^^^^^ not exported by "./cart.ts"
   |
help: "./cart.ts" exports "totalPrice". Did you mean that?
```

An error that no code catches, while the program runs:

```
error: Uncaught TypeError: Cannot read properties of undefined (reading 'price')
  --> src/cart.ts:4:36
   |
 3 | export function totalPrice(items: Item[], extra?: Item) {
 4 |   return sum(items.map(priceOf)) + extra.price;
   |                                    ^^^^^ "extra" is undefined here
   |
call stack, the latest call first:
   totalPrice   src/cart.ts:4:42
   checkout     src/main.ts:12:17
   main module  src/main.ts:20:1
   4 more calls inside packages and Node.js modules (JSN_FULL_STACK=1 shows them)
```

- One compile reports every error it finds, not only the first, in the order of the files.
- The output has colours on a terminal and none in a file or a pipe.
- `--error-format=short` prints each compile error on one line, `<file>:<line>:<column>: <message>`, for editors and scripts.
- `error.stack` stays the text node gives, because programs read it.
- An executable knows the function, file, line and column of each call. It holds no source text, so it shows the lines of code only when the source files are there to read. `jsn run` and `jsn test` always show them.

**Today:** jsn stops at the first compile error and prints it on one line. A compiled program doesn't record its call frames, so an error has no useful call stack. Recording them was put aside on 23 December 2026, as [HANDOVER.md](HANDOVER.md#dropped-to-pick-up-later) says, and this feature needs it.

[error-handling.md](error-handling.md) explains how errors work inside. Most of it is the code as it is today: who finds an error, how a `Diagnostic` and a thrown value travel, uncaught errors and exit codes. These sections of it are the plan:

- [What a compile error report holds](error-handling.md#what-a-compile-error-report-holds): today a `Diagnostic` holds a line, a column and a message.
- [Several errors at once](error-handling.md#several-errors-at-once): today the first error ends the compile.
- [Printing a compile error](error-handling.md#printing-a-compile-error): today `main.zig` prints the one-line form.
- [Call stacks](error-handling.md#call-stacks): today every `stack` ends with the one line `at <anonymous>`.
- [Printing an uncaught error](error-handling.md#printing-an-uncaught-error): today `report_uncaught` writes `Uncaught` and the value as `console.log` shows it, and `smoke_test_remove_crash_reports` looks for a line that starts with that word.
- **Naming what was called.** A call of something that isn't a function gives `undefined is not a function` today, where node names it, `cart.totl is not a function`, so the message itself needs work too.
- [Example messages](error-handling.md#example-messages), and the error examples that [How this fits with matching Node.js](error-handling.md#how-this-fits-with-matching-nodejs) and [Adding or changing an error](error-handling.md#adding-or-changing-an-error) describe.

**This needs many example programs.** Good messages come from looking at real mistakes, so building this feature takes a large set of programs that each cause one error, with the report jsn must print beside each. They are written first, so that they are the specification of the messages, and then they are the tests:

| Programs that cause | What they cover |
| --- | --- |
| Compile errors | Every message the compiler has, about 200, each made in the different ways people make it: brackets, quotes and commas left out, misspelt keywords and names, names declared twice, wrong imports, missing files and packages, `await` in the wrong place, TypeScript syntax, JSON, YAML and CSV files with mistakes, CommonJS and ES modules mixed up, and code jsn refuses, such as `eval`. |
| Several compile errors | Mistakes in one file and in several, and one mistake that causes others, which must give one report. |
| Run-time errors | Every kind of error the runtime throws: properties of `undefined` and `null`, calls of what isn't a function, names that aren't there, constants changed, bad arguments, invalid dates, lengths and JSON, recursion without an end, and the system's errors for files and the network. |
| Errors the program throws | Error classes of its own, properties, a `cause`, an `AggregateError`, and values that aren't errors. |
| Different call stacks | Calls through several files, methods, callbacks of built-in functions, `async` functions, generators, timers, event listeners, packages, workers and threads. |
| Different ways to run | An executable with its source files and without them, `jsn run`, `jsn test`, output to a terminal and to a file. |

`examples/syntax-errors` is a start, with 148 programs for the parser, but it checks only the line of each error. The reports are jsn's own, so they are stored with the programs, and node checks the rest: that it refuses the program too, on the same line, or ends with the same exit code, error name and message.

## Importing data files

```ts
import settings from "./settings.yaml";
import countries from "./countries.csv";
import { database } from "./config.toml";

console.log(countries[0].name);
```

A program can import a data file as a value. The compiler reads and checks the file, so the program holds the data and doesn't need the file when it runs, and a mistake in the file is a compile error that points at the line.

| File | What the import gives |
| --- | --- |
| `.json` | The value. |
| `.jsonc`, `.json5` | The value, from JSON with comments and trailing commas, or from JSON5. |
| `.yaml`, `.yml` | The value, or an array with one value for each document. |
| `.toml` | The value. |
| `.csv`, `.tsv` | An array with one object for each row, whose keys are the names in the first row. Every value is a string. |
| `.xml` | An object, in the form `Bun.XML.parse` gives. |
| `.txt` | The text, as a string. |

- The value is the default export. When it is an object, its top-level keys are named exports too, except for `.json`, which has only the default export, as in node.
- `with { type: "yaml" }` reads a file as another type, whatever its name. The types are `json`, `jsonc`, `json5`, `yaml`, `toml`, `csv`, `tsv`, `xml` and `text`.
- `with { type: "csv", header: "false" }` reads a CSV file with no row of names, and gives an array of strings for each row.
- `import()` and `require` take the same files.

All of these but CSV and TSV are formats Bun imports. Node.js imports only JSON.

**Today:** only `.json` works.

## Zero configuration

Every command works in a folder that holds nothing but source files. jsn has no config file of its own, and needs none for TypeScript, JSX, ES modules or CommonJS, tests, formatting, packages or workspaces.

- `package.json` is read where there is one, for its packages, scripts, module type and workspaces.
- `bunfig.toml` is read where there is one, so a Bun project keeps its `[install]`, `[run]`, `[test]` and `[fmt]` settings. A new project doesn't need it.
- `.npmrc`, `.gitignore`, `.editorconfig` and Prettier's config mean what they mean to other tools.
- An option on the command line wins over a file.

**Today:** the compiler needs no configuration. The rest comes with each feature above.

## Opting in to banned features

Some features are banned from jsn today, such as `eval`. Later, a program that needs one can have it, but only when the person who compiles it asks with a compiler argument. Without the argument jsn refuses the program, as it does now.

```sh
jsn --allow=dynamic-code main.ts app
jsn run --allow=dynamic-code main.ts
```

| Argument | What it allows | What it means for the program |
| --- | --- | --- |
| `--allow=dynamic-code` | `eval`, the `Function` constructors, `node:vm`, `node:repl`, `import()` and `require` of files that weren't compiled in, `module.stripTypeScriptTypes`, `ShadowRealm`, `Bun.build` and `Bun.Transpiler` | The executable holds a compiler, so it is larger, and it can run code nobody saw when it was built. Text from outside that reaches `eval` can take over the program. |
| `--allow=webassembly` | `WebAssembly` and `node:wasi` | The executable holds a compiler for WebAssembly, and makes machine code while it runs. |
| `--allow=native-libraries` | `node:ffi`, `process.dlopen`, native addons (`.node` files), `bun:ffi` and SQLite extensions | The program needs the library's file beside it, so it is no longer one file. A mistake in the library can crash the program or damage its memory. |

Several are given as `--allow=dynamic-code,webassembly`. An executable holds only what its own arguments allow, so one built without them is the same as today.

The error for a banned feature shows the argument and warns what it means:

```
error: eval is not supported unless you allow it
  --> src/main.ts:3:1
   |
 3 | eval(code);
   | ^^^^ compiles and runs text while the program runs
   |
help: to allow it, compile with: --allow=dynamic-code
warning: this puts a compiler in your executable, and lets the program run code
         that nobody saw when it was built. If "code" can come from outside the
         program, someone else can take it over.
```

Where jsn can't see the use until the program runs, such as `(0, eval)(code)`, the `EvalError` names the argument too. When a package is what needs the feature, the error names the package, so that the person can choose another one.

**Today:** all of these are refused and no argument allows them. The bans in [CLAUDE.md](../CLAUDE.md) stay in force until this is built, and the maintainer changes them then. Until that day nothing is added to prepare for it. [scope.md](scope.md#skipped-on-purpose) lists each banned feature with the reason.

## Postponed features

The maintainer postponed these parts of Bun's and Node.js's standard libraries. [bun.md](bun.md) has the number of checks for each part of Bun's.

| Feature | Part of |
| --- | --- |
| `bun:test`, the module a test imports. [`jsn test`](#test-runner) and [module mocking](#module-mocking) have their own sections. | Bun |
| `bun:sqlite` | Bun |
| SQLite itself behind `node:sqlite`, in place of the engine jsn has, which works and stays until then | Node.js |
| `Bun.RedisClient` and `Bun.redis` | Bun |
| `Bun.SQL` | Bun |
| `Bun.S3Client` | Bun |
| `Bun.serve`, with its WebSockets and cookies | Bun |
| `Bun.listen`, `Bun.connect` and `Bun.udpSocket` | Bun |
| `HTMLRewriter` | Bun |
| `Bun.$`, the shell | Bun |
| `Bun.Image` | Bun |
| `Bun.WebView` | Bun |
| `bun:jsc` | Bun |
| TLS: `node:tls`, `node:https` and `http2.createSecureServer`, and `https:` and `wss:` for `fetch` and `WebSocket` | Node.js |
| Public-key crypto in `node:crypto` and the Web Crypto API: keys, signing, X.509, `createMac` and `parsePKCS12` | Node.js |
| OpenSSL itself behind `node:crypto`, in place of the code jsn has, which works and stays until then | Node.js |
| The hashes and `Bun.password` | Bun |
| `node:inspector` | Node.js |
| The profilers, coverage and heap limits of `node:v8` | Node.js |

## What stays out

- `bun -e`, `bun -p`, `bun run -` and `bun repl`, which take a program as text. [Opting in](#opting-in-to-banned-features) is for what a program does, and adds no commands.
- Bun commands that aren't on the maintainer's list: `bun build` with its bundler options, `bun lint`, `bun check`, `bun init`, `bun create` and `bun upgrade`.
- `bun --hot`, which keeps the process and its globals between reloads. `--watch` restarts the program.
- Packages that need a native addon, a `.node` file, unless `--allow=native-libraries` is given. They install, but importing the addon fails, as it does today.
- What Node.js and Bun deprecate, and legacy features. They are left out, not banned, so no argument brings them back.

## Open questions

Each of these was settled one way here so that the docs agree. The maintainer may want another:

- **The lockfile:** jsn uses `bun.lock`. Its own `jsn.lock` would keep the two tools apart, but then a project could not use both.
- **The bottom of a call stack:** node's `error.stack` ends with calls inside node's own loader, such as `at ModuleJob.run (node:internal/modules/esm/module_job:343:25)`. jsn has no such loader. The docs leave these lines out, which is a difference from node that needs the maintainer's word.
- **Reload:** `--watch` restarts the program, as in Node.js and Bun. Swapping the changed code into the running program would keep its state, as `bun --hot` does.
- **Threads:** they are a new module, `jsn:threads`, beside `Worker`. The other way is to run `Worker` itself on threads and add nothing new.
- **CSV values:** every value is a string, since a CSV file has no types. Turning `12` into a number would also turn a phone number or a postcode into one.
- **`import()` with a name worked out at run time:** `jsn run` finds the same modules an executable does, so a program that runs also builds. It could load any file on disk instead, as Node.js does.
- **`process.argv`:** under `jsn run` the program's arguments start at `argv[2]`, as in Node.js, and in an executable they start at `argv[1]`, as today. Giving executables a second entry too would make `argv.slice(2)` work in both.
- **`.env` files:** jsn reads one only when `--env-file` names it, as Node.js does. Bun reads `.env` without being asked.
