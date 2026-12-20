# test-node-module.sh

A smoke test of the built-in Node.js modules. It runs each `.js` file in `examples/node/module` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover `node:module`, `findPackageJSON` among it, over the fixture packages in `examples/node/module/find-package-json`, whose files are not `.js` files so they are not taken as examples, and the other native built-in modules, `node:path/posix`, `node:path/win32`, `node:timers` and `node:util/types`, with the `Buffer` global: the values they give, the global's attributes, and identity through `require` and dynamic `import()`. [node-modules.md](../docs/node-modules.md) explains how a native module is implemented in Zig in the runtime.

```sh
zig build
scripts/test-node-module.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/node/README.md](../examples/node/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
