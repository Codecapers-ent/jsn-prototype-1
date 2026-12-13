# test-async-unhandled-non-error.sh

A smoke test of asynchronous code. It checks each example in `examples/async/unhandled-non-error` against node, live: node v22 runs the example as an ES module from the example's folder, the given compiler compiles it and the executable runs from the same folder. The two must print the same standard output and the same standard error, the same lines in the same order when both streams go to one file, and exit with the same code, also when every write to standard output fails. No stored output is read, so the folder holds only the `.js` files.

The examples cover unhandled rejections whose reason is not an Error: a string, a plain object thrown from an async function, and undefined. Each program ends with exit code 1 after printing what ran before it, with node's message naming the reason on standard error.

```sh
zig build
scripts/test-async-unhandled-non-error.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It needs node v22 on the `PATH`. It prints `PASS` or `FAIL` for each example, with the differences from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.
