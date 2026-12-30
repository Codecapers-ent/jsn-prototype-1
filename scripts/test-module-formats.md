# test-module-formats.sh

A smoke test of the module formats a Node.js program can mix: ES modules, CommonJS modules and JSON, in `.js`, `.mjs`, `.cjs`, `.json` and TypeScript files, with packages in `node_modules` folders. It runs each entry module in `examples/module-formats`, a file named `main.js`, `main.mjs`, `main.cjs` or `main.ts` outside `node_modules` folders, with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The other files in each folder are the modules its entry module imports and requires, and only node can run each of them as a program, so they are not entries of their own.

```sh
zig build
scripts/test-module-formats.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It sets `smoke_test_find_arguments` to pick only the entry modules and uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/module-formats/README.md](../examples/module-formats/README.md) describes the examples, and [docs/module-formats.md](../docs/module-formats.md) explains how jsn compiles them. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
