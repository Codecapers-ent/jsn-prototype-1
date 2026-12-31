# test-modules-dynamic-import-errors.sh

A smoke test of modules. Every `.js` file in `examples/modules/dynamic-import-errors`, searched recursively, is an example, the modules that other examples import included. The test runs each example live with node v26 as an ES module, compiles it with the given compiler and runs the executable, both from the example's folder, and checks that the executable prints the same standard output and standard error as node, the same lines in the same order when both streams go to one file, and exits with the same code. Each example is run again with a standard output that every write fails on, and the executable must then exit with the same code and print the same standard error as node. No stored output is read.

The examples cover import() calls that reject: modules that fail to load or link, source phase imports, a specifier whose conversion to a string throws, and import attributes that V8 or node's loader refuses, with the attributes a module already loaded is imported with unchecked, as [docs/import-attributes.md](../docs/import-attributes.md) explains. They also cover a module whose own static imports have attributes node refuses, the order in which the promises of several import() calls settle, and what node's loader gives for a file, a package, a folder, a URL or a built-in module it cannot find.

```sh
zig build
scripts/test-modules-dynamic-import-errors.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example, with the differences from node for a failure, and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [../examples/modules/README.md](../examples/modules/README.md) covers adding an example.
