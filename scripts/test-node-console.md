# test-node-console.sh

A smoke test of the built-in Node.js modules. It runs each `.js` file in `examples/node/console` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover the `console` global and the `node:console` module: the methods beyond `log` (counts, groups, tables, asserts, `dir` and the inspector methods), the `Console` class writing to streams of its own with its counts, groups and inspect options, `time`, `timeLog` and `timeEnd`, and the module's default and named exports.

```sh
zig build
scripts/test-node-console.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/node/README.md](../examples/node/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
