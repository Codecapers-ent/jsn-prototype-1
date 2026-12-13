# test-builtins-console-extras.sh

A smoke test of the built-in objects. It compiles each example in `examples/builtins/console-extras` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends with an uncaught exception or an unhandled rejection, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover `console.groupCollapsed`, which indents the lines after it like `console.group`, and `console.dirxml`, which prints its arguments like `console.log`. `console.time`, `console.timeEnd` and `console.timeLog` print a duration and `console.trace` writes a stack to standard error, so no example uses them.

```sh
zig build
scripts/test-builtins-console-extras.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/builtins/README.md](../examples/builtins/README.md) describes how to add an example and make its `.out` file.
