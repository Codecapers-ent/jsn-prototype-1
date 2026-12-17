# test-smoke.sh

Runs the smoke tests. Every example is run with node v26 and compiled with jsn, and the executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. [smoke-test-lib.sh](smoke-test-lib.md) describes each check.

Run every smoke test:

```sh
zig build
scripts/test-smoke.sh zig-out/bin/jsn
```

Check one example, or every example in a folder and its subfolders:

```sh
scripts/test-smoke.sh zig-out/bin/jsn examples/builtins/date/arithmetic.js
scripts/test-smoke.sh zig-out/bin/jsn examples/builtins/date
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |
| `<example-or-folder>...` | No | The `.js` files to check, and folders whose `.js` files to check. With none, it runs every smoke test script. |

Node v26 must be first on the PATH. With another version, or with no `node`, it prints `FAIL` with how to fix it and exits with code 1.

## Every smoke test

With no example or folder, it runs every `scripts/test-*.sh` script except itself, [test-examples.sh](test-examples.md), [test-unit.sh](test-unit.md), [test-coverage.sh](test-coverage.md) and [test-performance.sh](test-performance.md), so a new smoke test is picked up without changing this script. Each script runs with `bash`, so a script that lost its executable bit in a push still runs its examples. The scripts run at once, each with its own log, so the whole set takes about as long as the slowest one. It prints `PASS` or `FAIL` for each script. Then, for each failed script, it prints the script's log without its `PASS` lines, so each failed example shows with its diff from node. Last comes a summary:

| Line | What it gives |
| --- | --- |
| `Examples:` | How many examples behaved like node and how many did not, across every script. |
| `Scripts:` | How many scripts passed, of all the scripts it ran. |
| `Logs:` | The directory under `tmp/` that holds each script's log, `<script>.log`. It is kept after the run. |

It exits with code 0 and prints `PASS` when every script passes, and exits with code 1 and prints `FAIL` with the number of failed scripts otherwise.

## Some examples

Given examples or folders, it checks each `.js` file one after another, in the C locale's order of their paths. A module that another example imports is checked as an entry too, since node runs it as one. It prints `PASS` or `FAIL` for each example. A failed example shows a unified diff of each result that differs, node's lines marked `-` and jsn's `+`. It exits with code 0 when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.

With no argument it prints its usage and exits with code 2.
