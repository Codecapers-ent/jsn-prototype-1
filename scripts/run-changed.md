# run-changed.sh

Runs every build and test target whose watched files changed since it last passed, as [what-changed](../docs/what-changed.md) decides from `what-changed.yaml`, and records each target's baseline when it passes. The [pre-commit hook](../.githooks/pre-commit) runs it before every commit.

```sh
scripts/run-changed.sh
scripts/run-changed.sh --all
```

| Argument | Required | What it does |
| --- | --- | --- |
| `--all` | No | Runs every target that can run on this machine, changed or not. |

It asks `what-changed targets` which targets to run and runs each target's command in the order `what-changed.yaml` lists them:

| Target | Command |
| --- | --- |
| `compile` | `zig build` |
| `unit-tests` | [test-unit.sh](test-unit.md) |
| `coverage` | [test-coverage.sh](test-coverage.md) with `COVERAGE_MINIMUM_PERCENT=90`, the share CI requires; Linux only, since kcov runs only there |
| `smoke-tests` | [install-acorn.sh](install-acorn.md), [install-typescript.sh](install-typescript.md), then [test-examples.sh](test-examples.md) with every smoke test, `test-targets` included |
| `performance-tests` | a ReleaseFast build into `tmp/release`, then [test-performance.sh](test-performance.md) with every performance test, `perf-parallel-scaling` included, held to the targets CI uses (`PERF_TIME_FACTOR=20`, `PERF_MEMORY_FACTOR=1.5`), which allow for a shared machine |
| `parser-check` | [check-test262-parser.sh](check-test262-parser.md), after installing acorn and test262-parser-tests in `/tmp/acorncheck` and fetching Test262 at the conformance checklist's pinned commit into `/tmp/test262` when they are missing |
| `compat-esm`, `compat-stdlib`, `compat-node`, `compat-typescript` | [check-compat-esm.sh](check-compat-esm.md), [check-compat-stdlib.sh](check-compat-stdlib.md), [check-compat-node.sh](check-compat-node.md), [check-compat-typescript.sh](check-compat-typescript.md) |
| `conformance` | [check-conformance.sh](check-conformance.md) |

Each command ends with `&& what-changed baseline capture <target>`, so a target's baseline moves forward only when it passed, and a failed target runs again on the next run. The script stops at the first target that fails and exits with its exit code; it exits with code 0 when every target it ran passed, or when no target had changes. A target `what-changed.yaml` lists that the script does not know fails with a message to add it here.

It needs `zig`, node v26 with `npm`, `git`, `jq` and `what-changed` on the path, as `mise.toml` pins them, and `kcov` on Linux for the coverage check.
