# perf-stages-calls.sh

A performance test of each stage of the compile on a program of calls between modules. It generates 1,000 modules of 100 exported functions with 10 calls each, every call to a function the module imports from the next module, a million calls in all, compiles it three times with the given compiler and `--timings`, and checks the middle time of each stage against its target for the platform it runs on, and the peak memory against 256 MiB. Every call has to be resolved across modules and written as a call instruction, so it holds resolving and code generation for the platform to their targets. The program is only compiled: its calls go round the modules for ever. On aarch64 it generates 500 modules, half a million calls, since a call there reaches 128 MiB at most and a million calls make an executable of about 200 MB.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/perf-stages-calls.sh tmp/release-safe/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test, built with `-Doptimize=ReleaseSafe`. |

It needs `measure` beside the compiler, which `zig build` builds. It works in a temporary directory under `tmp/` and removes it when it ends. It prints the time of each stage, then `MET` or `MISSED` for each target, then exits with code 0 and prints `PASS` when every target was met, and exits with code 1 and prints `FAIL` otherwise. The targets for each platform are in the script and in [docs/performance.md](../docs/performance.md#stage-targets).
