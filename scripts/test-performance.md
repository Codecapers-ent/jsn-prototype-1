# test-performance.sh

Runs every performance test, one at a time, with the given compiler, saves each one's output to a log and writes an overview of the results. The performance tests are the `scripts/perf-*.sh` scripts other than `perf-test-lib.sh`, so a new test is picked up without changing this script. Each test runs with `bash`, so a script that lost its executable bit in a push still runs. [docs/performance.md](../docs/performance.md) lists the tests and their targets.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/test-performance.sh tmp/release-safe/bin/jsn tmp/performance
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. The targets are for a compiler built with `-Doptimize=ReleaseSafe`. |
| `<log-directory>` | Yes | The directory to write each test's log and the results file to. It is made if it does not exist. |
| `<test-to-skip>...` | No | The names of tests to leave out, such as `perf-parallel-scaling`. A skipped test is not run and is not in the overview. CI leaves out `perf-parallel-scaling`. |

It prints each test's log as it goes, so every measurement shows in a CI log, then the overview, which it also appends to the run summary in CI. In CI, where GitHub sets `CI` to `true`, every time target is multiplied by 20 and every memory target by 1.5, as [docs/performance.md](../docs/performance.md#targets-in-ci) explains. It exits with code 0 and prints `PASS` when every test met its targets, and exits with code 1 and prints `FAIL` otherwise.
