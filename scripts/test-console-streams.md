# test-console-streams.sh

A smoke test of the console's two streams. The examples in `examples/console-streams` mix `log`, `info` and `debug` on standard output with `error`, `warn` and failed asserts on standard error, inside groups, from timers and microtasks, and with `console.table` and `console.dir`.

For each example, it runs the example live under node v24 as an ES module (examples/package.json sets `"type": "module"`), from the example's folder, compiles it with the given compiler and runs the executable from the same folder. It then compares the executable with node directly: standard output, standard error, both streams written to one file (which catches a line written to the wrong stream or in the wrong order), and the exit code of each run, also of a run where every write to standard output fails, with the standard error of that run. No stored output is read: node is the reference. It needs node v24 on the `PATH`. Every `.js` file in the folder, searched recursively, is checked as an entry.

```sh
zig build
scripts/test-console-streams.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which works in its own temporary directory under `tmp/` and removes it when it ends. It prints `PASS` or `FAIL` for each example and goes on after a failure; a difference from node is shown as a unified diff with node's lines marked `-` and the executable's `+`. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.
