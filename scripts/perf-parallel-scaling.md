# perf-parallel-scaling.sh

A performance test that loading in parallel pays off. It generates 500 modules of 100 functions with 10 `console.log` lines each, compiles it three times with `--parallel 1` and three times with the default count, and checks that the default count takes at most 0.80 of the time one worker takes.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-parallel-scaling.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, built with `-Doptimize=ReleaseSafe`. |

It needs `measure` beside the compiler, which `zig build` builds, and a machine with 2 CPUs or more, and fails on a machine with one. It works in a temporary directory under `tmp/` and removes it when it ends. It prints both times, how many threads share each CPU core where `lscpu` can tell, because two CPUs that share one core run two threads little faster than one, and `MET` or `MISSED` for the target, then exits with code 0 and prints `PASS` when the target was met, and exits with code 1 and prints `FAIL` otherwise. [docs/performance.md](../docs/performance.md) lists every target.
