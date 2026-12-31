# test-modules-url-specifiers.sh

A smoke test of modules. Every `.js` file in `examples/modules/url-specifiers`, searched recursively, is an example, the modules that other examples import included. The test runs each example live with node v26 as an ES module, compiles it with the given compiler and runs the executable, both from the example's folder, and checks that the executable prints the same standard output and standard error as node, the same lines in the same order when both streams go to one file, and exits with the same code. Each example is run again with a standard output that every write fails on, and the executable must then exit with the same code and print the same standard error as node. No stored output is read.

The examples cover modules named by URLs: a relative specifier with percent escapes, a `file:` URL worked out as the program runs, a query and a fragment, each of which makes a module of its own, and `data:` URLs that hold JavaScript and JSON, by static imports and by `import()`, with node's errors for the URLs it refuses, as [docs/module-formats.md](../docs/module-formats.md#url-specifiers) explains.

```sh
zig build
scripts/test-modules-url-specifiers.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example, with the differences from node for a failure, and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [../examples/modules/README.md](../examples/modules/README.md) covers adding an example.
