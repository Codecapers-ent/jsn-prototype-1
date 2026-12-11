# jsn-prototype-1

jsn is a compiler, written in Zig, that turns a small subset of JavaScript into a native Linux x86_64 executable. It encodes the machine code and writes the ELF file itself. The language covers what `examples/hello.js` uses and is defined in [docs/language.md](docs/language.md).

## Requirements

| Tool | Needed for |
| --- | --- |
| Linux on x86_64 | Running the compiler and the executables it writes. |
| Zig, at the version `mise.toml` locks | Building and unit testing. |
| `kcov` and `jq` | The coverage check only. |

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

| Argument | Required | What it does |
| --- | --- | --- |
| `<source.js>` | Yes | The jsn program to compile. |
| `<executable>` | Yes | The file to write the executable to. jsn sets its executable permission. |

jsn exits with code 0 when it writes the executable, 1 when a file cannot be read or written or the source has a syntax error, and 2 when the arguments are wrong. A syntax error is printed as `<file>:<line>:<column>: <message>`.

## How it works

```mermaid
flowchart LR
    source[/"hello.js"/] --> tokenizer
    subgraph jsn["jsn compiler"]
        tokenizer["Tokenizer"] --> parser["Parser"] --> code_generator["Code generator"]
    end
    code_generator --> executable[/"hello<br>Linux x86_64 executable"/]
    executable -- "./hello" --> output(["Hello, world!"])
```

The compiler tokenizes the source, parses it into a syntax tree and generates the executable from the tree. [docs/how-it-works.md](docs/how-it-works.md) covers the stages, memory, errors, the layout of the executable and the tests, with diagrams.

## Test

| Command | What it tests |
| --- | --- |
| `zig build test` | Every unit test. |
| `scripts/test-hello-world.sh zig-out/bin/jsn` | The smoke test: compiles `examples/hello.js`, runs the executable and checks its output and exit code. Run `zig build` first. |
| `scripts/test-coverage.sh tmp/coverage` | Runs the unit tests and one compile under kcov and fails unless every line of `src/` ran. |

Each script has a `.md` file beside it with its arguments.

## Layout

```
.
├── build.zig                   Builds the compiler and the unit tests.
├── docs/language.md            Defines the jsn language in EBNF.
├── docs/how-it-works.md        Explains how the compiler and the executables it writes work.
├── examples/hello.js           Is the example program the compiler is built for.
├── scripts/                    Holds the smoke test and the coverage check.
└── src/                        Holds the compiler's source.
    ├── main.zig                Is the entry point: reads the source file and writes the executable.
    └── lib/                    Holds the compiler library that main.zig calls.
        ├── compiler.zig        Runs the tokenizer, the parser and the code generator in order.
        ├── tokenizer.zig       Splits the source into tokens.
        ├── parser.zig          Parses the tokens into the tree in ast.zig.
        ├── code-generator.zig  Builds the executable from the tree.
        ├── x86-64-encoder.zig  Encodes the x86_64 instructions the code generator uses.
        └── elf-header.zig      Encodes the ELF headers of the executable.
```

Each source file has its unit tests beside it, in the file of the same name ending in `.test.zig`.
