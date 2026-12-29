# perf-parse.sh

A performance test of the parser. It generates one module of about 32 MiB that uses every area of the grammar of a module, parses it three times with `--parse` and the given compiler, printing the tree to `/dev/null`, and checks that the parse takes at most 2.0 s and the peak memory is at most 16 MiB. The module repeats one block of code with a number in each top-level name, and the parser keeps one top-level item at a time, so the peak memory stays the same whatever the size of the file.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-parse.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, built with `-Doptimize=ReleaseSafe`. |

It needs `measure` beside the compiler, which `zig build` builds. It works in a temporary directory under `tmp/` and removes it when it ends. It prints `MET` or `MISSED` for each target, then exits with code 0 and prints `PASS` when every target was met, and exits with code 1 and prints `FAIL` otherwise. [docs/performance.md](../docs/performance.md) lists every target.
