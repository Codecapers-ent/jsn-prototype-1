# test-node-sqlite.sh

A smoke test of the built-in Node.js modules. It runs each `.js` file in `examples/node/sqlite` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover `node:sqlite`: memory and file databases, `exec` and prepared statements with positional and named parameters, `run`, `get`, `all` and `iterate`, columns, `setReadBigInts` and `setReturnArrays`, the statistics counters, user functions and aggregates, the tag store, sessions with changesets and patchsets, `applyChangeset` with its conflict answers, `backup` with its progress option, `serialize` and `deserialize`, the constants and limits, and node's errors. Each example prints results, counts and error codes rather than file bytes or paths, so the output is the same on Linux, macOS and Windows. The file example writes its databases under the system temporary directory and removes them.

```sh
zig build
scripts/test-node-sqlite.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/node/README.md](../examples/node/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
