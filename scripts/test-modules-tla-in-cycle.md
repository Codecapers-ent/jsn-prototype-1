# test-modules-tla-in-cycle.sh

A smoke test of modules. It checks each example in `examples/modules/tla-in-cycle` against node, live: node v24 runs the example as an ES module from the example's folder, the given compiler compiles it and the executable runs from the same folder. The two must print the same standard output and the same standard error, the same lines in the same order when both streams go to one file, and exit with the same code, also when every write to standard output fails. No stored output is read, so the folder holds only the `.js` files.

The examples cover top-level await inside a cycle of imports: a module in the cycle waits for a timer, a sibling module that waits for nothing runs meanwhile, the other module of the cycle runs only once the waiting one has finished, and the entry runs last. Every `.js` file in the folder is checked as an entry, so each module of the cycle is also run as the entry, which changes which module of the cycle runs first.

```sh
zig build
scripts/test-modules-tla-in-cycle.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It needs node v24 on the `PATH`. It prints `PASS` or `FAIL` for each example, with the differences from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.
