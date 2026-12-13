# test-async-functions.sh

A smoke test of async functions. It compiles each example in `examples/async-functions` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends at an unhandled rejection, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover async function declarations, expressions, arrow functions and methods (static and private ones too), awaits one after another and all at once, await of plain values and thenables, try, catch and finally around await, the promise state that a return or a throw leads to, the order of awaits against then callbacks, `queueMicrotask` and `setTimeout`, async functions in loops and in recursion, async generators, errors passed up through several levels, and a program that ends with exit code 1 at an unhandled rejection.

```sh
zig build
scripts/test-async-functions.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. With no argument it prints its usage and exits with code 2. [examples/async-functions/README.md](../examples/async-functions/README.md) covers adding an example and making its `.out` file.
