# run-changed.sh

Runs every build and test target whose watched files changed since it last passed, as [what-changed](../docs/what-changed.md) decides from `what-changed.yaml`, and records each target's baseline when it passes. The [pre-commit hook](../.githooks/pre-commit) runs it before every commit.

```sh
scripts/run-changed.sh
scripts/run-changed.sh --all
```

| Argument | Required | What it does |
| --- | --- | --- |
| `--all` | No | Runs every target that can run on this machine, changed or not. |

It asks `what-changed targets` which targets to run, makes what they share one step after another (the debug build, the ReleaseFast build into `tmp/release` when the parser check needs it, acorn and TypeScript in `tmp/node-tools` and the parser check's inputs), then runs the targets' commands in parallel, each in its own process group with its output in `tmp/run-changed/<target>.log`, printed when it ends:

| Target | Command |
| --- | --- |
| `compile` | `zig build` |
| `unit-tests` | [test-unit.sh](test-unit.md) |
| `coverage` | [test-coverage.sh](test-coverage.md) with `COVERAGE_MINIMUM_PERCENT=90`, the share CI requires; Linux only, since kcov runs only there |
| `smoke-tests` | [install-acorn.sh](install-acorn.md) and [install-typescript.sh](install-typescript.md) when their pinned versions are missing, then [test-examples.sh](test-examples.md) with every smoke test, `test-targets` included |
| `performance-tests` | a ReleaseFast build into `tmp/release`, then [test-performance.sh](test-performance.md) with every performance test, `perf-parallel-scaling` included, held to the targets CI uses (`PERF_TIME_FACTOR=20`, `PERF_MEMORY_FACTOR=1.5`), which allow for a shared machine |
| `parser-check` | [check-test262-parser.sh](check-test262-parser.md), after installing acorn and test262-parser-tests in `/tmp/acorncheck` and fetching Test262 at the conformance checklist's pinned commit into `/tmp/test262` when they are missing |
| `compat-esm`, `compat-stdlib`, `compat-node`, `compat-typescript` | [check-compat-esm.sh](check-compat-esm.md), [check-compat-stdlib.sh](check-compat-stdlib.md), [check-compat-node.sh](check-compat-node.md), [check-compat-typescript.sh](check-compat-typescript.md) |
| `compat-bun` | [check-compat-bun.sh](check-compat-bun.md) |
| `conformance` | [check-conformance.sh](check-conformance.md) |

Each command ends with `&& what-changed baseline capture <target>`, so a target's baseline moves forward only when it passed, and a failed target runs again on the next run. The first target that fails stops every other target still running, with all it started, and the script exits with that target's exit code; it exits with code 0 when every target it ran passed, or when no target had changes. A target `what-changed.yaml` lists that the script does not know fails with a message to add it here.

Three targets do not run beside the others. `conformance` runs first, alone, before the rest start: it compiles and runs over 46,000 programs, about 25 minutes from an empty cache on four processors and seconds when nothing it reads changed, and beside the other targets it ran past its 30-minute target. If it fails, nothing else runs. `unit-tests` and `coverage` share one lane and run one after the other, because both run the same test binaries, which are not made to run twice at once. `performance-tests` runs alone once the rest have passed, its ReleaseFast build made beside the other targets when the parser check has not already made it, because it times the compiler and its parallel-speedup check would fail on a machine busy with other targets. Every command still builds and installs what it needs, so it works on its own; after the shared steps those find everything up to date and write nothing, so targets running side by side never write the same files. what-changed takes a lock around each `baseline capture`, so targets that pass at the same moment record their baselines safely.

It needs `zig`, node v26 with `npm`, `git`, `jq` and `what-changed` on the path, as `mise.toml` pins them, and `kcov` on Linux for the coverage check.
