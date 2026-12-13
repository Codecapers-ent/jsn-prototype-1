# test-async-promise-misuse.sh

A smoke test of asynchronous code. It checks each example in `examples/async/promise-misuse` against node, live: node v22 runs the example as an ES module from the example's folder, the given compiler compiles it and the executable runs from the same folder. The two must print the same standard output and the same standard error, the same lines in the same order when both streams go to one file, and exit with the same code, also when every write to standard output fails. No stored output is read, so the folder holds only the `.js` files.

The example covers the errors the Promise built-ins throw when they are misused: Promise called without new, an executor that is not a function or is missing, then and finally called on something that is not a promise, the static methods resolve, all and reject called with a this value that is not a constructor, and a promise resolved with itself. It prints only the name of each error, not its message, because the wording of messages differs between engines.

```sh
zig build
scripts/test-async-promise-misuse.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It needs node v22 on the `PATH`. It prints `PASS` or `FAIL` for each example, with the differences from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.
