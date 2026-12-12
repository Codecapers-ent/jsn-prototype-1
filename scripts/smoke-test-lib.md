# smoke-test-lib.sh

The shared steps for the smoke tests of the examples. It is not run on its own: a smoke test sources it and calls `run_example_smoke_test`, so each new example needs only a short script that names the example and its output.

```sh
source "$(dirname "$0")/smoke-test-lib.sh"
run_example_smoke_test "$1" examples/functions.js $'Start\nHello\n'
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |
| `<example>` | Yes | The entry module of the example, relative to the repository root. |
| `<expected-output>` | Yes | The exact output the executable must print, line feeds included. |

The function compiles the example, runs the executable and checks that it prints exactly the expected output and exits with code 0. It then runs the executable with standard output on `/dev/full` and checks that it exits with code 1, because the write fails there. It works in its own temporary directory under `tmp/` and removes it when the script ends, so several runs can go at once. It prints `PASS` when every check passes, and prints `FAIL` with the reason, and the differences when the output is wrong, then exits with code 1 otherwise.
