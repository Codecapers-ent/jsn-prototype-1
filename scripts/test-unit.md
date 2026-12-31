# test-unit.sh

Runs every unit test and writes an overview of the results. It is the unit test run of every local run, the pre-commit hook's included. CI's Linux x86_64 workflow runs the unit tests through [test-coverage.sh](test-coverage.md) instead, which shares this script's test runner and parsing in `scripts/unit-test-lib.sh`, so they run once. It builds the compiler and its unit tests, runs the test binary, saves its output to a log and prints the overview with [write-test-overview.sh](write-test-overview.md), one category per test file.

```sh
scripts/test-unit.sh tmp/unit-tests
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<log-directory>` | Yes | The directory to write `unit-tests.log`, the test runner's output, and `unit-tests.results`, the result of each test, to. |

It needs `zig` on the path. Each test binary's output goes to the console as the tests run, as well as to the log, so a test that never ends shows in a CI job's log as the last test named. It reads each line the test runner prints, such as `<index>/<count> lib.parser.test.test.<test name>...OK`, and puts the test under the test file it is in, here `src/lib/parser.test.zig`. It exits with code 0 and prints `PASS` when every test passes. Otherwise it prints the log and `FAIL`, and exits with code 1. When the test binary fails without naming a failed test, for example when it crashes, the overview gets a failed line for the whole run.

On a machine with no IPv6, such as some containers, the node:net test "BoundSocket ipv6 and connect validation edges" skips itself, and the script prints a note saying so.
