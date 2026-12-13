# Program examples

Larger JavaScript programs, each split into several modules, that combine many features of the language and its built-in objects the way real programs do: a calculator, a todo list, a bank ledger, Dijkstra's algorithm, a Markdown converter, a simulated HTTP router and others. Each program prints what it computes with `console.log`, and node's output for the same program is the exact output the compiled executable must print.

## Layout

```
examples/programs/
└── <program>/                 One folder per program.
    ├── <program>.js           The entry module, which the compiler is given.
    ├── <program>.out          The exact standard output node prints for the program.
    └── lib/                   The modules the entry module imports.
```

An example is a `.js` file with a `.out` file of the same name beside it. A `.js` file without a `.out` file is a module that an example imports. An example without a `.exit-code` file must exit with code 0.

## Writing a program

Every module is an ECMAScript 2025 module, so it runs in strict mode. It uses only the language, its built-in objects and the timer functions, and prints the same output on every run and every platform, so that one `.out` file holds for every target. So its output depends on its own code alone, and on no clock, random numbers or locale. The last digit of some `Math` functions, such as `Math.sin`, differs between engines, so a program rounds their results with `toFixed`, or uses only `+`, `-`, `*`, `/` and `Math.sqrt`, whose results every engine rounds the same way. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines. A program that uses timers follows the rules on timer order in [the asynchronous examples' README](../async/README.md).

To make a program's `.out` file, run it with node as a module from a copy outside the repository, where a `package.json` makes node treat `.js` files as modules:

```sh
mkdir -p /tmp/program-example
cp -r examples/programs/<program> /tmp/program-example/
echo '{"type":"module"}' > /tmp/program-example/package.json
(cd /tmp/program-example/<program> && node <program>.js) > examples/programs/<program>/<program>.out
echo $?
```

When node exits with a code other than 0, write that code to `<program>.exit-code`. Read the `.out` file before adding it, to check the program printed what it should.

## Testing

Each program has a smoke test, `scripts/test-programs-<program>.sh`, which compiles the program, runs it, and compares its standard output with the `.out` file byte for byte and its exit code with the expected one. A new program needs its own script and `.md`, copied from an existing pair.

```sh
zig build
scripts/test-programs-calculator.sh zig-out/bin/jsn
```

[test-examples.sh](../../scripts/test-examples.md) runs every smoke test, these included.
