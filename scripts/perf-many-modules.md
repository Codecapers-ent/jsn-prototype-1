# perf-many-modules.sh

A performance test of the cost of each file. It generates a program whose entry module imports 5,000 modules of one short function each, compiles it three times with the given compiler at the default `--parallel` count and checks that the compile takes at most 0.25 s and the peak memory is at most 32 MiB.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-many-modules.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, built with `-Doptimize=ReleaseSafe`. |

It needs `measure` beside the compiler, which `zig build` builds. It works in a temporary directory under `tmp/` and removes it when it ends. It prints `MET` or `MISSED` for each target, then exits with code 0 and prints `PASS` when every target was met, and exits with code 1 and prints `FAIL` otherwise. [docs/performance.md](../docs/performance.md) lists every target.
