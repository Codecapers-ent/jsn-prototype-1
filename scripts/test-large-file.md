# test-large-file.sh

A smoke test that the compiler streams its source files instead of holding them in memory. It generates a program of two modules in a temporary directory under `tmp/`, each 64 MiB, almost all of it lines of spaces between the statements: `main.js` imports `far` from `far.js`, and both have their statements far apart. It compiles the program with the given compiler under `measure` and checks that the compiler's peak memory stayed under 32 MiB, half the size of either file. It then runs the executable and checks that it prints `start of main.js`, `far.js, past 64 MiB of whitespace` and `end of main.js`, exits with code 0, and exits with code 1 when a write to standard output fails, through the failure check in [smoke-test-lib.sh](smoke-test-lib.md).

```sh
zig build
scripts/test-large-file.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It needs `measure` beside the compiler, which `zig build` builds and which reports the compile's peak memory. It removes the generated files when it ends. It exits with code 0 and prints `PASS` with the peak memory when every check passes, and exits with code 1 and prints `FAIL` with the reason otherwise.
