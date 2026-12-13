# test-anonymous-functions.sh

A smoke test of anonymous functions. It compiles each example in `examples/anonymous-functions` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends with an uncaught exception, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover function expressions and arrow functions passed as callbacks, immediately invoked functions, every form of arrow function, closures over `let` and `var` loop variables, anonymous class expressions, functions kept in arrays, objects and maps, currying and composition, the `name` an anonymous function takes from where it is defined (the default export of a module among them), `this` in arrow functions and in function expressions, recursion through the name of a named function expression, anonymous generators, and functions that return functions.

```sh
zig build
scripts/test-anonymous-functions.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. With no argument it prints its usage and exits with code 2. [examples/anonymous-functions/README.md](../examples/anonymous-functions/README.md) covers adding an example and making its `.out` file.
