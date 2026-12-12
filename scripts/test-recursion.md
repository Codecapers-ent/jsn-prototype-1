# test-recursion.sh

A smoke test. It compiles `examples/recursion.js` with the given compiler and runs the executable with a 1 MiB stack size limit. In that example `ping` and `pong` call each other, and the language has no conditions yet, so they never stop on their own: the program prints until the stack runs out and the kernel ends it. The limit keeps the run short, a fraction of a second, and the same on every machine.

The test checks that:

- the executable printed `ping and pong call each other until the stack runs out` first, then `ping` and `pong` in turn, one per line, at least 1,000 lines of them;
- the kernel ended it with `SIGSEGV`, which gives exit code 139;
- it exits with code 1 when standard output is `/dev/full`, because its first write fails there.

```sh
zig build
scripts/test-recursion.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the compile and `/dev/full` steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` with the number of `ping` and `pong` lines when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
