# jsn-prototype-1

jsn is a compiler, written in Zig, that parses JavaScript and turns a subset of it into a native executable for Linux, macOS or Windows, on x86_64 or aarch64 (64-bit Arm). Its parser reads the whole grammar of an ECMAScript 2025 module, and it encodes the machine code and writes the ELF, Mach-O or PE file itself. A program can span several files: functions call each other, in the same file or across files with `import` and `export`. [docs/language.md](docs/language.md) defines the grammar the parser reads and the part of it the compiler compiles.

## Requirements

| Tool | Needed for |
| --- | --- |
| One of the platforms in [Platforms](#platforms) | Running the compiler and the executables it writes. |
| Zig, at the version `mise.toml` locks | Building and unit testing. |
| `bash` | The smoke and performance tests. On Windows, the Git Bash that comes with Git for Windows. |
| `kcov` and `jq` | The coverage check only, on Linux x86_64. |

## Platforms

jsn runs on each of these platforms and writes executables for each of them. The [Test Compiler workflow](docs/workflows/test-compiler.md) builds the compiler and runs the unit, smoke and performance tests on every one, on the GitHub Actions runner in the table.

| Target | Operating system and processor | Executable | GitHub Actions runner |
| --- | --- | --- | --- |
| `x86_64-linux` | Linux on x86_64 | Static ELF that makes Linux system calls. | `ubuntu-24.04` |
| `aarch64-linux` | Linux on aarch64 | Static ELF that makes Linux system calls. | `ubuntu-24.04-arm` |
| `x86_64-macos` | macOS on Intel | Mach-O that calls `write` and `exit` in libSystem, ad-hoc signed. | `macos-15-intel` |
| `aarch64-macos` | macOS on Apple silicon | Mach-O that calls `write` and `exit` in libSystem, ad-hoc signed. | `macos-15` |
| `x86_64-windows` | Windows on x86_64 | PE console program that calls `GetStdHandle`, `WriteFile` and `ExitProcess` in kernel32.dll. | `windows-2025` |
| `aarch64-windows` | Windows on Arm | PE console program that calls `GetStdHandle`, `WriteFile` and `ExitProcess` in kernel32.dll. | `windows-11-arm` |

The target names are the ones Zig's own `-target` option uses. [docs/how-it-works.md](docs/how-it-works.md#the-executable) explains how jsn writes each executable.

## Build

```sh
zig build
```

This writes the compiler to `zig-out/bin/jsn`, and `zig-out/bin/measure`, which the large-file smoke test and the performance tests run each compile under to measure its time and peak memory on every platform.

## Use

The first command runs the compiler, which reads `examples/hello.js` and writes the executable `zig-out/hello`. The second command runs `zig-out/hello`, which prints `Hello, world!`.

```sh
zig-out/bin/jsn examples/hello.js zig-out/hello
./zig-out/hello
```

A program in several files compiles the same way, from its entry module. The compiler reads every file the entry module imports, directly or through other imports, from paths relative to the importing file. It loads up to 10 files at once, and `--parallel` sets how many. It writes an executable for the platform it runs on, and `--target` picks another, so one machine can build executables for every platform.

```sh
zig-out/bin/jsn examples/imports/main.js zig-out/imports
./zig-out/imports
zig-out/bin/jsn --parallel 4 examples/many-modules/main.js zig-out/many-modules
zig-out/bin/jsn --target aarch64-macos examples/hello.js zig-out/hello-mac
```

`--parse` prints the syntax tree of one file instead, in the format [docs/language.md](docs/language.md#printing-the-syntax-tree) describes, so any JavaScript module can be checked against the parser's grammar:

```sh
zig-out/bin/jsn --parse examples/syntax/classes.js
```

```
jsn [--parallel <count>] [--target <target>] <source.js> <executable>
jsn --parse <source.js>
```

| Argument | Required | What it does |
| --- | --- | --- |
| `--parallel <count>` | No | The most files to load at once, a whole number from 1 to 256. The default is 10. The executable is the same whatever the count. |
| `--target <target>` | No | The platform to write the executable for, one of the targets in [Platforms](#platforms). The default is the platform jsn runs on. |
| `--parse` | No | Parses `<source.js>` alone and prints its syntax tree to standard output, instead of compiling. It takes no other option and no `<executable>`. |
| `<source.js>` | Yes | The entry module of the jsn program to compile, or the file to parse with `--parse`. |
| `<executable>` | Yes, without `--parse` | The file to write the executable to. jsn sets its executable permission on Linux and macOS. On Windows, give the name an `.exe` ending to run it from the Command Prompt or PowerShell. Git Bash runs it without one. |

jsn streams each source file and never holds a whole file in memory, so a file can be any size. It exits with code 0 when it writes the executable, 1 when a file cannot be read or written or the program has an error, and 2 when the arguments are wrong, including a `--parallel` count that is not a whole number from 1 to 256 or a `--target` that is not in [Platforms](#platforms). An error in the program is printed as `<file>:<line>:<column>: <message>`, where `<file>` is the module the error is in.

## How it works

```mermaid
flowchart LR
    source[/"main.js and the<br>files it imports"/] --> tokenizer
    subgraph jsn["jsn compiler"]
        tokenizer["Tokenizer"] --> parser["Parser"] --> resolver["Resolver"] --> code_generator["Code generator"]
        parser -. "module paths<br>to load" .-> tokenizer
    end
    code_generator --> executable[/"hello<br>ELF, Mach-O or PE executable"/]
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
| `scripts/test-syntax.sh zig-out/bin/jsn` | The smoke test for `examples/syntax/`: parses each example with `--parse` and checks that it prints exactly the tree in the `.tree` file beside it. Run `zig build` first. |
| `scripts/test-syntax-errors.sh zig-out/bin/jsn` | The smoke test for `examples/syntax-errors/`: parses each example with `--parse` and checks that it prints exactly the error in the `.error` file beside it and exits with code 1. Run `zig build` first. |
| `scripts/test-compiled-syntax.sh zig-out/bin/jsn` | The smoke test for `examples/compiled-syntax/main.js`, which uses comments, semicolons and escapes, and for a module with an item outside the compiled grammar. Run `zig build` first. |
| `scripts/test-large-file.sh zig-out/bin/jsn` | Compiles a generated program whose files are far larger than the memory the compiler may use, and checks the output and the compiler's peak memory. Run `zig build` first. |
| `scripts/test-targets.sh zig-out/bin/jsn` | Compiles `examples/hello.js` for every target in [Platforms](#platforms) and checks that each executable has the file format and processor of its target. It runs only by hand, before a push: the workflows build and test each platform on its own runner. Run `zig build` first. |
| `scripts/test-coverage.sh tmp/coverage` | Runs the unit tests and one compile under kcov and fails unless every line of `src/` ran. |
| `scripts/test-unit.sh tmp/unit-tests` | Every unit test, with an overview of the results by test file. |
| `scripts/test-examples.sh zig-out/bin/jsn tmp/examples` | Every smoke test at once, with an overview of the results. Run `zig build` first. |
| `scripts/test-performance.sh tmp/release/bin/jsn tmp/performance` | Every performance test, one at a time, against the time and memory targets in [docs/performance.md](docs/performance.md). Run `zig build -Doptimize=ReleaseFast --prefix tmp/release` first. |

Each script has a `.md` file beside it with its arguments. Every test runs on every platform in [Platforms](#platforms), except the coverage check, which runs on Linux x86_64. The smoke tests compile each example for the platform they run on, run it and check the platform's own exit codes. The [Test Compiler workflow](docs/workflows/test-compiler.md) runs the unit tests, the smoke tests and the performance tests on every platform, and the coverage check, on every push to `main` and on pull requests, and shows an overview of each on the run page.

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
│   ├── many-modules/main.js    Imports many modules that share one more, for parallel loading.
│   ├── compiled-syntax/main.js Uses comments, semicolons and escapes in a program that compiles.
│   ├── syntax/                 Holds modules that cover the parser's grammar, each with its tree.
│   └── syntax-errors/          Holds modules that each break one rule, each with its error.
├── scripts/                    Holds the test scripts, their shared steps and the coverage check.
└── src/                        Holds the compiler's source.
    ├── main.zig                Is the entry point: reads the arguments, opens files and writes the executable.
    ├── measure.zig             Runs a command and writes its wall time and peak memory, for the tests.
    └── lib/                    Holds the compiler library that main.zig calls.
        ├── compiler.zig        Loads the modules in parallel from a queue, then resolves and generates.
        ├── worker-allocator.zig Gives each loading worker an allocator of its own, with no lock.
        ├── tokenizer.zig       Reads a source stream one token at a time.
        ├── syntax-tree.zig     Defines the ESTree nodes of one top-level item.
        ├── parser.zig          Parses one top-level item at a time and holds the parser's shared steps.
        ├── parse-statements.zig Parses statements. Each parse-<area>.zig file parses one area of the grammar.
        ├── syntax-tree-printer.zig Prints a syntax tree for --parse.
        ├── module-builder.zig  Builds the tree in ast.zig from the items the compiled grammar covers.
        ├── ast.zig             Defines the tree of imports, functions and calls the later stages read.
        ├── resolver.zig        Resolves each import and call to the function it names.
        ├── target.zig          Names the platforms jsn writes executables for.
        ├── code-generator.zig  Lays out the executable for a target and writes its parts in order.
        ├── x86-64-code.zig     Writes the x86_64 code for each part, for Linux, macOS and Windows.
        ├── aarch64-code.zig    Writes the aarch64 code for each part, for Linux, macOS and Windows.
        ├── x86-64-encoder.zig  Encodes the x86_64 instructions the code uses.
        ├── aarch64-encoder.zig Encodes the aarch64 instructions the code uses.
        ├── elf-header.zig      Encodes the ELF headers of a Linux executable.
        ├── macho-file.zig      Encodes the Mach-O headers, load commands and link edit data of a macOS executable.
        ├── macho-code-signature.zig Encodes the ad-hoc code signature of a macOS executable.
        ├── pe-file.zig         Encodes the PE headers and import table of a Windows executable.
        └── chunked-reader.zig  Serves bytes from memory a few at a time, for the unit tests only.
```

Each source file has its unit tests beside it, in the file of the same name ending in `.test.zig`.
