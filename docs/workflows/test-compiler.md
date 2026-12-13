# Test Compiler workflow

[`.github/workflows/test-compiler.yaml`](../../.github/workflows/test-compiler.yaml) tests the jsn compiler. It only reads the repository and changes nothing.

It runs on every push to `main`, on every pull request that changes `src/`, `examples/`, `scripts/`, `build.zig`, `build.zig.zon`, `mise.toml` or the workflow itself, and by hand from the Actions tab with **Run workflow**. It has no inputs.

It has one job per suite, and the jobs run at the same time. Each installs Zig at the version `mise.toml` locks and writes an overview of its results to the run summary.

| Job | What it does |
| --- | --- |
| Unit tests | Runs every unit test with [scripts/test-unit.sh](../../scripts/test-unit.md). The overview lists each test under its test file. |
| Smoke tests | Installs GNU `time`, which the large-file smoke test measures memory with, builds the compiler and runs every smoke test with [scripts/test-examples.sh](../../scripts/test-examples.md). |
| Performance tests | Installs GNU `time`, builds the compiler with `-Doptimize=ReleaseFast` and runs every performance test, one at a time, with [scripts/test-performance.sh](../../scripts/test-performance.md). Each test fails when a compile misses its time or memory target in [docs/performance.md](../performance.md). |
| Coverage | Builds kcov at the tag `KCOV_VERSION` names, because Ubuntu has no kcov package, then runs [scripts/test-coverage.sh](../../scripts/test-coverage.md), which fails unless every line of `src/` ran. The overview lists how many lines of each file ran. |

A run passes only when every job passes. Each job runs the same script a local run does, so a failure can be reproduced with the command in that job's last step.
