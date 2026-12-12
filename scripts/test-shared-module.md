# test-shared-module.sh

A smoke test. It compiles `examples/shared-module/main.js` with the given compiler, runs the executable and checks that it prints these lines, in this order, and exits with code 0:

```
left
common, the one module three modules import
right
common, the one module three modules import
common, the one module three modules import
```

That shows one module, `common.js`, imported by the entry module and by `left.js` and `right.js`, with every caller reaching the same function. It then runs the executable with standard output on `/dev/full` and checks that it exits with code 1.

```sh
zig build
scripts/test-shared-module.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
