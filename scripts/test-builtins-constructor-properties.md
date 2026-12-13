# test-builtins-constructor-properties.sh

A smoke test of the built-in objects. It compiles each example in `examples/builtins/constructor-properties` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends with an uncaught exception or an unhandled rejection, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover the `length` and `name` of every ECMAScript 2025 global constructor and the flags of its `prototype` property (Proxy has none), the same for %TypedArray%, GeneratorFunction, AsyncFunction and AsyncGeneratorFunction, which are reached through `Object.getPrototypeOf`, and the `length` and `name` of a sample of prototype methods and getters of each constructor. Float16Array is left out because node v22 does not have it.

```sh
zig build
scripts/test-builtins-constructor-properties.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/builtins/README.md](../examples/builtins/README.md) describes how to add an example and make its `.out` file.
