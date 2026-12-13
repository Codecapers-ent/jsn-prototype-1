# test-builtins-date-local.sh

A smoke test of the built-in objects. It compiles each example in `examples/builtins/date-local` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends with an uncaught exception or an unhandled rejection, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover Date in local time: the local-time constructor, the local get and set methods, getTimezoneOffset, toDateString, toTimeString, the toLocale methods called with the en-US locale and the UTC zone, and the Annex B methods getYear, setYear and toGMTString. Each example builds its dates from local fields in January or July, away from daylight saving changes, and prints only what is the same in every time zone, so its output is the same with any value of TZ.

```sh
zig build
scripts/test-builtins-date-local.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/builtins/README.md](../examples/builtins/README.md) describes how to add an example and make its `.out` file.
