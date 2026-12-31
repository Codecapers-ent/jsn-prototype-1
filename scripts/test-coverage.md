# test-coverage.sh

Measures the line coverage of `src/` and fails unless every line ran, or in CI, unless at least 90% of the lines ran. It is also a unit test run: CI's Linux x86_64 workflow runs the unit tests only through it. Local runs, the pre-commit hook's included, leave it out and run [test-unit.sh](test-unit.md) instead, and `scripts/test-everything.sh --only coverage` runs it by hand. It builds the project, runs both unit test binaries side by side under kcov with the same test runner and result parsing as [test-unit.sh](test-unit.md) (`scripts/unit-test-lib.sh`), and fails, naming each failed test, when a test fails, a binary crashes or the debug allocator finds a leak, before it looks at the coverage, runs one compile of `examples/hello.js` under kcov, runs `measure` on one more compile of it under kcov and merges the three reports. The compile and the measure cover the `main` of `jsn` and of `measure`, which the unit tests cannot call because each ends the process. The test files are left out of the count.

```sh
scripts/test-coverage.sh tmp/coverage
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<report-directory>` | Yes | The directory to write the kcov reports to. The merged report is `<report-directory>/merged/index.html`. |

It needs `zig`, `kcov` and `jq` on the path. It prints an overview with [write-test-overview.sh](write-test-overview.md), which opens with the total coverage in bold, the share of the lines of `src/` that ran, the lines counted and the minimum required, marked ✅ or ❌, so the CI run summary shows it at the top of the Coverage section, then one line per file saying how many of its lines ran, then the path of the report. It exits with code 0 and prints `PASS` when every line ran, or when the share of lines that ran is at least the minimum, and exits with code 1 and prints `FAIL` otherwise. The minimum is 100% locally and 90% in CI, where GitHub sets `CI` to `true`; `COVERAGE_MINIMUM_PERCENT` sets it for any run. The failed lines in the overview name the files with lines that never ran.

On a machine with no IPv6, such as some containers, the node:net test "BoundSocket ipv6 and connect validation edges" skips itself, so the run can finish there, and the script prints a note saying so; the runtime tests' output is kept in `<report-directory>/runtime-tests.log`. To check the coverage as CI does, run: `CI=true scripts/test-coverage.sh tmp/coverage`.
