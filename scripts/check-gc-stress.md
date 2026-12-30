# check-gc-stress.sh

The garbage collector's stress check. It builds jsn with `zig build -Dgc-stress=<n>` into `<result-directory>/build`, whose runtime runs a whole collection before every `n`-th heap allocation and overwrites every cell a sweep frees, and runs every smoke test and a share of JavaScript conformance with it. A value the collector cannot reach is freed at the next collection and its cell spoiled, so a holder that fails to keep a value shows as wrong output or a crash.

```sh
scripts/check-gc-stress.sh tmp/gc-stress
scripts/check-gc-stress.sh tmp/gc-stress all
scripts/check-gc-stress.sh tmp/gc-stress none
GC_STRESS_INTERVAL=1 scripts/check-gc-stress.sh tmp/gc-stress
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<result-directory>` | Yes | Where the stress build, the smoke tests' logs and the conformance results go. |
| `<share>` | No | The share of conformance to run, `<i>/<n>` as `CONFORMANCE_SHARD` takes it (default `1/50`, every fiftieth test, spread over the folders), `all`, or `none`, which runs the smoke tests alone, as `scripts/test-everything.sh --only gc-stress` does, since local runs leave JavaScript conformance to CI. The pre-commit hook leaves the stress check out. |
| `<smoke-test-to-leave-out>...` | No | Smoke tests to leave out, passed to [test-examples.sh](test-examples.md), as CI leaves out `test-targets`. |

- **Smoke tests.** Every smoke test runs with the stress build, each run with up to `JSN_SMOKE_TIME_LIMIT` seconds (default 900).
- **Conformance.** The share runs with the stress build and with `zig-out/bin/jsn`, which the script builds with plain `zig build` first, each test with up to `TEST262_TIMEOUT` seconds (default 300). A test that passes with the normal build and not the stress build fails the check, and `conformance-differences.txt` lists them.
- **Time.** The check as a whole has its target in `scripts/test-targets-gc-stress.tsv`, which the suites inside it read in place of `scripts/test-targets.tsv`.
- **How often it collects.** `GC_STRESS_INTERVAL=<n>` sets `n`, the allocations from one collection to the next. The default, 97, is the fast mode: thousands of times more collections than the normal build, which waits for 8 MiB, while a smoke test takes minutes, not hours. 97 is prime, so the collections don't fall in step with a program's own pattern of allocations. `1`, the full mode, collects before every allocation, so no value can live unreached even for one allocation, but an Express app or `examples/gc/holds-values.js` then takes more than an hour. Nothing else changes between the two, so either mode needs only the setting.

It prints `PASS` or `FAIL` for each part and exits with code 1 when either failed. [garbage-collection.md](../docs/garbage-collection.md#testing-the-collector) explains the stress build.
