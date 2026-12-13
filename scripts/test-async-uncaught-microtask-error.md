# test-async-uncaught-microtask-error.sh

A smoke test of async code. It compiles each example in `examples/async/uncaught-microtask-error` with the given compiler and runs the executable, and runs the same example live under node v24 as an ES module, both from the example's folder. It checks that the two print the same standard output, the same standard error and the same lines in the same order when both streams go to one file, and exit with the same code, also when every write to standard output fails. No stored output is read, so node must be on the PATH.

The examples cover an error thrown in a queueMicrotask callback that nothing catches, which ends the program with exit code 1 before any timer runs.

```sh
zig build
scripts/test-async-uncaught-microtask-error.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.
