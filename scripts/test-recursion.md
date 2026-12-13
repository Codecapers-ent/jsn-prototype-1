# test-recursion.sh

A smoke test of `examples/recursion.js`. In that example `ping` and `pong` call each other and never stop on their own, so the program prints `ping` and `pong` in turn until the stack runs out.

It runs the example live under node v24 as an ES module (examples/package.json sets `"type": "module"`), from the example's folder, compiles it with the given compiler and runs the executable from the same folder. It then compares the executable with node directly: standard output, standard error, both streams written to one file (which shows the order of their lines), and the exit code of each run, also of a run where every write to standard output fails, with the standard error of that run. No stored output is read: node is the reference. It needs node v24 on the `PATH`.

This test fails for now, and that is expected. node throws `RangeError: Maximum call stack size exceeded` after a number of lines that depends on node's own stack, prints the error to standard error and exits with code 1. The executable prints a different number of lines before its stack overflows and the operating system ends it. The failure shows the differences, so it stays in the list as a known gap until jsn throws the same `RangeError` at the same depth.

```sh
zig build
scripts/test-recursion.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_smoke_test` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which works in its own temporary directory under `tmp/` and removes it when it ends. It exits with code 0 and prints `PASS` when the executable behaves exactly like node, and exits with code 1 and prints `FAIL` with each difference otherwise, as a unified diff with node's lines marked `-` and the executable's `+`.
