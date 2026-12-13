# test-recursion.sh

A smoke test. It compiles `examples/recursion.js` with the given compiler and runs the executable with a 1 MiB stack. In that example `ping` and `pong` call each other, and the language has no conditions yet, so they never stop on their own: the program prints until the stack runs out and the operating system ends it. The limit keeps the run short, a fraction of a second, and the same on every machine.

The test checks that:

- the executable printed `ping and pong call each other until the stack runs out` first, then `ping` and `pong` in turn, one per line, at least 1,000 lines of them;
- the operating system ended it because its stack overflowed: with `SIGSEGV`, which gives exit code 139, on Linux and macOS, and on Windows with `STATUS_STACK_OVERFLOW`, or with `STATUS_ACCESS_VIOLATION` when the overflow comes inside `WriteFile`, which can step past the guard page at the end of the stack at once (exit code 127 or 139 under Git Bash);
- it exits with code 1 when a write to standard output fails.

```sh
zig build
scripts/test-recursion.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses the compile, stack overflow and write failure steps in [smoke-test-lib.sh](smoke-test-lib.md). It exits with code 0 and prints `PASS` with the number of `ping` and `pong` lines when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
