# perf-stages-statements.sh

A performance test of each stage of the compile on a large program. It generates the program of [perf-large-program](perf-large-program.md), 1,000 modules of 100 functions with 10 `console.log` lines each, a million statements, compiles it three times with the given compiler and `--timings`, and checks the middle time of each stage against its target for the platform it runs on, and the peak memory against 256 MiB. Most of the code it generates is write blocks, so it holds code generation for the platform to its target.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-stages-statements.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, built with `-Doptimize=ReleaseSafe`. |

It needs `measure` beside the compiler, which `zig build` builds. It works in a temporary directory under `tmp/` and removes it when it ends. It prints the time of each stage, then `MET` or `MISSED` for each target, then exits with code 0 and prints `PASS` when every target was met, and exits with code 1 and prints `FAIL` otherwise. The targets for each platform are in the script and in [docs/performance.md](../docs/performance.md#stage-targets).
