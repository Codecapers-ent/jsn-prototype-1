# Built-in object examples

Small programs that each use one part of the ECMAScript 2025 built-in objects and print what they found with `console.log`. Each one is compiled by jsn to a native executable, and its smoke test checks that the executable behaves exactly like node running the same program.

## Layout

```
examples/builtins/
├── <area>/                 One folder per built-in area, such as array, promise or typed-arrays.
│   └── <name>.js           An example: an ES module that is the entry of one program.
└── README.md               This file.
```

Each area has a smoke test, `scripts/test-builtins-<area>.sh`, which checks every `.js` file in the folder, searched recursively, against node live: node v26 runs the example as an ES module, jsn compiles it and the executable runs, both from the example's folder, and the two must write the same standard output, the same standard error, the same lines in the same order when both streams go to one file, and the same exit codes, also when every write to standard output fails. Other files in a folder, such as the JSON file the json area imports, are data the examples read.

## Running the tests

```sh
zig build
scripts/test-builtins-array.sh zig-out/bin/jsn
scripts/test-smoke.sh zig-out/bin/jsn examples/builtins/date
scripts/test-smoke.sh zig-out/bin/jsn examples/builtins/<area>/<name>.js
```

[test-smoke.sh](../../scripts/test-smoke.md) checks one folder or one example, as above, and with only the compiler runs the smoke test of every area together with the other smoke tests.

## Adding an example

An example is just its `.js` file.

1. Write `examples/builtins/<area>/<name>.js`: a comment block that describes what the example shows, then code that prints with `console.log`.
2. Check it against node v26, which the area's smoke test then does on every run:

   ```sh
   zig build
   scripts/test-smoke.sh zig-out/bin/jsn examples/builtins/<area>/<name>.js
   ```

3. Run the example with node v26 too, with `node <name>.js` from its folder, and check that it prints the same output. A difference shows output that depends on the node version, which the example must not use.

## What an example prints

The output must be the same on every run and on every platform, so the examples print only what the specification, or the way node prints values with `console.log`, fixes exactly.

- A random value prints only as the result of a check on it, such as whether it lies in range.
- Dates use `Date.UTC`, the `getUTC` and `setUTC` methods and ISO strings with a zone, so the time zone of the machine leaves the output unchanged.
- Text comes from the methods whose output the specification fixes, or from `Intl` with an English locale, which is the only locale data jsn has. The `toLocaleString` methods stay out.
- A `Math` function whose last bits vary between math libraries prints through `toFixed(10)`.
- An error prints its message, its name, or the first line of its stack, since the rest of the stack names files and lines.
- `Function.prototype.toString` prints only functions written in the example, whose text the specification fixes.
- The host functions the examples call are `console`, the timers and `queueMicrotask`.
- Timers whose callbacks print in a set order have delays at least 100 ms apart when set in the same callback, or each sets the next, so a slow machine prints the same order.
