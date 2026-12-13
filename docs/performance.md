# Performance

The performance tests hold the compiler to targets for compile time and peak memory. Each test generates a program, or uses an example, compiles it with the optimized compiler and fails when a measurement is above its target. They run in a Performance tests job for each platform in the [Test Compiler workflow](workflows/test-compiler.md) on every push to `main`, so a change that makes the compiler slower or larger than a target on any platform turns the run red. Every platform has the same targets.

```sh
zig build -Doptimize=ReleaseFast --prefix tmp/release
scripts/test-performance.sh tmp/release/bin/jsn tmp/performance
```

## Targets

| Test | Program | Target |
| --- | --- | --- |
| [perf-hello](../scripts/perf-hello.md) | `examples/hello.js` | Compile time at most 0.05 s. Peak memory at most 8 MiB. |
| [perf-many-modules](../scripts/perf-many-modules.md) | An entry module that imports 5,000 small modules. | Compile time at most 0.25 s. Peak memory at most 32 MiB. |
| [perf-large-program](../scripts/perf-large-program.md) | 1,000 modules of 100 functions with 10 `console.log` lines each: about 50 MiB of source and a million statements. | Compile time at most 1.0 s at the default `--parallel` count. Peak memory at most 256 MiB. |
| [perf-parallel-scaling](../scripts/perf-parallel-scaling.md) | 500 modules of 100 functions with 10 `console.log` lines each. | The default `--parallel` count takes at most 0.80 of the time `--parallel 1` takes, on a machine with 2 CPUs or more. Local runs only: CI leaves it out. |
| [perf-parse](../scripts/perf-parse.md) | A generated module that uses every area of the parser's grammar, repeated to about 32 MiB, printed with `--parse` to `/dev/null`. | Parse time at most 2.0 s. Peak memory at most 16 MiB, whatever the size of the file. |
| [perf-streaming](../scripts/perf-streaming.md) | One 256 MiB entry module, almost all of it lines of spaces. | Compile time at most 1.0 s, at least 256 MiB a second. Peak memory at most 8 MiB, whatever the size of the file. |

perf-parse measures the parser alone, through `jsn --parse`, so a change that slows the tokenizer or the parser shows on its own, apart from lowering, code generation and linking. Its memory target holds the parser to one top-level item at a time.

Each target is about twice what the compiler needs on a healthy 4-CPU machine, so a busy CI runner does not fail a test, while a change that doubles a cost does. A time is the middle of three compiles, and a peak memory is the largest of the three.

CI runs every test but perf-parallel-scaling. The CI runners' 2 CPUs are two threads of one core, and two threads on one core run little faster than one, so the default count takes 0.83 to 1.00 of the one-worker time there whatever the compiler does. On a machine with 2 separate cores it takes about 0.64, and on 4 cores about 0.48. Run it locally after a change to loading:

```sh
scripts/perf-parallel-scaling.sh tmp/release/bin/jsn
```

## How the tests are measured

- **The `measure` command.** `measure <output-file> <command> [<argument>...]` runs the command, waits for it and writes its wall time in seconds and its peak memory in KiB to the output file, on one line: `0.42 10240`. It exits with the command's exit code, or 1 when the command could not run or a signal ended it.
- **The same measure on every platform.** `measure` gets the peak memory from the operating system when the compile ends, the way Zig's own build runner does: the peak resident set size on Linux and macOS and the peak working set on Windows. So the memory targets mean the same on every platform, and the tests need no other tool.
- **Optimized build.** The targets are for the compiler built with `-Doptimize=ReleaseFast`, the build a person would use. A debug build is many times slower and is not held to them.
- **One at a time.** `scripts/test-performance.sh` runs the tests one after another, never at once, so one test does not slow another down.
- **The whole compile.** `measure`, which `zig build` builds beside the compiler, runs each compile and measures it from start to exit: reading the arguments, loading and parsing every file, lowering it, generating its machine code, linking it with the runtime image and writing the executable. The generated files are written before the timing starts.

## Adding a test

A new performance test is a script `scripts/perf-<name>.sh` that takes the compiler as its one argument, sources `scripts/perf-test-lib.sh` and checks each measurement with `perf_check`. `scripts/test-performance.sh` runs every `perf-*.sh` script it finds, so a new test needs no other change. Each new language feature that adds work to a compile gets a test or a bigger program in an existing test, and its target goes in the table above.
