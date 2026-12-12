# smoke-test-lib.sh

The shared steps for the smoke tests of the examples. It is not run on its own: a smoke test sources it. Most smoke tests call `run_example_smoke_test`, so each new example needs only a short script that names the example and its output.

```sh
source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/functions.js $'Start\nHello\n'
```

| Function | Arguments | What it does |
| --- | --- | --- |
| `run_example_smoke_test` | `<compiler> <example> <expected-output>` | Compiles the example, runs the executable and checks that it prints exactly the expected output, line feeds included, and exits with code 0. Then checks that it exits with code 1 when standard output is `/dev/full`, because the write fails there. Prints `PASS` when every check passes. |
| `smoke_test_compile` | `<compiler> <example>` | Compiles the example into a new temporary directory and sets `smoke_test_work_directory` and `smoke_test_executable`. For a test whose example needs other checks, like `test-recursion.sh`. |
| `smoke_test_check_dev_full` | `<example>` | Runs the executable from `smoke_test_compile` with standard output on `/dev/full` and checks that it exits with code 1. |

`<compiler>` is the path of the jsn compiler to test, and `<example>` is the entry module of the example, relative to the repository root.

Each test works in its own temporary directory under `tmp/` and removes it when the script ends, so several runs can go at once. When a check fails, the function prints `FAIL` with the reason, and the differences when the output is wrong, then exits with code 1.
