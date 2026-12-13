# Async function examples

JavaScript programs that prove jsn compiles async functions: declarations, expressions, arrow functions and methods, await of promises, plain values and thenables, try, catch and finally around await, the order in which awaits run against other jobs, async generators, and the exit code of a program that ends at an unhandled rejection. Each program prints what it does with `console.log`, and node's output for the same program is the exact output the compiled executable must print.

## Layout

```
examples/async-functions/
├── <example>.js           A program that uses async functions and prints what happens, in order.
├── <example>.out          The exact standard output node prints for the program.
└── <example>.exit-code    The exit code of a program that ends at an uncaught error or an unhandled rejection.
```

An example is a `.js` file with a `.out` file of the same name beside it. An example without a `.exit-code` file must exit with code 0. The smoke test compares standard output and the exit code, and leaves standard error out, because the text an engine writes there for an uncaught error differs between engines.

## Writing an example

Every example is an ECMAScript 2025 module, so it runs in strict mode. It uses the language, its built-in objects, `console.log`, `setTimeout`, `setInterval`, their clear functions and `queueMicrotask`, and prints the same output on every run and every platform, so that one `.out` file holds for every target. A program that shows an error catches it and prints its `name`, or the `message` of an error it threw itself, because the messages of errors the engine throws differ between engines.

The order of the lines may depend on the rules of the event loop, never on how fast the machine runs. [examples/async/README.md](../async/README.md) gives the rules for timers that make the order certain. In short: timers of the same delay run in the order they were set, and timers whose order depends on their delays have due times hundreds of milliseconds apart.

To make an example's `.out` file, run it with node as a module from a copy outside the repository, where a `package.json` makes node treat `.js` files as modules:

```sh
mkdir -p /tmp/async-functions-example
cp -r examples/async-functions /tmp/async-functions-example/
echo '{"type":"module"}' > /tmp/async-functions-example/package.json
(cd /tmp/async-functions-example/async-functions && node <example>.js) > examples/async-functions/<example>.out
echo $?
```

When node exits with a code other than 0, the program ended at an uncaught error or an unhandled rejection: write that code to `<example>.exit-code`. Read the `.out` file before adding it, to check the program printed what it should, and run the program a few times, once while the machine is busy, to check the output never changes.

## Testing

[test-async-functions.sh](../../scripts/test-async-functions.md) compiles every example in the folder, runs it, and compares its standard output with the `.out` file byte for byte and its exit code with the expected one. A new example is picked up without changing the script.

```sh
zig build
scripts/test-async-functions.sh zig-out/bin/jsn
```

[test-examples.sh](../../scripts/test-examples.md) runs every smoke test, this one included.
