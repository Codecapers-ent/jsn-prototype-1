# test-modules-live-bindings.sh

A smoke test of modules. It compiles each example in `examples/modules/live-bindings` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends with an uncaught exception or an unhandled rejection, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover imports that are live bindings to the exporting module's variables, read through named imports, namespaces, re-exports and default exports, and assignments to imports that throw.

```sh
zig build
scripts/test-modules-live-bindings.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/modules/README.md](../examples/modules/README.md) covers adding an example and making its `.out` file.
