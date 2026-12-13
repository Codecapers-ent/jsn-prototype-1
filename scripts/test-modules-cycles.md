# test-modules-cycles.sh

A smoke test of modules. It runs each `.js` file in `examples/modules/cycles` and its subfolders with node v22, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. A file that another example imports is checked as an entry too, since node runs it as one.

The examples cover two modules that import each other: hoisted functions that work across the cycle before the other module runs, and let, const and class bindings that throw a ReferenceError until it has.

```sh
zig build
scripts/test-modules-cycles.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v22 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/modules/README.md](../examples/modules/README.md) covers adding an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
