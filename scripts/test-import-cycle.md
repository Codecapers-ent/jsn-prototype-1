# test-import-cycle.sh

A smoke test. It compiles `examples/import-cycle/main.js` with the given compiler, runs the executable and checks that it prints these lines, in this order, and exits with code 0:

```
main starts
alpha in a.js calls beta in b.js
beta in b.js calls gamma in a.js
gamma in a.js
beta is back
alpha is back
main ends
```

That shows two modules, `a.js` and `b.js`, that import each other, with calls going from one to the other and back, and each call returning to the line after it. It then runs the executable with standard output on `/dev/full` and checks that it exits with code 1.

```sh
zig build
scripts/test-import-cycle.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
