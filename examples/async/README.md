# Asynchronous code examples

JavaScript programs that prove jsn compiles asynchronous code: promises, async functions, async generators, `for await`, timers, top-level await, and the exit code of a program that ends at an unhandled rejection. Each program prints what it does with `console.log`, and the compiled executable must behave exactly like node running the same program.

## Layout

```
examples/async/
└── <feature>/                 One folder per feature, such as job-ordering or promise-combinators.
    ├── <example>.js           A program that uses the feature and prints what happens, in order.
    └── lib/                   Modules that the programs of the folder import.
```

Every `.js` file in a feature folder, searched recursively, is an example, and its smoke test checks each one against node live: node v24 runs the example as an ES module, jsn compiles it and the executable runs, both from the example's folder, and the two must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes, also when every write to standard output fails. A module that another example imports is checked as an entry too, since node runs it as one. A program that ends at an uncaught error or an unhandled rejection must write the same standard error and exit code as node.

## Writing an example

Every example is an ECMAScript 2025 module, so it runs in strict mode. It uses the language, its built-in objects, `console.log`, `setTimeout`, `setInterval`, their clear functions and `queueMicrotask`, and prints the same output on every run and every platform, so that node's output on any machine is the output the executable must match. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines.

The order of the lines may depend on the rules of the event loop, never on how fast the machine runs. Microtasks always run before the next timer, and timers set in the same turn run in the order of their delays when they are set shortest first, since a pause between two calls of `setTimeout` can then only make the longer timer later. Either rule decides the order however busy the machine is. A timer set inside another timer's callback is late by as long as that callback was late, so when its order against an earlier timer matters, give every timer of the race the same delay, which makes them run in the order they were set, or leave hundreds of milliseconds between their due times. Several examples wait in ticks, one timer of the same delay after another, for this reason.

An example is just its `.js` file. To check one against node, build jsn and give the example to [test-smoke.sh](../../scripts/test-smoke.md):

```sh
zig build
scripts/test-smoke.sh zig-out/bin/jsn examples/async/<feature>/<example>.js
```

Run the example with node too, to check the program prints what it should, and run it a few times, once while the machine is busy, to check the output never changes.

## Testing

Each feature folder has a smoke test, `scripts/test-async-<feature>.sh`, which checks every example in the folder against node live, as [Layout](#layout) describes. A new example in an existing folder is picked up without changing the script. A new folder needs its own script and `.md`, copied from an existing pair.

```sh
zig build
scripts/test-async-job-ordering.sh zig-out/bin/jsn
```

`scripts/test-smoke.sh zig-out/bin/jsn` runs every smoke test, these included, and `scripts/test-smoke.sh zig-out/bin/jsn examples/async/<feature>` checks one folder.
