# perf-hello.sh

A performance test of the cost of starting the compiler and its workers. It compiles `examples/hello.js` three times with the given compiler and checks that the compile takes at most 0.05 s and the peak memory is at most 12 MiB, which leaves room for Windows, where the same compile counts about 5 MiB more than on Linux.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-hello.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, built with `-Doptimize=ReleaseSafe`. |

It needs `measure` beside the compiler, which `zig build` builds. It prints `MET` or `MISSED` for each target, then exits with code 0 and prints `PASS` when every target was met, and exits with code 1 and prints `FAIL` otherwise. [docs/performance.md](../docs/performance.md) lists every target.
