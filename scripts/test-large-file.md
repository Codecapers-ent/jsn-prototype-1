# test-large-file.sh

A smoke test that the compiler streams its source files instead of holding them in memory. It generates a program of two modules in a temporary directory under `tmp/`, each 64 MiB, almost all of it lines of spaces between the statements: `main.js` imports `far` from `far.js`, and both have their statements far apart. It compiles the program with the given compiler under `measure` and checks that the compiler's peak memory stayed under 32 MiB, half the size of either file.

It then checks the program against node with `smoke_test_compare_with_node` from [smoke-test-lib.sh](smoke-test-lib.md). It runs the generated `main.js` live under node v24 as an ES module (examples/package.json sets `"type": "module"`), from its folder, compiles it again with the given compiler and runs the executable from the same folder. It compares the executable with node directly: standard output, standard error, both streams written to one file (which shows the order of their lines), and the exit code of each run, also of a run where every write to standard output fails, with the standard error of that run. No stored output is read: node is the reference. It needs node v24 on the `PATH`.

```sh
zig build
scripts/test-large-file.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It needs `measure` beside the compiler, which `zig build` builds and which reports the compile's peak memory. It removes the generated files when it ends. It exits with code 0 and prints `PASS` with the peak memory when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise; a difference from node is shown as a unified diff with node's lines marked `-` and the executable's `+`.
