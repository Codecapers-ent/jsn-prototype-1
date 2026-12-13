# Built-in object examples

Small programs that each use one part of the ECMAScript 2025 built-in objects and print what they found with `console.log`. Each one is compiled by jsn to a native executable, and its smoke test checks that the executable prints exactly what node printed for the same program.

## Layout

```
examples/builtins/
├── <area>/                 One folder per built-in area, such as array, promise or typed-arrays.
│   ├── <name>.js           An example: an ES module that is the entry of one program.
│   ├── <name>.out          The exact standard output the example must print.
│   └── <name>.exit-code    The exit code, for an example that ends with an uncaught error.
└── README.md               This file.
```

Each area has a smoke test, `scripts/test-builtins-<area>.sh`, which compiles and runs every example in the folder that has a `.out` file. An example without a `.exit-code` file must exit with code 0. Other files in a folder, such as the JSON file the json area imports, are data the examples read.

## Running the tests

```sh
zig build
scripts/test-builtins-array.sh zig-out/bin/jsn
```

[test-examples.sh](../../scripts/test-examples.md) runs the smoke test of every area together with the other smoke tests.

## Adding an example

1. Write `examples/builtins/<area>/<name>.js`: a comment block that describes what the example shows, then code that prints with `console.log`.
2. Make its `.out` file with node v22, running a copy of the example as an ES module outside the repository, since the repository holds no `.mjs` file and no `package.json`:

   ```sh
   mkdir -p /tmp/builtins-example
   cp examples/builtins/<area>/* /tmp/builtins-example/
   cp examples/builtins/<area>/<name>.js /tmp/builtins-example/<name>.mjs
   node /tmp/builtins-example/<name>.mjs > examples/builtins/<area>/<name>.out
   echo $?
   ```

3. When the exit code printed is not 0, write it to `examples/builtins/<area>/<name>.exit-code`.
4. Run the example again with node v24 and check that it prints the same output. A difference shows output that depends on the node version, which the example must not use.

An example that uses an ES2025 feature that node v22 lacks gets its `.out` file from node v24 instead, and its comment block names node v24.

## What an example prints

The output must be the same on every run and on every platform, so the examples print only what the specification, or the way node prints values with `console.log`, fixes exactly.

- A random value prints only as the result of a check on it, such as whether it lies in range.
- Dates use `Date.UTC`, the `getUTC` and `setUTC` methods and ISO strings with a zone, so the time zone of the machine leaves the output unchanged.
- Text comes from the methods whose output the specification fixes, which leaves out the locale methods such as `toLocaleString`.
- A `Math` function whose last bits vary between math libraries prints through `toFixed(10)`.
- An error prints its message, its name, or the first line of its stack, since the rest of the stack names files and lines.
- `Function.prototype.toString` prints only functions written in the example, whose text the specification fixes.
- The host functions the examples call are `console`, the timers and `queueMicrotask`.
- Timers whose callbacks print in a set order have delays at least 100 ms apart when set in the same callback, or each sets the next, so a slow machine prints the same order.
