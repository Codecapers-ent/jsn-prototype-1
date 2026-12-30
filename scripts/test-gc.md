# test-gc.sh

A smoke test of the garbage collector. It runs each `.js` file in `examples/gc` with node v26, compiles it with the given compiler and runs the executable, which must give exactly node's output and exit code. `holds-values.js` gives every kind of value that holds others a value nothing else holds, allocates many times the collection threshold and reads every one back, so a holder whose values the collector frees shows. With the stress build of jsn, which [check-gc-stress.sh](check-gc-stress.md) runs every smoke test with, it collects at every allocation.

```sh
zig build
scripts/test-gc.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from [smoke-test-lib.sh](smoke-test-lib.md). [test-smoke.sh](test-smoke.md) runs every smoke test at once.
