# perf-streaming.sh

A performance test of reading a large file. It generates one 256 MiB entry module, almost all of it lines of spaces between its statements, compiles it three times with the given compiler and checks that the compile takes at most 1.0 s and the peak memory is at most 12 MiB, because the compiler reads each file through a small buffer. The 12 MiB includes the pages of the runtime image built into the compiler that the linker reads, which it lets go once each is copied into the executable.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-streaming.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, built with `-Doptimize=ReleaseSafe`. |

It needs `measure` beside the compiler, which `zig build` builds, and 256 MiB of free disk space under `tmp/`. It removes the generated file when it ends. It prints `MET` or `MISSED` for each target, then exits with code 0 and prints `PASS` when every target was met, and exits with code 1 and prints `FAIL` otherwise. [docs/performance.md](../docs/performance.md) lists every target.
