# test-async-functions.sh

A smoke test of async functions. It runs each `.js` file in `examples/async-functions` and its subfolders with node v22, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. A file that another example imports is checked as an entry too, since node runs it as one.

The examples cover async function declarations, expressions, arrow functions and methods (static and private ones too), awaits one after another and all at once, await of plain values and thenables, try, catch and finally around await, the promise state that a return or a throw leads to, the order of awaits against then callbacks, `queueMicrotask` and `setTimeout`, async functions in loops and in recursion, async generators, errors passed up through several levels, and a program that ends with exit code 1 at an unhandled rejection.

```sh
zig build
scripts/test-async-functions.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v22 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. With no argument it prints its usage and exits with code 2. [examples/async-functions/README.md](../examples/async-functions/README.md) covers adding an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
