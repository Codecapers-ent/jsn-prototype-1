# test-everything.sh

Runs every build and test target whose watched files changed since it last passed, as [what-changed](../docs/what-changed.md) decides from `what-changed.yaml`: the "test everything" script of what-changed's guide. Each target's own command records its baseline when the whole suite passed, not this script. The [pre-commit hook](../.githooks/pre-commit) runs it before every commit.

```sh
scripts/test-everything.sh
scripts/test-everything.sh --force
scripts/test-everything.sh --plan
```

| Argument | Required | What it does |
| --- | --- | --- |
| `--force` | No | Runs every target that can run on this machine, changed or not, as `what-changed targets list` gives them. |
| `--ci` | No | What each Mac test workflow runs: every target `--force` runs, but each runs to its end and prints its own pass or fail, a failed target stops none of the others, and the script fails at the end, naming each that failed. It leaves out what the test workflows do not run yet, at the maintainer's word of 29 December 2026: the parser check, the smoke test `test-targets` and the performance test `perf-parallel-scaling`. |
| `--only <target>,...` | No | Runs only the targets named, as a Linux or Windows Compatibility job does with `--ci --only compat-esm,compat-stdlib,compat-node,compat-bun,compat-typescript`. |
| `--plan` | No | Prints the targets that would run, and runs nothing. |

It asks `what-changed targets` which targets to run, makes what they share one step after another (the debug build, acorn and TypeScript in `tmp/node-tools` and the parser check's inputs), then runs the targets' commands in parallel, each in its own process group with its output in `tmp/test-everything/<target>.log`, printed when it ends:

| Target | Command |
| --- | --- |
| `compile` | [build.sh](../scripts/build.sh), which runs `zig build`; it is the run's one debug build, made before the other targets start |
| `unit-tests` | [test-unit.sh](test-unit.md) |
| `coverage` | [test-coverage.sh](test-coverage.md) with `COVERAGE_MINIMUM_PERCENT=90`, the share CI requires; Linux only, since kcov runs only there. Where kcov runs, it is the unit test run too: when `unit-tests` or `coverage` is wanted, only the coverage run starts, and it records both baselines |
| `smoke-tests` | [install-acorn.sh](install-acorn.md) and [install-typescript.sh](install-typescript.md) when their pinned versions are missing, then [test-examples.sh](test-examples.md) with every smoke test, `test-targets` included |
| `performance-tests` | only with `--ci` or when `--only` names it: a ReleaseSafe build into `tmp/release-safe`, the one build that is not debug, then [test-performance.sh](test-performance.md) with every performance test, `perf-parallel-scaling` included, held to the targets CI uses (`PERF_TIME_FACTOR=20`, `PERF_MEMORY_FACTOR=1.5`), which allow for a shared machine |
| `parser-check` | [check-test262-parser.sh](check-test262-parser.md), after installing acorn and test262-parser-tests in `/tmp/acorncheck` and fetching Test262 at the conformance checklist's pinned commit into `/tmp/test262` when they are missing |
| `gc-stress` | [check-gc-stress.sh](check-gc-stress.md) with `none`, every smoke test with the build that collects at every 97th allocation, on Linux, only when `--only` names it, since CI's stress job runs it with a fiftieth of JavaScript conformance after every push |
| `compat-esm`, `compat-stdlib`, `compat-node`, `compat-typescript` | [check-compat-esm.sh](check-compat-esm.md), [check-compat-stdlib.sh](check-compat-stdlib.md), [check-compat-node.sh](check-compat-node.md), [check-compat-typescript.sh](check-compat-typescript.md) |
| `compat-bun` | [check-compat-bun.sh](check-compat-bun.md) |
| `conformance` | [check-conformance.sh](check-conformance.md) |

Each command's script calls `record_baseline` from [baseline-lib.sh](../scripts/baseline-lib.sh) as its last step, so a target's baseline moves forward only when its whole suite passed, however the command was started, and a failed target runs again on the next run. [docs/what-changed.md](../docs/what-changed.md) lists the runs that record nothing. The first target that fails stops every other target still running, with all it started, and the script exits with that target's exit code; it exits with code 0 when every target it ran passed, or when no target had changes. A target `what-changed.yaml` lists that the script does not know fails with a message to add it here.

`conformance` runs only with `--ci`, as the test workflows run the script, or when `--only` names it: at the maintainer's word of 30 December 2026, JavaScript conformance is left out of local runs, the pre-commit hook's and `--force`'s included, and must pass in CI, whose Linux and Windows test workflows run it after every push. [check-conformance.sh](check-conformance.md) still runs it by hand.

`performance-tests` runs only with `--ci` or when `--only` names it: at the maintainer's word of 30 December 2026, the performance tests and the ReleaseSafe build that only they use are left out of local runs, the pre-commit hook's and `--force`'s included, so a local run builds jsn once, and they must pass in CI, whose test workflows run them on all five platforms. `scripts/test-everything.sh --only performance-tests` runs them by hand.

`gc-stress` runs only when `--only` names it, never in a local run or with `--ci` alone: at the maintainer's word of 30 December 2026, the collector's stress check is left out of the pre-commit hook, to keep the commit check short, and runs in CI's own stress job after every push. `scripts/test-everything.sh --only gc-stress`, or [check-gc-stress.sh](check-gc-stress.md), runs it by hand.

Three targets do not run beside the others. `conformance`, when it runs, runs first, alone, before the rest start: it compiles and runs over 46,000 programs, about 25 minutes from an empty cache on four processors and seconds when nothing it reads changed, and beside the other targets it ran past its 30-minute target. If it fails, nothing else runs. With `--ci` it runs last instead, after the performance tests, and every target runs whatever the others did, so a time limit that cuts conformance off leaves every other target's result. `unit-tests` and `coverage` share one lane and run one after the other, because both run the same test binaries, which are not made to run twice at once. `performance-tests` runs alone once the rest have passed, because it times the compiler and its parallel-speedup check would fail on a machine busy with other targets. Its ReleaseSafe build is made before the targets start, because made beside them it slowed the unit tests and the parser check past their targets. The other targets run two at a time, the longest first, or as many as the `TEST_EVERYTHING_LANES` environment variable says: each suite runs four programs at a time on its own, and with all eight side by side on four processors they slowed one another so much that the unit tests took 580 s of their 600, the ES module checklist 359 of its 360 and the parser check 542 of its 600, which takes 112 s alone. Two at a time keeps each suite near its own time, and the hook's total about the same, since every suite keeps the processors busy. A run builds jsn once, at the maintainer's word of 30 December 2026 ("No second builds ever."): the shared steps make the debug build, through `build.sh` when `compile` is wanted, and set `JSN_BUILT_BY_TEST_EVERYTHING`, so `test-unit.sh` and `test-coverage.sh` build nothing again, and no other target's command builds. Run alone, each of those scripts still builds what it needs. The smoke tests' install of the npm tools finds them in place and writes nothing, so targets running side by side never write the same files. what-changed takes a lock around each `baseline capture`, so targets that pass at the same moment record their baselines safely.

It needs `zig`, node v26 with `npm`, `git`, `jq` and `what-changed` on the path, as `mise.toml` pins them, and `kcov` on Linux for the coverage check.

The ReleaseSafe build for the performance tests takes its runtime packages from `JSN_RUNTIME_PACKAGES_RELEASE_SAFE` when a test workflow names a folder there, and otherwise builds them itself, never taking the debug packages that `JSN_RUNTIME_PACKAGES` may name. In GitHub Actions each target's log is folded into a group of its own.
