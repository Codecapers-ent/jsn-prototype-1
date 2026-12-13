# test-many-modules.sh

A smoke test. It compiles `examples/many-modules/main.js` with the given compiler, runs the executable and checks that it prints `part 01` to `part 12` in order, each followed by `shared by every part`, and exits with code 0. The entry module imports twelve modules, more than the 10 files the compiler loads at once by default, so the queue of files has to wait for a worker. Every part imports the same `parts/shared.js`, which is loaded once. It then runs the executable with standard output on `/dev/full` and checks that it exits with code 1.

Last, it compiles the example three times each with `--parallel` 1, 3, 10 and 256, and checks that every compile writes exactly the same bytes as the first. The files finish loading in a different order from run to run, so this shows that the executable follows the load order, not the order the files finished in.

```sh
zig build
scripts/test-many-modules.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
