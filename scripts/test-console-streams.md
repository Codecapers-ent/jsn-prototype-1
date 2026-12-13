# test-console-streams.sh

A smoke test of the console's two streams. It compiles each example in `examples/console-streams` with the given compiler, runs the executable once with standard output and standard error in separate files and once with both in one file, and checks that the files hold exactly the `.out`, `.err` and `.all` files beside the example, which node wrote for the same program. The `.all` check catches a line written to the wrong stream or in the wrong order. The executable must exit with code 0, or with the code in a `.exit-code` file beside the example.

The examples mix `log`, `info` and `debug` on standard output with `error`, `warn` and failed asserts on standard error, inside groups, from timers and microtasks, and with `console.table` and `console.dir`.

```sh
zig build
scripts/test-console-streams.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_console_streams_smoke_tests` from [console-streams-lib.sh](console-streams-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/console-streams/README.md](../examples/console-streams/README.md) describes how to add an example and make its files.
