# console-streams-lib.sh

The shared steps for the smoke tests that check both console streams of the examples. It is not run on its own: a smoke test sources it. The smoke tests in [smoke-test-lib.sh](smoke-test-lib.md) check only standard output, so they miss what `console.error`, `console.warn` and failed asserts write to standard error and where those lines fall among the others. This file sources `smoke-test-lib.sh` and compiles each example with its `smoke_test_compile`.

```sh
source "$(dirname "$0")/console-streams-lib.sh"
run_console_streams_smoke_tests "$1" examples/console-streams
```

| Function | Arguments | What it does |
| --- | --- | --- |
| `run_console_streams_smoke_tests` | `<compiler> <folder>` | Compiles and runs every example in the folder. An example is a `.js` file with a `.all` file beside it. Runs each executable once with standard output and standard error in separate files and once with both in one file, and checks the files byte for byte against the `.out`, `.err` and `.all` files beside the example. Checks the exit code of both runs: the number in the `.exit-code` file beside the example, or 0 when there is none. Prints `PASS` or `FAIL` for each example and goes on after a failure, then exits with code 1 when any example failed or the folder holds no `.all` file. |
| `console_streams_check_example` | `<compiler> <example> <exit-code>` | Compiles and runs one example twice and checks its exit code and its three output files. Returns 1 after printing `FAIL` with the reason when a check fails. |
| `console_streams_compare` | `<expected-file> <actual-file> <description> <example>` | Checks that two files hold the same bytes, and prints `FAIL` with the differences and returns 1 when they do not. |

`<compiler>` is the path of the jsn compiler to test, which compiles for the platform the test runs on, and `<folder>` and `<example>` are relative to the repository root.

| File beside the example | What it holds |
| --- | --- |
| `<name>.out` | What node wrote to standard output. |
| `<name>.err` | What node wrote to standard error. |
| `<name>.all` | What node wrote to both streams together, made with `node <name>.mjs > <name>.all 2>&1`. Both streams then write to the same open file, and node writes to a file synchronously, so the lines are in the exact order the program wrote them. |
| `<name>.exit-code` | The exit code, for an example that ends with an uncaught error. Optional. |

Make the `.all` file three times and check the three are the same before adding it, since an order that changes between runs cannot be checked. A `.all` file must not hold a stack trace, a file path or a time, since those differ between machines.

Each test works in its own temporary directory under `tmp/` and removes it when the script ends, so several runs can go at once.
