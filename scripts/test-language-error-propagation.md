# test-language-error-propagation.sh

A smoke test of how errors propagate. It compiles each example in `examples/language/error-propagation` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends with an uncaught exception or an unhandled rejection, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover a stack overflow from unbounded recursion, which throws a RangeError that a catch block can handle, and errors thrown by getters, which propagate out of property access, spread, destructuring, Object.assign and JSON.stringify after the getters before them have run.

```sh
zig build
scripts/test-language-error-propagation.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/language/README.md](../examples/language/README.md) says how to add an example and make its `.out` file.
