# Async function examples

JavaScript programs that prove jsn compiles async functions: declarations, expressions, arrow functions and methods, await of promises, plain values and thenables, try, catch and finally around await, the order in which awaits run against other jobs, async generators, and the exit code of a program that ends at an unhandled rejection. Each program prints what it does with `console.log`, and the compiled executable must behave exactly like node running the same program.

## Layout

```
examples/async-functions/
└── <example>.js           A program that uses async functions and prints what happens, in order.
```

Every `.js` file in the folder, searched recursively, is an example, and its smoke test checks each one against node live: node v26 runs the example as an ES module, jsn compiles it and the executable runs, both from the example's folder, and the two must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes, also when every write to standard output fails. A module that another example imports is checked as an entry too, since node runs it as one. A program that ends at an uncaught error or an unhandled rejection must write the same standard error and exit code as node.

## Writing an example

Every example is an ECMAScript 2025 module, so it runs in strict mode. It uses the language, its built-in objects, `console.log`, `setTimeout`, `setInterval`, their clear functions and `queueMicrotask`, and prints the same output on every run and every platform, so that node's output on any machine is the output the executable must match. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines.

The order of the lines may depend on the rules of the event loop, never on how fast the machine runs. [examples/async/README.md](../async/README.md) gives the rules for timers that make the order certain. In short: timers of the same delay run in the order they were set, and timers whose order depends on their delays have due times hundreds of milliseconds apart.

An example is just its `.js` file. To check one against node, build jsn and give the example to [test-smoke.sh](../../scripts/test-smoke.md):

```sh
zig build
scripts/test-smoke.sh zig-out/bin/jsn examples/async-functions/<example>.js
```

Run the example with node too, to check the program prints what it should, and run it a few times, once while the machine is busy, to check the output never changes.

## Testing

[test-async-functions.sh](../../scripts/test-async-functions.md) checks every example in the folder against node live, as [Layout](#layout) describes. A new example is picked up without changing the script.

```sh
zig build
scripts/test-async-functions.sh zig-out/bin/jsn
```

`scripts/test-smoke.sh zig-out/bin/jsn` runs every smoke test, this one included.
