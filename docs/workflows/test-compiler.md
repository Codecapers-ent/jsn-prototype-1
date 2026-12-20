# Test Compiler workflow

[`.github/workflows/test-compiler.yaml`](../../.github/workflows/test-compiler.yaml) tests the jsn compiler on every platform jsn supports. It only reads the repository and changes nothing.

It runs on every push to `main` and to `claude/project-thread-yrsdjz`, on every pull request that changes `src/`, `examples/`, `compat/`, `scripts/`, `build.zig`, `build.zig.zon`, `mise.toml` or the workflow itself, and from the Actions tab with **Run workflow**. It has no inputs.

It has one job per suite per platform, and the jobs run at the same time. Each installs Zig at the version `mise.toml` locks and writes an overview of its results to the run summary. Each job's name ends with the target it tests, such as `Smoke tests (aarch64-macos)`.

| Job | Runs on | What it does |
| --- | --- | --- |
| Unit tests | Every platform | Runs every unit test of the compiler and of the runtime (`src/runtime/runtime.zig`, built with LLVM) with [scripts/test-unit.sh](../../scripts/test-unit.md). The overview lists each test under its test file. The unit tests build executables for every target on every platform, so each platform also checks that the compiler gives the same bytes wherever it runs. |
| Smoke tests | Every platform | Builds the compiler and runs every smoke test but `test-targets` with [scripts/test-examples.sh](../../scripts/test-examples.md). `test-targets` cross compiles for every target, which the workflows never do, so it runs only locally. Each smoke test compiles its example for the platform the job runs on, runs it and checks its output and exit codes. |
| Performance tests | Every platform | Builds the compiler with `-Doptimize=ReleaseFast` and runs every performance test but `perf-parallel-scaling`, one at a time, with [scripts/test-performance.sh](../../scripts/test-performance.md). The scaling test is left out because the runner's 2 CPUs are two threads of one core, so it runs only locally. Each test fails when a compile misses its time or memory target in [docs/performance.md](../performance.md), scaled for CI as [Targets in CI](../performance.md#targets-in-ci) explains. The stage tests check the time of each stage of the compile, code generation included, against the targets for the runner's own platform. |
| Coverage | Linux x86_64 | Builds kcov at the tag `KCOV_VERSION` names, because Ubuntu has no kcov package, then runs [scripts/test-coverage.sh](../../scripts/test-coverage.md), which in CI fails unless at least 90% of the lines of `src/`, the compiler and the runtime, ran (a local run requires every line). The overview lists how many lines of each file ran. kcov runs only on Linux, and the unit tests cover the code for every target from there. |
| Compatibility | Linux x86_64 | Builds the compiler and runs [scripts/check-compat-esm.sh](../../scripts/check-compat-esm.md), which checks jsn against every test of the ECMAScript compatibility table up to ES2025 and the ES module checks in `compat/esm`, then [scripts/check-compat-stdlib.sh](../../scripts/check-compat-stdlib.md), which checks jsn against every built-in object, method and property of the JavaScript standard library that MDN's browser compatibility data lists, then [scripts/check-compat-node.sh](../../scripts/check-compat-node.md), which checks jsn against every module, class, method and property that node's API documentation names and the behaviour checks in `compat/node`, then [scripts/check-conformance.sh](../../scripts/check-conformance.md), the JavaScript conformance checklist, which runs every test of the JavaScript language standard from Test262 under jsn and node, then [scripts/check-compat-typescript.sh](../../scripts/check-compat-typescript.md), which checks jsn against the TypeScript checks in `compat/typescript`, one folder per chapter of the TypeScript Handbook, and TypeScript's own conformance tests. Each writes a collapsible checklist to the run summary, and each runs even when an earlier check could not. After them, [scripts/write-compat-completion.sh](../../scripts/write-compat-completion.md) works out the project's completion from the five checklists, the share of all their counted checks that jsn passes, and writes it to the run summary with each checklist's own percentage. Many checks are expected to fail, so a failed check never fails the job, and the job has `continue-on-error`, so even a check that cannot run leaves the run green. |

The jobs for each platform run on this GitHub Actions runner:

| Target | Runner |
| --- | --- |
| `x86_64-linux` | `ubuntu-24.04` |
| `aarch64-linux` | `ubuntu-24.04-arm` |
| `x86_64-macos` | `macos-15-intel` |
| `aarch64-macos` | `macos-15` |
| `x86_64-windows` | `windows-2025` |

On Windows the steps that run the test scripts run in Git Bash, which every Windows runner has. Before the checkout, each Windows job turns off Git's conversion of line feeds to carriage returns and line feeds, so the scripts and the examples have the same bytes as on Linux and macOS.

A run passes only when every job but Compatibility passes. Each job runs the same script a local run does, so a failure can be reproduced with the command in that job's last step on the same platform.
