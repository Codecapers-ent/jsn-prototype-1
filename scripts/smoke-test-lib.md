# smoke-test-lib.sh

The shared steps for the smoke tests of the examples. It is not run on its own: a smoke test sources it. Most smoke tests call `run_example_smoke_test`, so each new example needs only a short script that names the example and its output.

```sh
source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/functions.js $'Start\nHello\n'
```

| Function | Arguments | What it does |
| --- | --- | --- |
| `run_example_smoke_test` | `<compiler> <example> <expected-output>` | Compiles the example, runs the executable and checks that it prints exactly the expected output, line feeds included, and exits with code 0. Then checks that it exits with code 1 when a write to standard output fails. Prints `PASS` when every check passes. |
| `run_example_folder_smoke_tests` | `<compiler> <folder>` | Compiles and runs every example in a folder of `examples/language`. An example is a `.js` file with a `.out` file beside it that holds its exact output, and a `.exit-code` file beside it holds the exit code of an example that ends with an uncaught exception, 0 otherwise. Checks each example's output and exit code, and checks that an example that exits with code 0 exits with code 1 when a write to standard output fails. Prints `PASS` or `FAIL` for each example and goes on after a failure, then exits with code 1 when any example failed or the folder holds no example. The `test-language-<feature>.sh` smoke tests call it. |
| `smoke_test_compile` | `<compiler> <example>` | Compiles the example into a new temporary directory and sets `smoke_test_work_directory` and `smoke_test_executable`. For a test whose example needs other checks, like `test-recursion.sh`. |
| `smoke_test_check_write_failure` | `<example>` | Runs the executable from `smoke_test_compile` with a standard output that every write fails on, and checks that it exits with code 1. On Linux that is `/dev/full`. On macOS and Windows it is a file opened only for reading, because macOS has no `/dev/full` and Git Bash's `/dev/full` exists only for programs built for Git Bash. |
| `smoke_test_run_until_stack_overflow` | `<output-file>` | Runs the executable from `smoke_test_compile` with its standard output in the file and a 1 MiB stack, and sets `smoke_test_exit_code` to its exit code and `smoke_test_stack_overflow_exit_codes` to the exit codes, separated by spaces, the platform gives a process its stack overflow ends. On Linux and macOS, `ulimit -s` sets the stack and the code is 139, from `SIGSEGV`. On Windows the executable reserves 1 MiB itself, and the code is 127, which Git Bash reports for `STATUS_STACK_OVERFLOW`, or 139 for `STATUS_ACCESS_VIOLATION`, which Windows gives instead when the overflow comes inside `WriteFile` and steps past the guard page at the end of the stack at once. |

`<compiler>` is the path of the jsn compiler to test, which compiles for the platform the test runs on, `<example>` is the entry module of the example, relative to the repository root, and `<folder>` is a folder of examples, relative to the repository root.

Each test works in its own temporary directory under `tmp/` and removes it when the script ends, so several runs can go at once. When a check fails, the function prints `FAIL` with the reason, and the differences when the output is wrong, then exits with code 1.
