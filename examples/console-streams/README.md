# Console stream examples

Small programs that write to both of the console's streams: `console.log`, `info`, `debug`, `table` and `dir` write to standard output, and `console.error`, `warn` and a failed `assert` write to standard error. Each one is compiled by jsn to a native executable, and its smoke test checks it against node live: the executable must write exactly what node writes to each stream, the same order of lines across both, and the same exit codes, also when every write to standard output fails.

## Layout

```
examples/console-streams/
├── <name>.js           An example: an ES module that is the entry of one program.
└── README.md           This file.
```

## Running the test

```sh
zig build
scripts/test-console-streams.sh zig-out/bin/jsn
scripts/test-smoke.sh zig-out/bin/jsn examples/console-streams/<name>.js
```

The smoke test runs each example with node v22 as an ES module, compiles it with jsn and runs the executable, both from the example's folder, and compares standard output, standard error, both streams in one file and the exit codes. [test-smoke.sh](../../scripts/test-smoke.md) checks one example, as above, or runs every smoke test when given only the compiler.

## Adding an example

An example is just its `.js` file.

1. Write `examples/console-streams/<name>.js`: a comment block that describes what the example shows, then code that writes to both streams.
2. Check it against node v22 with `scripts/test-smoke.sh zig-out/bin/jsn examples/console-streams/<name>.js`, after `zig build`.
3. Run it a few times with `node --experimental-default-type=module <name>.js 2>&1` from its folder and check that the order of the lines never changes. When it changes between runs, the example must change.

The output must not hold a stack trace, a file path or a time, since those differ between machines. Timers whose callbacks print in a set order have delays at least 100 ms apart when set in the same callback.
