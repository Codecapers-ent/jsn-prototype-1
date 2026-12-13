# jsn-prototype-1

jsn is a compiler, written in Zig, that turns a small subset of JavaScript into a native Linux x86_64 executable. It encodes the machine code and writes the ELF file itself. A program can span several files: functions call each other, in the same file or across files with `import` and `export`. The language covers what the programs in `examples/` use and is defined in [docs/language.md](docs/language.md).

## Requirements

| Tool | Needed for |
| --- | --- |
| Linux on x86_64 | Running the compiler and the executables it writes. |
| Zig, at the version `mise.toml` locks | Building and unit testing. |
| `kcov` and `jq` | The coverage check only. |
| GNU `time` | The large-file smoke test only, to measure the compiler's peak memory. |

## Build

```sh
zig build
```

This writes the compiler to `zig-out/bin/jsn`.

## Use

The first command runs the compiler, which reads `examples/hello.js` and writes the executable `zig-out/hello`. The second command runs `zig-out/hello`, which prints `Hello, world!`.

```sh
zig-out/bin/jsn examples/hello.js zig-out/hello
./zig-out/hello
```

A program in several files compiles the same way, from its entry module. The compiler reads every file the entry module imports, directly or through other imports, from paths relative to the importing file. It loads up to 10 files at once, and `--parallel` sets how many.

```sh
zig-out/bin/jsn examples/imports/main.js zig-out/imports
./zig-out/imports
zig-out/bin/jsn --parallel 4 examples/many-modules/main.js zig-out/many-modules
```

```
jsn [--parallel <count>] <source.js> <executable>
```

| Argument | Required | What it does |
| --- | --- | --- |
| `--parallel <count>` | No | The most files to load at once, a whole number from 1 to 256. The default is 10. The executable is the same whatever the count. |
| `<source.js>` | Yes | The entry module of the jsn program to compile. |
| `<executable>` | Yes | The file to write the executable to. jsn sets its executable permission. |

jsn streams each source file and never holds a whole file in memory, so a file can be any size. It exits with code 0 when it writes the executable, 1 when a file cannot be read or written or the program has an error, and 2 when the arguments are wrong, including a `--parallel` count that is not a whole number from 1 to 256. An error in the program is printed as `<file>:<line>:<column>: <message>`, where `<file>` is the module the error is in.

## How it works

```mermaid
flowchart LR
    source[/"main.js and the<br>files it imports"/] --> tokenizer
    subgraph jsn["jsn compiler"]
        tokenizer["Tokenizer"] --> parser["Parser"] --> resolver["Resolver"] --> code_generator["Code generator"]
        parser -. "module paths<br>to load" .-> tokenizer
    end
    code_generator --> executable[/"hello<br>Linux x86_64 executable"/]
    executable -- "./hello" --> output(["Hello, world!"])
```

The compiler tokenizes and parses the entry module and every module it imports into syntax trees, resolves each call to the function it names, and generates the executable from the trees. [docs/how-it-works.md](docs/how-it-works.md) covers the stages, memory, errors, the layout of the executable and the tests, with diagrams.

## Test

| Command | What it tests |
| --- | --- |
| `zig build test` | Every unit test. |
| `scripts/test-hello-world.sh zig-out/bin/jsn` | The smoke test for `examples/hello.js`: compiles it, runs the executable and checks its output and exit code. Run `zig build` first. |
| `scripts/test-functions.sh zig-out/bin/jsn` | The smoke test for `examples/functions.js`, which calls functions in the same file. Run `zig build` first. |
| `scripts/test-imports.sh zig-out/bin/jsn` | The smoke test for `examples/imports/main.js`, which calls functions imported from other files. Run `zig build` first. |
| `scripts/test-imports-anywhere.sh zig-out/bin/jsn` | The smoke test for `examples/imports-anywhere/main.js`, which has imports between functions and after the entry call. Run `zig build` first. |
| `scripts/test-import-cycle.sh zig-out/bin/jsn` | The smoke test for `examples/import-cycle/main.js`, whose modules import each other. Run `zig build` first. |
| `scripts/test-call-chain.sh zig-out/bin/jsn` | The smoke test for `examples/call-chain/main.js`, which calls through three imported modules and back. Run `zig build` first. |
| `scripts/test-shared-module.sh zig-out/bin/jsn` | The smoke test for `examples/shared-module/main.js`, where three modules import the same one. Run `zig build` first. |
| `scripts/test-recursion.sh zig-out/bin/jsn` | The smoke test for `examples/recursion.js`, whose functions call each other until the stack runs out. Run `zig build` first. |
| `scripts/test-many-modules.sh zig-out/bin/jsn` | The smoke test for `examples/many-modules/main.js`, which imports many modules. It compiles it with several `--parallel` counts and checks every executable is the same. Run `zig build` first. |
| `scripts/test-large-file.sh zig-out/bin/jsn` | Compiles a generated program whose files are far larger than the memory the compiler may use, and checks the output and the compiler's peak memory. Needs GNU `time`. Run `zig build` first. |
| `scripts/test-coverage.sh tmp/coverage` | Runs the unit tests and one compile under kcov and fails unless every line of `src/` ran. |
| `scripts/test-unit.sh tmp/unit-tests` | Every unit test, with an overview of the results by test file. |
| `scripts/test-examples.sh zig-out/bin/jsn tmp/examples` | Every smoke test at once, with an overview of the results. Run `zig build` first. |
| `scripts/test-performance.sh tmp/release/bin/jsn tmp/performance` | Every performance test, one at a time, against the time and memory targets in [docs/performance.md](docs/performance.md). Run `zig build -Doptimize=ReleaseFast --prefix tmp/release` first. Needs GNU `time`. |

Each script has a `.md` file beside it with its arguments. The [Test Compiler workflow](docs/workflows/test-compiler.md) runs the unit tests, the smoke tests, the coverage check and the performance tests on every push to `main` and on pull requests, and shows an overview of each on the run page.

## Layout

```
.
├── .github/workflows/          Holds the Test Compiler workflow.
├── build.zig                   Builds the compiler and the unit tests.
├── docs/language.md            Defines the jsn language in EBNF.
├── docs/how-it-works.md        Explains how the compiler and the executables it writes work.
├── docs/performance.md         Lists the performance targets the performance tests hold the compiler to.
├── docs/workflows/             Describes each GitHub Actions workflow.
├── examples/                   Holds the example programs, each with a smoke test in scripts/.
│   ├── hello.js                Prints one line from one function.
│   ├── functions.js            Calls functions in the same file.
│   ├── recursion.js            Has two functions that call each other until the stack runs out.
│   ├── imports/main.js         Calls functions imported from greetings.js and parting/farewells.js.
│   ├── imports-anywhere/main.js Imports between functions and after the entry call.
│   ├── import-cycle/main.js    Calls back and forth between two modules that import each other.
│   ├── call-chain/main.js      Calls through three imported modules and back.
│   ├── shared-module/main.js   Calls one module that three others import.
│   └── many-modules/main.js    Imports many modules that share one more, for parallel loading.
├── scripts/                    Holds the test scripts, their shared steps and the coverage check.
└── src/                        Holds the compiler's source.
    ├── main.zig                Is the entry point: reads the arguments, opens files and writes the executable.
    └── lib/                    Holds the compiler library that main.zig calls.
        ├── compiler.zig        Loads the modules in parallel from a queue, then resolves and generates.
        ├── tokenizer.zig       Reads a source stream one token at a time.
        ├── parser.zig          Parses the tokens into the tree in ast.zig.
        ├── resolver.zig        Resolves each import and call to the function it names.
        ├── code-generator.zig  Builds the executable from the tree.
        ├── x86-64-encoder.zig  Encodes the x86_64 instructions the code generator uses.
        ├── elf-header.zig      Encodes the ELF headers of the executable.
        └── chunked-reader.zig  Serves bytes from memory a few at a time, for the unit tests only.
```

Each source file has its unit tests beside it, in the file of the same name ending in `.test.zig`.
