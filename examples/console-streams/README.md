# Console stream examples

Small programs that write to both of the console's streams: `console.log`, `info`, `debug`, `table` and `dir` write to standard output, and `console.error`, `warn` and a failed `assert` write to standard error. Each one is compiled by jsn to a native executable, and its smoke test checks what the executable writes to each stream and the order of the lines across both.

## Layout

```
examples/console-streams/
├── <name>.js           An example: an ES module that is the entry of one program.
├── <name>.out          The exact standard output the example must write.
├── <name>.err          The exact standard error the example must write.
├── <name>.all          Both streams written to one file, in the order the example wrote them.
├── <name>.exit-code    The exit code, for an example that ends with an uncaught error.
└── README.md           This file.
```

## Running the test

```sh
zig build
scripts/test-console-streams.sh zig-out/bin/jsn
```

[console-streams-lib.sh](../../scripts/console-streams-lib.md) holds the steps the test runs.

## Adding an example

1. Write `examples/console-streams/<name>.js`: a comment block that describes what the example shows, then code that writes to both streams.
2. Make its files with node v22, running a copy of the example as an ES module outside the repository, since the repository holds no `.mjs` file and no `package.json`:

   ```sh
   mkdir -p /tmp/console-streams-example
   cp examples/console-streams/<name>.js /tmp/console-streams-example/<name>.mjs
   cd /tmp/console-streams-example
   node <name>.mjs > <name>.out 2> <name>.err
   echo $?
   for run in 1 2 3; do node <name>.mjs > <name>.all.$run 2>&1; done
   cmp <name>.all.1 <name>.all.2 && cmp <name>.all.1 <name>.all.3
   ```

3. When the `cmp` commands pass, copy `<name>.out`, `<name>.err` and `<name>.all.1`, as `<name>.all`, beside the example. When they fail, the order of the lines changes between runs, and the example must change.
4. When the exit code printed is not 0, write it to `examples/console-streams/<name>.exit-code`.

The output must not hold a stack trace, a file path or a time, since those differ between machines. Timers whose callbacks print in a set order have delays at least 100 ms apart when set in the same callback.
