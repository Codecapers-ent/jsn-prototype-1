# test-coverage.sh

Measures the line coverage of `src/` and fails unless every line ran. It builds the project, runs the unit tests under kcov, runs one compile of `examples/hello.js` under kcov and merges the two reports. The compile covers `main`, which the unit tests cannot call because it ends the process. The test files are left out of the count.

```sh
scripts/test-coverage.sh tmp/coverage
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<report-directory>` | Yes | The directory to write the kcov reports to. The merged report is `<report-directory>/merged/index.html`. |

It needs `zig`, `kcov` and `jq` on the path. It prints an overview with [write-test-overview.sh](write-test-overview.md), with one line per file saying how many of its lines ran, then the path of the report. It exits with code 0 and prints `PASS` when every line ran, and exits with code 1 and prints `FAIL` otherwise. The failed lines in the overview name the files with lines that never ran.
