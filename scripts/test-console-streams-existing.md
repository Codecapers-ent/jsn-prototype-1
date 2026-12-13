# test-console-streams-existing.sh

A smoke test of the console's two streams for the examples in `examples/builtins/console`. [test-builtins-console.sh](test-builtins-console.md) checks only what those examples write to standard output. This test takes each example there that has a `.all` file beside it, runs the executable once with standard output and standard error in separate files and once with both in one file, and checks that the files hold exactly the `.out`, `.err` and `.all` files beside the example, which node wrote for the same program. The executable must exit with code 0, or with the code in a `.exit-code` file beside the example.

Only the examples that write to standard error have a `.all` file, such as `console-methods.js`.

```sh
zig build
scripts/test-console-streams-existing.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_console_streams_smoke_tests` from [console-streams-lib.sh](console-streams-lib.md), which describes the `.err` and `.all` files and how to make them. It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.
