# test-many-modules.sh

A smoke test of `examples/many-modules/main.js`. The entry module imports twelve modules, more than the 10 files the compiler loads at once by default, so the queue of files has to wait for a worker. Every part imports the same `parts/shared.js`, which is loaded once.

It runs the example live under node v26 as an ES module (examples/package.json sets `"type": "module"`), from the example's folder, compiles it with the given compiler and runs the executable from the same folder. It then compares the executable with node directly: standard output, standard error, both streams written to one file (which shows the order of their lines), and the exit code of each run, also of a run where every write to standard output fails, with the standard error of that run. No stored output is read: node is the reference. It needs node v26 on the `PATH`.

Last, it compiles the example once with the default `--parallel` count and three times each with `--parallel` 1, 3, 10 and 256, and checks that every compile writes exactly the same bytes as the default one. The files finish loading in a different order from run to run, so this shows that the executable follows the load order, not the order the files finished in.

```sh
zig build
scripts/test-many-modules.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_smoke_test` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which works in its own temporary directory under `tmp/` and removes it when it ends. It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise; a difference from node is shown as a unified diff with node's lines marked `-` and the executable's `+`.
