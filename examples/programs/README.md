# Program examples

Larger JavaScript programs, each split into several modules, that combine many features of the language and its built-in objects the way real programs do: a calculator, a todo list, a bank ledger, Dijkstra's algorithm, a Markdown converter, a simulated HTTP router and others. Each program prints what it computes with `console.log`, and the compiled executable must behave exactly like node running the same program.

## Layout

```
examples/programs/
└── <program>/                 One folder per program.
    ├── <program>.js           The entry module, which the compiler is given.
    └── lib/                   The modules the entry module imports.
```

Every `.js` file in a program's folder, searched recursively, is an example, and its smoke test checks each one against node live: node v26 runs the example as an ES module, jsn compiles it and the executable runs, both from the example's folder, and the two must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes, also when every write to standard output fails. A module that another example imports is checked as an entry too, since node runs it as one.

## Writing a program

Every module is an ECMAScript 2025 module, so it runs in strict mode. It uses only the language, its built-in objects and the timer functions, and prints the same output on every run and every platform, so that node's output on any machine is the output the executable must match. So its output depends on its own code alone, and on no clock, random numbers or locale. The last digit of some `Math` functions, such as `Math.sin`, differs between engines, so a program rounds their results with `toFixed`, or uses only `+`, `-`, `*`, `/` and `Math.sqrt`, whose results every engine rounds the same way. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines. A program that uses timers follows the rules on timer order in [the asynchronous examples' README](../async/README.md).

A program is just its `.js` files. To check one against node, build jsn and give the program's folder to [test-smoke.sh](../../scripts/test-smoke.md):

```sh
zig build
scripts/test-smoke.sh zig-out/bin/jsn examples/programs/<program>
```

Run the program with node too, to check it prints what it should.

## Testing

Each program has a smoke test, `scripts/test-programs-<program>.sh`, which checks every `.js` file in the program's folder against node live, as [Layout](#layout) describes. A new program needs its own script and `.md`, copied from an existing pair.

```sh
zig build
scripts/test-programs-calculator.sh zig-out/bin/jsn
```

`scripts/test-smoke.sh zig-out/bin/jsn` runs every smoke test, these included.
