# Asynchronous code examples

JavaScript programs that prove jsn compiles asynchronous code: promises, async functions, async generators, `for await`, timers, top-level await, and the exit code of a program that ends at an unhandled rejection. Each program prints what it does with `console.log`, and node's output for the same program is the exact output the compiled executable must print.

## Layout

```
examples/async/
└── <feature>/                 One folder per feature, such as job-ordering or promise-combinators.
    ├── <example>.js           A program that uses the feature and prints what happens, in order.
    ├── <example>.out          The exact standard output node prints for the program.
    ├── <example>.exit-code    The exit code of a program that ends at an uncaught error or an unhandled rejection.
    └── lib/                   Modules that the programs of the folder import.
```

An example is a `.js` file with a `.out` file of the same name beside it. A `.js` file without a `.out` file is a module that an example imports. An example without a `.exit-code` file must exit with code 0. The smoke tests compare standard output and the exit code, and leave standard error out, because the text an engine writes there for an uncaught error differs between engines.

## Writing an example

Every example is an ECMAScript 2025 module, so it runs in strict mode. It uses the language, its built-in objects, `console.log`, `setTimeout`, `setInterval`, their clear functions and `queueMicrotask`, and prints the same output on every run and every platform, so that one `.out` file holds for every target. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines.

The order of the lines may depend on the rules of the event loop, never on how fast the machine runs. Microtasks always run before the next timer, and timers set in the same turn run in the order of their delays when they are set shortest first, since a pause between two calls of `setTimeout` can then only make the longer timer later. Either rule decides the order however busy the machine is. A timer set inside another timer's callback is late by as long as that callback was late, so when its order against an earlier timer matters, give every timer of the race the same delay, which makes them run in the order they were set, or leave hundreds of milliseconds between their due times. Several examples wait in ticks, one timer of the same delay after another, for this reason.

To make an example's `.out` file, run it with node as a module from a copy outside the repository, where a `package.json` makes node treat `.js` files as modules:

```sh
mkdir -p /tmp/async-example
cp -r examples/async/<feature> /tmp/async-example/
echo '{"type":"module"}' > /tmp/async-example/package.json
(cd /tmp/async-example/<feature> && node <example>.js) > examples/async/<feature>/<example>.out
echo $?
```

When node exits with a code other than 0, the program ended at an uncaught error or an unhandled rejection: write that code to `<example>.exit-code`. Read the `.out` file before adding it, to check the program printed what it should, and run the program a few times, once while the machine is busy, to check the output never changes.

## Testing

Each feature folder has a smoke test, `scripts/test-async-<feature>.sh`, which compiles every example in the folder, runs it, and compares its standard output with the `.out` file byte for byte and its exit code with the expected one. A new example in an existing folder is picked up without changing the script. A new folder needs its own script and `.md`, copied from an existing pair.

```sh
zig build
scripts/test-async-job-ordering.sh zig-out/bin/jsn
```

[test-examples.sh](../../scripts/test-examples.md) runs every smoke test, these included.
