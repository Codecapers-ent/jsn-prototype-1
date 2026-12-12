# test-call-chain.sh

A smoke test. It compiles `examples/call-chain/main.js` with the given compiler, runs the executable and checks that it prints these lines, in this order, and exits with code 0:

```
main before one
one before two
two before three
three, the deepest call
two after three
one after two
one's helper
main after one
```

That shows a chain of calls through three imported modules, each printing before and after its call, so the lines show the order on the way in and on the way back out. `one.js` also calls a function of its own that it does not export, and `two.js` imports after its function. It then runs the executable with standard output on `/dev/full` and checks that it exits with code 1.

```sh
zig build
scripts/test-call-chain.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
