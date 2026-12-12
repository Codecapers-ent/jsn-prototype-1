# test-imports-anywhere.sh

A smoke test. It compiles `examples/imports-anywhere/main.js` with the given compiler, runs the executable and checks that it prints these lines, in this order, and exits with code 0:

```
First
Second
Imports can go anywhere!
Third
```

That shows imports at the top of a file, between functions and after the entry call, and an imported module, `steps.js`, with an import between its own functions. It then runs the executable with standard output on `/dev/full` and checks that it exits with code 1.

```sh
zig build
scripts/test-imports-anywhere.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
