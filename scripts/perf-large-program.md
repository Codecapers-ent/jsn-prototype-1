# perf-large-program.sh

A performance test of every stage on a large program. It generates 1,000 modules of 100 functions with 10 `console.log` lines each, about 50 MiB of source and a million statements, compiles it three times with the given compiler at the default `--parallel` count and checks that the compile takes at most 1.0 s and the peak memory is at most 256 MiB.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-large-program.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, built with `-Doptimize=ReleaseSafe`. |

It needs `measure` beside the compiler, which `zig build` builds. It works in a temporary directory under `tmp/` and removes it when it ends. It prints `MET` or `MISSED` for each target, then exits with code 0 and prints `PASS` when every target was met, and exits with code 1 and prints `FAIL` otherwise. [docs/performance.md](../docs/performance.md) lists every target.
