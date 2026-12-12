# test-functions.sh

A smoke test. It compiles `examples/functions.js` with the given compiler, runs the executable and checks that it prints `Start`, `Hello`, `*waves*`, `Hello`, `*waves*` and `Done`, one per line, and exits with code 0. That shows functions calling each other in the same file, in any order of declaration and more than once. It then runs the executable with standard output on `/dev/full` and checks that it exits with code 1.

```sh
zig build
scripts/test-functions.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
