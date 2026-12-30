# Running the tests that changed: what-changed and the pre-commit hook

jsn uses [what-changed](https://github.com/ashleydavis/what-changed) to run, before every commit, each build and test target whose files changed since that target last passed. Every test the repository has that runs locally is a target, so a commit is refused unless its changes pass the same checks CI runs, and a change no target watches, such as documentation alone, costs nothing.

## The pieces

| File | What it does |
| --- | --- |
| `mise.toml` | Pins what-changed to an exact release, beside Zig; `mise install` installs both. Release 0.0.8 is the first with builds for every runner CI uses, Linux and Windows on ARM included. |
| `what-changed.yaml` | The targets and the paths each one watches: `always` lists the build files that decide every target, and `ignore` leaves out Markdown, which no build or test reads. |
| `.what-changed/` | The tool's hash cache and the baseline of each target, local to the clone and in `.gitignore`. |
| [scripts/test-everything.sh](../scripts/test-everything.md) | The "test everything" script of what-changed's guide: runs the targets `what-changed targets` prints, in parallel and failing fast, or every target with `--force`, and with `--plan` prints them and runs nothing. It records no baseline itself. |
| [scripts/baseline-lib.sh](../scripts/baseline-lib.sh) | `record_baseline`, which each target's own command calls as its last step: the suite's script, or [scripts/build.sh](../scripts/build.sh) for `compile`. It runs `what-changed baseline capture <target>` only after the whole suite passed, so a pass is recorded however the command was started, by hand, by the script or by the hook. |
| `.githooks/pre-commit` | Runs `test-everything.sh` (through `mise exec` when mise is installed) and refuses the commit when it fails. |
| `.githooks/commit-msg` | Refuses a commit that changes `src/runtime/graph.zon` without a `Graph: <part>: ...` line in its message for each part it changes ([runtime-graph.md](runtime-graph.md)). |
| [scripts/install-hooks.sh](../scripts/install-hooks.md) | Links both hooks into the clone's hooks directory, once per clone, with no change to git's configuration. |

```mermaid
flowchart LR
    commit[git commit] --> hook[.githooks/pre-commit]
    hook --> driver[scripts/test-everything.sh]
    driver --> ask[what-changed targets]
    ask --> run[each changed target's command]
    run -->|whole suite passed| capture[its own what-changed baseline capture]
    run -->|failed| refuse[commit refused]
```

## The targets

| Target | Watches | Runs |
| --- | --- | --- |
| `compile` | `src` | `scripts/build.sh`, which runs `zig build` |
| `unit-tests` | `src`, the unit test script | every unit test |
| `coverage` | `src`, `examples/hello.js`, the coverage script | the coverage check, which must run at least 90% of `src/`, as CI requires; Linux only. On Linux it is also the unit test run, so it runs for either target and records both |
| `smoke-tests` | `src`, `examples`, `scripts` | every smoke test against node v26, `test-targets` included |
| `performance-tests` | `src`, `examples`, the performance scripts | not run by the hook: every performance test, `perf-parallel-scaling` included, held to the targets CI uses, run in CI and by hand with `scripts/test-everything.sh --only performance-tests` |
| `parser-check` | `src/lib`, the parser check and `acorn-tree.mjs` | the parser against Test262's syntax tests and acorn's trees; a file that calls eval directly is a banned test, counted in its own column, only when jsn's one error is its exact "eval is not supported" refusal, and any other error fails, as [check-test262-parser.md](../scripts/check-test262-parser.md) explains |
| `gc-stress` | the collector, the code that lays out what it traces, `examples/gc` and the stress check, on Linux | not run by the hook: every smoke test with the build that collects at every 97th allocation, run in CI's stress job and by hand with `scripts/test-everything.sh --only gc-stress`, as [check-gc-stress.md](../scripts/check-gc-stress.md) explains |
| `compat-bun` | `src`, `compat/bun`, its scripts | the Bun standard library checklist, against Bun, which never fails on a failed check |
| `compat-esm`, `compat-stdlib`, `compat-node`, `compat-typescript` | `src`, their checks and scripts | the compatibility checklists, which never fail on a failed check |
| `conformance` | `src`, its script | the JavaScript conformance checklist, which `test-everything.sh` runs only with `--ci` or `--only conformance`, so the hook leaves it out and CI runs it |

Every target also watches `build.zig`, `build.zig.zon`, `mise.toml`, `what-changed.yaml`, and `scripts/test-targets.tsv` and `scripts/test-target-lib.sh`, which hold each suite's target time and fail a suite that runs past it ([testing.md](testing.md#target-times)). CI's Windows unit tests run in the `unit-tests` target on a Windows machine; jsn has no local way to run them on another system.

## Where it differs from what-changed's guide

The set-up follows the guide in what-changed's README and `docs/AI-QUICK-REF.md`: the script is `scripts/test-everything.sh`, with `--force` and `--plan`, and each target's own command records its baseline. It adds three things the guide does not have: the targets run two at a time and the first failure stops the rest, each suite fails when it runs past its target time ([testing.md](testing.md#target-times)), and a run that checked less than the hook does records nothing. The hook's message on a failure leaves out the guide's `git commit --no-verify` tip, because CLAUDE.md bans skipping the hook.

## Working with it

- Run `scripts/install-hooks.sh` once in each clone, after `mise install`.
- `scripts/test-everything.sh` runs the changed targets by hand, `scripts/test-everything.sh --force` runs every target, and `scripts/test-everything.sh --plan` prints the targets it would run and runs nothing, as what-changed's guide has them.
- Each target's own command records its baseline, as what-changed's guide says, through `record_baseline` in `scripts/baseline-lib.sh`, called as the last step of each suite's script and of `scripts/build.sh`. So a suite run by hand records its pass too. A run that checked less than the hook does records nothing, and says why: one with tests left out, a filter or a share of the tests, a pin other than the script's own, a lower coverage minimum than the hook's 90%, looser performance targets than the hook's, CI's targets (`CI=true`) or another file of target times; one where what-changed is not on the path, as in CI; and one that ran a compiler other than this repository's own build, or a build older than the source, which `record_baseline` checks by building again and seeing that nothing changes.
- The targets run two at a time and fail fast. The script first makes what they share, one step after another: the run's one debug build, the ReleaseSafe build when the performance tests are asked for, acorn and TypeScript in `tmp/node-tools` and the parser check's inputs, so no target builds again and no two targets write the same files at once. Then the targets run two at a time, the longest first, each in its own process group, its output in `tmp/test-everything/<target>.log`, printed when it ends. Beside each other, all eight slowed one another past or close to their target times, as [test-everything.md](../scripts/test-everything.md) says. The first that fails stops all the others, and the script exits with its code. Two exceptions: `unit-tests` and `coverage` share one lane and run one after the other, because both run the same test binaries; and `performance-tests` runs alone after everything else, because it times the compiler and its parallel-speedup check would fail on a busy machine. The ReleaseSafe build is made first, not beside the targets, because beside them it slowed the unit tests and the parser check past their targets. what-changed takes a lock around each `baseline capture`, so targets that pass at the same time can record their baselines at once, as what-changed's AI quick reference expects.
- A target that fails keeps its old baseline, so it runs again on the next commit until it passes.
- A new test script or folder of tests needs its paths in `what-changed.yaml`, under the target that runs it or a new target with its command in `test-everything.sh`, and its script calls `record_baseline` as its last step. `what-changed summary` lists the files no target watches.
- Never capture a baseline for a target that did not run and pass: the tool would treat its files as passing, and the next change could skip a failing test.
- The tool sees only files in the repository: Test262 in `/tmp/test262`, the node tools in `tmp/node-tools` and node itself are outside it.
