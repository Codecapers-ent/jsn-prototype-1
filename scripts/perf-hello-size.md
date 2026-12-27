# perf-hello-size.sh

A performance test of tree shaking. It compiles hello world, `console.log("Hello, world!");`, as an ES module (`hello.mjs`) and as CommonJS (`hello.js`) for every target, and checks that each executable is under 1 MB (1,000,000 bytes). [docs/tree-shaking.md](../docs/tree-shaking.md) explains what keeps it there and what each part of the runtime in an executable is for, which `jsn --runtime-parts` lists.

```sh
zig build -Doptimize=ReleaseFast --prefix tmp/release
scripts/perf-hello-size.sh tmp/release/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It prints `MET` or `MISSED` for each executable, then exits with code 0 and prints `PASS` when every one is under 1 MB, and exits with code 1 and prints `FAIL` otherwise. [docs/performance.md](../docs/performance.md) lists every target.
