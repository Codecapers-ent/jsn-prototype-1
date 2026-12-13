# test-async-unsettled-top-level-await.sh

A smoke test of asynchronous code. Every `.js` file in `examples/async/unsettled-top-level-await`, searched recursively, is an example, the modules that other examples import included. The test runs each example live with node v22 as an ES module, compiles it with the given compiler and runs the executable, both from the example's folder, and checks that the executable prints the same standard output and standard error as node, the same lines in the same order when both streams go to one file, and exits with the same code. Each example is run again with a standard output that every write fails on, and the executable must then exit with the same code and print the same standard error as node. No stored output is read.

The examples cover a top-level await that never settles, in the entry module and in an imported module: the program ends with exit code 13 and node's warning on standard error.

```sh
zig build
scripts/test-async-unsettled-top-level-await.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example, with the differences from node for a failure, and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [../examples/async/README.md](../examples/async/README.md) covers adding an example.
