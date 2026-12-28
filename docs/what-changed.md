# Running the tests that changed: what-changed and the pre-commit hook

jsn uses [what-changed](https://github.com/ashleydavis/what-changed) to run, before every commit, each build and test target whose files changed since that target last passed. Every test the repository has that runs locally is a target, so a commit is refused unless its changes pass the same checks CI runs, and a change no target watches, such as documentation alone, costs nothing.

## The pieces

| File | What it does |
| --- | --- |
| `mise.toml` | Pins what-changed to an exact release, beside Zig; `mise install` installs both. Release 0.0.8 is the first with builds for every runner CI uses, Linux and Windows on ARM included. |
| `what-changed.yaml` | The targets and the paths each one watches: `always` lists the build files that decide every target, and `ignore` leaves out Markdown, which no build or test reads. |
| `.what-changed/` | The tool's hash cache and the baseline of each target, local to the clone and in `.gitignore`. |
| [scripts/run-changed.sh](../scripts/run-changed.md) | Runs the targets `what-changed targets` prints, in parallel and failing fast, each with a command that ends `&& what-changed baseline capture <target>`, so a baseline is recorded only when its target passed. |
| `.githooks/pre-commit` | Runs `run-changed.sh` (through `mise exec` when mise is installed) and refuses the commit when it fails. |
| [scripts/install-hooks.sh](../scripts/install-hooks.md) | Links the hook into the clone's hooks directory, once per clone, with no change to git's configuration. |

```mermaid
flowchart LR
    commit[git commit] --> hook[.githooks/pre-commit]
    hook --> driver[scripts/run-changed.sh]
    driver --> ask[what-changed targets]
    ask --> run[each changed target's command]
    run -->|passed| capture[what-changed baseline capture]
    run -->|failed| refuse[commit refused]
```

## The targets

| Target | Watches | Runs |
| --- | --- | --- |
| `compile` | `src` | `zig build` |
| `unit-tests` | `src`, the unit test script | every unit test |
| `coverage` | `src`, `examples/hello.js`, the coverage script | the coverage check, which must run at least 90% of `src/`, as CI requires; Linux only |
| `smoke-tests` | `src`, `examples`, `scripts` | every smoke test against node v26, `test-targets` included |
| `performance-tests` | `src`, `examples`, the performance scripts | every performance test, `perf-parallel-scaling` included, held to the targets CI uses |
| `parser-check` | `src/lib`, the parser check and `acorn-tree.mjs` | the parser against Test262's syntax tests and acorn's trees; a file that calls eval directly is a banned test, counted in its own column, only when jsn's one error is its exact "eval is not supported" refusal, and any other error fails, as [check-test262-parser.md](../scripts/check-test262-parser.md) explains |
| `compat-bun` | `src`, `compat/bun`, its scripts | the Bun standard library checklist, against Bun, which never fails on a failed check |
| `compat-esm`, `compat-stdlib`, `compat-node`, `compat-typescript` | `src`, their checks and scripts | the compatibility checklists, which never fail on a failed check |
| `conformance` | `src`, its script | the JavaScript conformance checklist |

Every target also watches `build.zig`, `build.zig.zon`, `mise.toml`, `what-changed.yaml`, and `scripts/test-targets.tsv` and `scripts/test-target-lib.sh`, which hold each suite's target time and fail a suite that runs past it ([testing.md](testing.md#target-times)). CI's Windows unit tests run in the `unit-tests` target on a Windows machine; jsn has no local way to run them on another system.

## Working with it

- Run `scripts/install-hooks.sh` once in each clone, after `mise install`.
- `scripts/run-changed.sh` runs the changed targets by hand, and `scripts/run-changed.sh --all` runs every target.
- The targets run in parallel and fail fast. The script first makes what they share, one step after another: the debug build, the release build when the parser check needs it (otherwise the release build for the performance tests runs beside the targets), acorn and TypeScript in `tmp/node-tools` and the parser check's inputs, so the builds and installs each target's own command repeats find everything up to date and no two targets write the same files at once. Then every target runs at the same time in its own process group, its output in `tmp/run-changed/<target>.log`, printed when it ends. The first that fails stops all the others, and the script exits with its code. Two exceptions: `unit-tests` and `coverage` share one lane and run one after the other, because both run the same test binaries; and `performance-tests` runs alone after everything else, because it times the compiler and its parallel-speedup check would fail on a busy machine. what-changed takes a lock around each `baseline capture`, so targets that pass at the same time can record their baselines at once, as what-changed's AI quick reference expects.
- A target that fails keeps its old baseline, so it runs again on the next commit until it passes.
- A new test script or folder of tests needs its paths in `what-changed.yaml`, under the target that runs it or a new target with its command in `run-changed.sh`. `what-changed summary` lists the files no target watches.
- Never capture a baseline for a target that did not run and pass: the tool would treat its files as passing, and the next change could skip a failing test.
- The tool sees only files in the repository: Test262 in `/tmp/test262`, the node tools in `tmp/node-tools` and node itself are outside it.
