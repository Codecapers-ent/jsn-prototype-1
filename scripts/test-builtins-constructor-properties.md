# test-builtins-constructor-properties.sh

A smoke test of the built-in objects. It runs each `.js` file in `examples/builtins/constructor-properties` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. A file that another example imports is checked as an entry too, since node runs it as one.

The examples cover the `length` and `name` of every ECMAScript 2025 global constructor and the flags of its `prototype` property (Proxy has none), the same for %TypedArray%, GeneratorFunction, AsyncFunction and AsyncGeneratorFunction, which are reached through `Object.getPrototypeOf`, and the `length` and `name` of a sample of prototype methods and getters of each constructor. Float16Array is left out because node v26 does not have it.

```sh
zig build
scripts/test-builtins-constructor-properties.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/builtins/README.md](../examples/builtins/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
