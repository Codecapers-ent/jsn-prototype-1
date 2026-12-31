# jsn-prototype-1

A JavaScript/TypeScript to native compiler for all platforms aiming for compatibility with Node.js and Bun.

jsn is a compiler, written in Zig, that compiles the whole of JavaScript, as ECMAScript 2025 defines it for modules, to native executables for Linux or macOS on x86_64 or aarch64 (64-bit Arm), or for Windows on x86_64. Each executable holds the program as machine code and the jsn runtime, written in Zig, which gives the program its garbage-collected values, objects, built-ins, promises and event loop. The program runs as machine code from start to end, never interpreted and with no bytecode virtual machine. [docs/language.md](docs/language.md) defines the language and [docs/how-it-works.md](docs/how-it-works.md) explains how jsn compiles it.

## What jsn does

```sh
jsn run main.ts           # run a program
jsn run main.ts --watch   # run it again on each change
jsn main.ts app           # build an executable
jsn test                  # run the tests
jsn fmt                   # format the code
jsn add zod               # add a package
```

- **Runs programs directly.** [`jsn run`](docs/run.md) starts a JavaScript or TypeScript program as fast as Node.js or Bun does, with live reload, and runs the scripts in `package.json`, across a whole workspace with `--filter`.
- **Builds executables.** Each is one native file that needs nothing else to run, for any of the [platforms](#platforms).
- **Manages packages.** [`jsn install`](docs/package-manager.md) works as Bun's package manager does, with workspaces and the same lockfile.
- **Tests.** [`jsn test`](docs/test-runner.md) runs tests written for Jest, Vitest, Mocha, Bun or `node:test`, in parallel, with easy mocking of modules.
- **Formats.** [`jsn fmt`](docs/formatter.md) gives the same output as Prettier.
- **Explains mistakes.** [Errors](docs/errors.md) show the code, say what is wrong and suggest a fix, and errors at run time have a readable call stack.
- **Imports data.** JSON, YAML, TOML, CSV and other [data files](docs/data-imports.md) can be imported as values.
- **Runs threads.** [`jsn:threads`](docs/threads.md) runs functions on several processor cores, protected from each other, with channels between them.
- **Needs no configuration.** Everything above works in a folder that holds only source files. [docs/configuration.md](docs/configuration.md) lists what can be set.

## Getting started

Each guide goes from getting jsn to a program of your own, built as an executable:

- [New to jsn](docs/getting-started.md)
- [For Node.js users](docs/getting-started-node.md)
- [For Bun users](docs/getting-started-bun.md)
- [For web developers](docs/getting-started-web.md)
- [For TypeScript developers](docs/getting-started-typescript.md)

## Compatibility

jsn aims to run every program as Node.js v26 runs it, and to give Bun's standard library too. This is where it stands:

| Area | What works | What is not there yet |
| --- | --- | --- |
| JavaScript | The whole of ECMAScript 2025, as ES modules and CommonJS, with `Temporal` and `Intl`. | Locale data for languages other than English. |
| TypeScript | TypeScript files compile directly, enums, namespaces and decorators included. | Type checking: jsn erases the types without checking them. |
| Node.js | Most of the standard library, such as files, streams, processes, workers, sockets, HTTP, `fetch`, SQLite and the test runner. | TLS, and so `https:` requests and servers, public-key cryptography, `node:inspector` and the profilers of `node:v8`. |
| Bun | Only what Node.js has too. | Bun's own standard library: the `Bun` global, the `bun:*` modules and the rest. |

jsn leaves out on purpose what would need code compiled while a program runs, such as `eval`, `node:vm` and WebAssembly, native libraries, such as `node:ffi`, and what Node.js deprecates.

- [docs/scope.md](docs/scope.md) lists each feature, and each one left out with the reason.
- [docs/compatibility.md](docs/compatibility.md) explains how the compatibility checks measure jsn against Node.js and Bun.
- [docs/remaining-work.md](docs/remaining-work.md) shows everything left to do, with a count and a size for each part.

## Requirements

| Tool | Needed for |
| --- | --- |
| One of the platforms in [Platforms](#platforms) | Running the compiler and the executables it writes. |
| Zig, at the version `mise.toml` locks | Building and unit testing. |
| node v26, with `npm` | The smoke tests, the compatibility checklists and the [completion percentage](#completion-percentage). |
| `bash` | The smoke and performance tests. On Windows, the Git Bash that comes with Git for Windows. |
| `kcov` and `jq` | The coverage check only, on Linux x86_64. |

## Platforms

jsn runs on each of these platforms and writes executables for each of them. The [test workflows](docs/workflows/test-compiler.md), one for each platform, build the compiler and run the unit, smoke and performance tests on every one, on the GitHub Actions runner in the table.

| Target | Operating system and processor | Executable | GitHub Actions runner |
| --- | --- | --- | --- |
| `x86_64-linux` | Linux on x86_64 | Static ELF that makes Linux system calls. | `ubuntu-24.04` |
| `aarch64-linux` | Linux on aarch64 | Static ELF that makes Linux system calls. | `ubuntu-24.04-arm` |
| `x86_64-macos` | macOS on Intel | Mach-O that calls libSystem, ad-hoc signed. | `macos-15-intel` |
| `aarch64-macos` | macOS on Apple silicon | Mach-O that calls libSystem, ad-hoc signed. | `macos-15` |
| `x86_64-windows` | Windows on x86_64 | PE console program that calls kernel32.dll. | `windows-2025` |

jsn does not run on Windows on aarch64 and writes no executables for it.

The target names are the ones Zig's own `-target` option uses. [docs/executables.md](docs/executables.md) explains how jsn writes each executable.

## Build

```sh
zig build
```

This builds the runtime package for each processor, then writes the compiler, with both packages inside it, to `zig-out/bin/jsn`, and `zig-out/bin/measure`, which the large-file smoke test and the performance tests run each compile under to measure its time and peak memory on every platform.

## Install

`zig-out/bin/jsn` is one self-contained file: it needs no other file beside it to compile for any target. To install it, copy that one file into a folder on your `PATH`, such as `~/.local/bin`:

```sh
cp zig-out/bin/jsn ~/.local/bin/jsn
```

A symbolic link to `zig-out/bin/jsn` works too, and stays up to date each time you build. [scripts/test-self-contained-compiler.sh](scripts/test-self-contained-compiler.md) checks that a copy of jsn alone compiles and runs a program and writes an executable for every target.

## Completion percentage

One script prints how complete jsn is on the machine it runs on, as a percentage. It builds the compiler, runs the six compatibility checklists and adds them up. jsn can behave differently on each platform, so the figure is for that platform alone, and the script names it; the Linux test workflows work out their own figures in their run summaries, and the Windows and Mac workflows will again once their checklists are back on ([test-compiler.md](docs/workflows/test-compiler.md)):

```sh
scripts/check-completion.sh
```

It needs Zig, node v26 and, on macOS, `brew install coreutils`, and says what is missing before it starts. [scripts/check-completion.md](scripts/check-completion.md) shows how to use it, and [docs/compatibility.md](docs/compatibility.md) explains what the percentage counts.

## Use

### Run a program

```sh
zig-out/bin/jsn run examples/hello.js
```

This compiles `examples/hello.js` and runs it at once, and it prints `Hello, world!`. Once jsn is [installed](#install), the command is `jsn run`.

| Command | What it does | Explained in |
| --- | --- | --- |
| `jsn run <file or script>` | Runs a program, or a script of `package.json`. `--watch` runs a program again on each change, and `--filter` runs a script in several packages. | [docs/run.md](docs/run.md) |
| `jsn test` | Runs the tests. | [docs/test-runner.md](docs/test-runner.md) |
| `jsn fmt` | Formats the code. | [docs/formatter.md](docs/formatter.md) |
| `jsn install`, `jsn add`, `jsn remove`, `jsn update` and more | Manages packages. | [docs/package-manager.md](docs/package-manager.md) |
| `jsn <source.js> <executable>` | Builds an executable. | [Build an executable](#build-an-executable) |

### Build an executable

The first command compiles `examples/hello.js` to the executable `zig-out/hello`. The second command runs it, and it prints `Hello, world!`.

```sh
zig-out/bin/jsn examples/hello.js zig-out/hello
./zig-out/hello
```

A program in several files compiles the same way, from its entry module. The compiler reads every file the entry module imports, directly or through other imports, from paths relative to the importing file, and compiles them all into the one executable. It loads up to 10 files at once, and `--parallel` sets how many. It writes an executable for the platform it runs on, and `--target` picks another, so one machine can build executables for every platform.

```sh
zig-out/bin/jsn examples/imports/main.js zig-out/imports
./zig-out/imports
zig-out/bin/jsn --parallel 4 examples/many-modules/main.js zig-out/many-modules
zig-out/bin/jsn --target aarch64-macos examples/hello.js zig-out/hello-mac
```

`--parse` prints the syntax tree of one file instead, in the format [docs/language.md](docs/language.md#printing-the-syntax-tree) describes, so a tree can be checked against acorn's:

```sh
zig-out/bin/jsn --parse examples/syntax/classes.js
```

```
jsn [--parallel <count>] [--target <target>] [--error-format <format>] [--timings] [--runtime-parts] <source.js> <executable>
jsn --parse <source.js>
```

| Argument | Required | What it does |
| --- | --- | --- |
| `--parallel <count>` | No | The most files to load at once, a whole number from 1 to 256. The default is 10. The executable is the same whatever the count. |
| `--target <target>` | No | The platform to write the executable for, one of the targets in [Platforms](#platforms). The default is the platform jsn runs on. |
| `--error-format <format>` | No | `full`, the default, prints each error with the code it is in. `short` prints each on one line, as `<file>:<line>:<column>: <message>`. |
| `--timings` | No | Prints how long each stage of the compile took on standard error once the executable is written: loading (reading, parsing, lowering and making the machine code of every module), resolving, laying out, generating, freeing and writing, then the total. |
| `--runtime-parts` | No | Prints, on standard output, each part of the runtime the executable holds, the largest first: its size in bytes, its name and why it is there, the chain of references back to the runtime function the program's code calls and the file, line and column of the first call, or to `jsn_runtime_start`, which starts every program. A part is a function, a piece of data or a string of the runtime; the linker leaves out every part the program cannot reach ([docs/tree-shaking.md](docs/tree-shaking.md)). What each part of the runtime needs is listed in `src/runtime/graph.zon`, which `zig build` checks ([docs/runtime-graph.md](docs/runtime-graph.md)). |
| `--parse` | No | Parses `<source.js>` alone and prints its syntax tree to standard output, instead of compiling. It takes no other option and no `<executable>`. |
| `<source.js>` | Yes | The entry module of the jsn program to compile, or the file to parse with `--parse`. A file with the name of a command, such as `run`, needs its path: `./run`. |
| `<executable>` | Yes, without `--parse` | The file to write the executable to. jsn sets its executable permission on Linux and macOS. On Windows, give the name an `.exe` ending to run it from the Command Prompt or PowerShell. Git Bash runs it without one. |

jsn streams each source file and never holds a whole file in memory, so a file can be any size. A JSON module, and a module with an `await` that it reads again for its source lines, are the exceptions. It exits with code 0 when it writes the executable, 1 when a file cannot be read or written or the program has a syntax or link error, and 2 when the arguments are wrong, including a `--parallel` count that is not a whole number from 1 to 256 or a `--target` that is not in [Platforms](#platforms). An error in the program is printed with its file, line and column and the code it is in, as [docs/errors.md](docs/errors.md) shows.

## Limitations

jsn compiles programs ahead of time and leaves out a few features that would need a compiler or large data in every executable. [docs/scope.md](docs/scope.md) lists what is in scope, with a tick for each feature that is complete, and every feature skipped on purpose, with why. The main ones:

- `eval` is not supported: a direct `eval(...)` is a compile-time error and the global `eval` function throws an `EvalError`.
- The `Function`, `AsyncFunction`, `GeneratorFunction` and `AsyncGeneratorFunction` constructors throw an `EvalError` for source text, since they would compile it at run time. `new Function()` with no arguments still makes an empty function.
- Bun's standard library is a goal and is not built yet: there is no `Bun` global and there are no `bun:*` modules. [docs/bun.md](docs/bun.md) lists the work.
- `Intl` and the `toLocaleString` family have locale data for English only, and write node's `en-US` form when a program asks for another locale. [docs/intl.md](docs/intl.md) explains it.

[docs/language.md](docs/language.md) gives the details.

## How it works

```mermaid
flowchart LR
    source[/"main.js and the<br>modules it imports"/] --> parser
    subgraph jsn["jsn compiler"]
        parser["Tokenizer and parser"] --> scopes["Scope analysis"] --> lowering["Lowering to IR"] --> backend["x86-64 or aarch64 backend"] --> linker["Linker"]
        image[("Runtime image")] --> linker
    end
    linker --> executable[/"hello<br>ELF, Mach-O or PE executable"/]
    executable -- "./hello" --> output(["Hello, world!"])
```

The compiler parses each module one top-level item at a time, analyses its scopes, lowers each function to IR and generates machine code from the IR. The linker places the code of every module and the parts of the prebuilt runtime the program can reach into one executable. [docs/how-it-works.md](docs/how-it-works.md) explains the compiler, and [docs/runtime.md](docs/runtime.md) explains the runtime: NaN-boxed values, the garbage collector, objects, closures, exceptions, coroutines for [generators and async functions](docs/async.md), [the event loop](docs/event-loop.md) and the built-ins.

## Test

One command runs the build, the unit tests and the smoke tests, each when its files changed since it last passed, as [what-changed](docs/what-changed.md) decides. `--force` runs all three, `--only <target>` runs any other test target, and `--plan` prints which would run and runs nothing. The pre-commit hook runs the same script.

```sh
scripts/test-everything.sh
scripts/test-everything.sh --force
```

It needs what `mise install` installs from `mise.toml`, and kcov on Linux for the coverage check. Each suite can also run on its own, as below.

Install node v26 and run `zig build`, then run every smoke test with one command:

```sh
scripts/test-smoke.sh zig-out/bin/jsn
```

To check one folder of examples, or one example, give its path after the compiler:

```sh
scripts/test-smoke.sh zig-out/bin/jsn examples/builtins/date
scripts/test-smoke.sh zig-out/bin/jsn examples/builtins/date/<name>.js
```

Each smoke test runs every example live under node v26 and compiles and runs it with jsn, both from the example's folder. The jsn executable must match node exactly in these:

| Compared | How |
| --- | --- |
| Standard output | Written to its own file. |
| Standard error | Written to its own file. |
| Order of lines | Standard output and standard error written to one file. |
| Exit codes | The exit code of each of the runs. |
| Failed writes | A run whose every write to standard output fails, compared on its standard error and exit code. |

Node is the only reference: the smoke tests read no stored output, except the two that check what jsn does not support (`eval` and the `Function` constructors), where node's behaviour is not jsn's. When node ends with an uncaught error or a crash, its report (which holds the absolute file path, source lines and node's version) is left out of the comparison, as is jsn's report; the exit code and every other line are still compared. `examples/package.json` sets `"type": "module"`, so node runs every example as an ES module, as jsn compiles it. The syntax tests compare the tree of `--parse` with acorn's, so run `scripts/install-acorn.sh` first.

| Command | What it tests |
| --- | --- |
| `scripts/test-everything.sh` | The build, the unit tests and the smoke tests, each when its files changed since it last passed, or all three with `--force`; `--plan` only lists them. |
| `zig build test` | Every unit test, of the compiler and of the runtime. |
| `zig build test-file -Dtest-files=src/runtime/builtins/node-stream.test.zig,src/runtime/builtins/node-web-streams.test.zig` | The unit tests of the test files named, comma separated, built into one test binary with what they import. `-Dtest-file=<path>` names one file. Add `-Dtest-filter=<text>` to run only the tests whose names hold the text. |
| `scripts/test-coverage.sh tmp/coverage` | Runs the unit tests and one compile under kcov and fails unless every line of `src/` ran. |
| `scripts/test-smoke.sh zig-out/bin/jsn` | Every smoke test: runs each example under node v26 and compiled with jsn, and compares the two. Run `zig build` first. |
| `scripts/test-examples.sh zig-out/bin/jsn tmp/examples` | Every smoke test, with each one's log and an overview of the results written to `tmp/examples`. Run `zig build` first. |
| `scripts/test-performance.sh tmp/release-safe/bin/jsn tmp/performance` | Every performance test, against the targets in [docs/performance.md](docs/performance.md). Run `zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe` first. |
| `scripts/check-test262-parser.sh zig-out/bin/jsn tmp/test262-parser` | Checks the parser against Test262 and acorn. CI runs it on Linux x86_64. |
| `scripts/check-completion.sh` | Prints the project's [completion percentage](#completion-percentage): builds the compiler and runs the six checklists below. |
| `scripts/check-conformance.sh zig-out/bin/jsn tmp/compat-conformance` | Runs the JavaScript conformance checklist, Test262's tests of the language, under jsn and node. |
| `scripts/check-compat-esm.sh zig-out/bin/jsn tmp/compat-esm` | Checks how much of ECMAScript jsn gives, against the ECMAScript compatibility table and `compat/esm`, as a checklist. A failed check never fails it. |
| `scripts/check-compat-stdlib.sh zig-out/bin/jsn tmp/compat-stdlib` | Checks how much of the JavaScript standard library jsn gives, against every built-in that MDN's browser compatibility data lists, as a checklist. A failed check never fails it. |
| `scripts/check-compat-node.sh zig-out/bin/jsn tmp/compat-node` | Checks how much of Node.js jsn gives, against node's API documentation and `compat/node`, as a checklist. A failed check never fails it. |
| `scripts/check-compat-bun.sh zig-out/bin/jsn tmp/compat-bun` | Checks how much of [Bun's standard library](docs/bun.md) jsn gives, against Bun 1.4.5's own type definitions and `compat/bun`, as a checklist. A failed check never fails it. |
| `scripts/check-compat-typescript.sh zig-out/bin/jsn tmp/compat-typescript` | Checks how much of TypeScript jsn gives, against the TypeScript Handbook's chapters in `compat/typescript` and TypeScript's conformance tests, as a checklist. A failed check never fails it. |

[docs/testing.md](docs/testing.md) explains every kind of test and how to add one. Each script has a `.md` file beside it with its arguments. The [test workflows](docs/workflows/test-compiler.md), one for each platform, run the unit, smoke and performance tests on every platform, and the coverage check, on every push to `main` and on pull requests, but not on one that changes only documentation.

## Layout

```
.
├── .github/workflows/          Holds the five test workflows, one per platform.
├── build.zig                   Builds the runtime images, the compiler and the unit tests.
├── docs/                       Holds the docs.
│   ├── language.md             Defines the language jsn compiles and its grammar in EBNF.
│   ├── how-it-works.md         Explains how the compiler turns modules into an executable.
│   ├── runtime.md              Explains the runtime linked into every executable.
│   ├── run.md                  Explains jsn run: programs, live reload and package.json scripts.
│   ├── package-manager.md      Explains the package manager and workspaces.
│   ├── test-runner.md          Explains jsn test and mocking modules.
│   ├── formatter.md            Explains jsn fmt.
│   ├── future-features.md      Lists the planned features.
│   ├── remaining-work.md       Shows everything left to do, with a count and a size for each part.
│   ├── testing.md              Explains the unit, smoke, performance and compatibility tests.
│   ├── compatibility.md        Explains how the compatibility checks measure jsn against node and Bun.
│   ├── bun.md                  Explains the goal of giving Bun's standard library.
│   ├── performance.md          Lists the performance targets the performance tests hold the compiler to.
│   └── workflows/              Describes each GitHub Actions workflow.
├── examples/                   Holds the example programs, each checked against node by a smoke test.
├── scripts/                    Holds the test scripts, their shared steps and the Test262 checks.
└── src/
    ├── main.zig                Is the entry point: reads the arguments and writes the executable.
    ├── measure.zig             Runs a command and writes its wall time and peak memory, for the tests.
    ├── lib/                    Holds the compiler: tokenizer, parser, scope analysis, lowering, backends and linker.
    └── runtime/                Holds the runtime that every executable carries.
        └── builtins/           Holds the built-in objects, one area per file.
```

Each source file has its unit tests beside it, in the file of the same name ending in `.test.zig`.
