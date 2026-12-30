# smoke-test-lib.sh

The shared steps for the smoke tests of the examples. A smoke test sources it. Every example is checked against node, live: node v26 runs the example as an ES module, jsn compiles it, and the executable runs. Node and the executable both run from the example's folder. The two must give the same standard output, the same standard error, the same lines in the same order with both streams in one file, and the same exit codes, also when every write to standard output fails. An example needs only its `.js` file.

Most smoke tests call `run_example_folder_smoke_tests` with a folder of examples, so a new smoke test is a short script that names the folder:

```sh
source "$(dirname "$0")/smoke-test-lib.sh"
run_example_folder_smoke_tests "$1" examples/builtins/date
```

[test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks the examples and folders it is given.

## Functions

| Function | Arguments | What it does |
| --- | --- | --- |
| `run_example_folder_smoke_tests` | `<compiler> <folder>` | Checks every example in one folder against node with `run_example_smoke_tests`. It runs from the repository root, so the folder is relative to it. The `test-<area>-<feature>.sh` smoke tests call it. |
| `run_example_smoke_test` | `<compiler> <example>` | Checks one example against node: its entry module, which may import others. It runs from the repository root, so the example is relative to it. |
| `run_example_smoke_tests` | `<compiler> <example-or-folder>...` | Checks each given `.js` file, and every file in each given folder and its subfolders that the `find` arguments in `smoke_test_find_arguments` pick, every `.js` file unless a smoke test sets them, against node with `smoke_test_compare_with_node`. A module that other examples import is checked as an entry too, since node runs it as one. The examples run in the C locale's order of their paths, so the order is the same on every platform. It first calls `smoke_test_require_node`. It prints `PASS` or `FAIL` for each example and goes on after a failure. At the end it exits with code 1 and prints `FAIL` with the number of failed examples when any example failed. It also exits with code 1 and prints `FAIL` when it finds no `.js` file. Otherwise it prints `PASS` with the number of examples. |
| `smoke_test_compare_with_node` | `<compiler> <example> <work-directory>` | Checks one example against node. It runs the example with `node` (examples/package.json sets `"type": "module"`), which loads a `.js` file outside any `package.json` as an ES module, as jsn compiles it. Then it compiles the example into `<work-directory>` and runs the executable. Both run three ways with `smoke_test_run_three_ways`. It compares the exit codes, standard output, standard error, both streams in one file, and standard error when writes to standard output fail, with `smoke_test_compare_result`. It prints `PASS` with node's exit code when all five match. It prints `FAIL` with each difference, and returns 1, when any differs. When jsn cannot compile the example, it prints `FAIL` with jsn's exit code, node's exit code and the first lines the compiler printed, and returns 1. A test that checks more than an example, such as the compiler's memory, calls it itself. When `smoke_test_node_runs_transpiled` is 1, node runs the JavaScript that [transpile-typescript.mjs](transpile-typescript.md) makes from the example, as `transpiled.mjs` in `<work-directory>`, instead of the example itself, and it prints `FAIL` with TypeScript's message when that fails. |
| `smoke_test_require_typescript` | None | Checks that TypeScript is installed in `tmp/node-tools`, where [install-typescript.sh](install-typescript.md) puts it, and sets `smoke_test_node_runs_transpiled` to 1. When it is not there, it prints `FAIL` with how to install it and returns 1. The smoke tests of the TypeScript features that emit code, such as enums, call it, since node v26 refuses them. |
| `smoke_test_require_node` | None | Checks that the `node` on the PATH is node v26. When there is no `node`, or it is another version, it prints `FAIL` with how to fix it and returns 1, since every smoke test compares with node. |
| `smoke_test_run_three_ways` | `<folder> <prefix> <program> [<argument>...]` | Runs one program three ways from `<folder>`, with standard input from `/dev/null`: with standard output and standard error in separate files, with both in one file, and with a standard output that every write fails on. It writes `<prefix>.stdout`, `<prefix>.stderr`, `<prefix>.both`, `<prefix>.write-failure` (the standard error of the third run) and `<prefix>.exit-codes` (the three exit codes, one per line). On Linux the failing standard output is `/dev/full`. On macOS and Windows it is a file opened only for reading, because macOS has no `/dev/full` and Git Bash's `/dev/full` works only for programs built for Git Bash. |
| `smoke_test_compare_result` | `<what> <node-file> <executable-file>` | Compares one result of node with the same result of the executable. When they differ, it prints a unified diff, node's lines marked `-` and the executable's `+`, cut to 60 lines, under a line that names `<what>`, and returns 1. |
| `smoke_test_run_with_time_limit` | `<program> [<argument>...]` | Runs a command with the time limit, where the `timeout` command is there. It returns the command's exit code, or 124 when the time ran out, so an example that never ends cannot stop the tests. |
| `smoke_test_make_work_directory` | None | Makes a temporary directory under `tmp/` in the repository and sets `smoke_test_work_directory` to it. The script removes it when it ends. |

`<compiler>` is the path of the jsn compiler to test, which compiles for the platform the test runs on.

## Settings

| Variable | Value | Why it is set |
| --- | --- | --- |
| `smoke_test_node_major_version` | `22` | The node major version the examples are checked against. Another version can print other output, such as a new built-in in an inspected object, so the tests run with this one only. |
| `smoke_test_node_runs_transpiled` | `0` | Whether node runs the JavaScript TypeScript makes from each example rather than the example. `smoke_test_require_typescript` sets it to 1. |
| `smoke_test_typescript_directory` | Empty | The directory whose `node_modules` holds TypeScript. `smoke_test_require_typescript` sets it to `tmp/node-tools`. |
| `smoke_test_program_arguments` | Empty | The arguments node and the executable run an example with. [test-getting-started.sh](test-getting-started.md) sets it, and the next two, for each program. |
| `smoke_test_run_folder` | Empty | The folder node and the executable run an example in, when it is not the example's own. |
| `smoke_test_node_reference` | Empty | The file node runs in place of an example, when node cannot run the example itself. |
| `smoke_test_time_limit` | `60` | The seconds a compile or a run may take, where the `timeout` command is there. A run that takes longer fails. |

Each run of `run_example_smoke_tests` works in its own temporary directory under `tmp/`, with one directory per example, and removes it when the script ends, so several smoke tests can run at once.

## Error reports

`smoke_test_remove_crash_reports` runs on standard error, the combined output and the failed-write standard error before they are compared. When node's output ends with its version line (`Node.js v26...`), node ended with an uncaught error or a crash, so the report is cut from both outputs: in each, from the first line that names a place in a file (`file:///...:12`, `node:events:497`) or starts with `Uncaught ` to the end. node for Windows can print its report with CRLF line endings, as it does under wine, so a line that names a place may end in a carriage return, and an empty line just before the report may be a lone carriage return. The exit codes and every line before the report are still compared.
