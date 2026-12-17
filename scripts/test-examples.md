# test-examples.sh

Runs the smoke test of every example, as many at once as the machine has processors, and writes an overview of the results. The smoke tests are the `scripts/test-*.sh` scripts other than this one, [test-unit.sh](test-unit.md), [test-coverage.sh](test-coverage.md), and [test-performance.sh](test-performance.md), so a new example's smoke test is picked up without changing this script.

```sh
zig build
scripts/test-examples.sh zig-out/bin/jsn tmp/examples
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |
| `<log-directory>` | Yes | The directory to write each smoke test's output, `<test>.log`, and `examples.results`, the result of each smoke test, to. |
| `<test-to-skip>...` | No | The names of smoke tests to leave out, such as `test-targets`. A skipped test is not run and is not in the overview. CI leaves out `test-targets`, so the workflows never cross compile. |

Each smoke test runs with `bash`, so a script that lost its executable bit in a push still runs its examples. Each smoke test works in its own temporary directory, so they can run side by side. They run as many at once as the machine has processors, as [test-smoke.sh](test-smoke.md) runs them: starting every one at once puts over a hundred compiles and runs on a runner with a few processors, and an example can then stall long enough between two timers for them to fire in another order than under node. A smoke test that fails without writing anything to its log never ran its examples, as can happen when Git Bash on Windows starts many scripts at once, so it runs once more on its own and its second result counts. When they have finished, it prints the overview with [write-test-overview.sh](write-test-overview.md). It exits with code 0 and prints `PASS` when every smoke test passes. Otherwise it prints the log of each failed smoke test and `FAIL`, and exits with code 1.
