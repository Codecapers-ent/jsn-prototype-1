# Performance

The performance tests hold the compiler to targets for compile time and peak memory. Each test generates a program, or uses an example, compiles it with the optimized compiler and fails when a measurement is above its target. They run in a Performance tests job for each platform in each platform's [test workflow](workflows/test-compiler.md) on every push to `main`, so a change that makes the compiler slower or larger than a target on any platform turns the run red. Every platform has the same targets, except the stage targets, which are set for each platform.

```sh
zig build -Doptimize=ReleaseSafe --prefix tmp/release-safe
scripts/test-performance.sh tmp/release-safe/bin/jsn tmp/performance
```

## Targets

| Test | Program | Target |
| --- | --- | --- |
| [perf-hello](../scripts/perf-hello.md) | `examples/hello.js` | Compile time at most 0.05 s. Peak memory at most 12 MiB. |
| [perf-hello-size](../scripts/perf-hello-size.md) | `console.log("Hello, world!")` as an ES module and as CommonJS, for every target. | Each executable under 1 MB (1,000,000 bytes), with the ReleaseSafe build's runtime. |
| [perf-many-modules](../scripts/perf-many-modules.md) | An entry module that imports 5,000 small modules. | Compile time at most 0.25 s. Peak memory at most 32 MiB. |
| [perf-large-program](../scripts/perf-large-program.md) | 1,000 modules of 100 functions with 10 `console.log` lines each: about 50 MiB of source and a million statements. | Compile time at most 1.0 s at the default `--parallel` count. Peak memory at most 256 MiB. |
| [perf-parallel-scaling](../scripts/perf-parallel-scaling.md) | 500 modules of 100 functions with 10 `console.log` lines each. | The default `--parallel` count takes at most 0.80 of the time `--parallel 1` takes, on a machine with 2 CPUs or more. Local runs only: CI leaves it out. |
| [perf-parse](../scripts/perf-parse.md) | A generated module that uses every area of the parser's grammar, repeated to about 32 MiB, printed with `--parse` to `/dev/null`. | Parse time at most 2.0 s. Peak memory at most 16 MiB, whatever the size of the file. |
| [perf-stages-statements](../scripts/perf-stages-statements.md) | The program of perf-large-program: a million `console.log` statements. | Each stage of the compile at most its target for the platform, in [Stage targets](#stage-targets). Peak memory at most 256 MiB. |
| [perf-stages-calls](../scripts/perf-stages-calls.md) | 1,000 modules of 100 exported functions with 10 calls each to functions of the next module: a million calls between modules. On aarch64, 500 modules: half a million calls, since a call there reaches 128 MiB at most. | Each stage of the compile at most its target for the platform, in [Stage targets](#stage-targets). Peak memory at most 256 MiB. |
| [perf-streaming](../scripts/perf-streaming.md) | One 256 MiB entry module, almost all of it lines of spaces. | Compile time at most 1.0 s, at least 256 MiB a second. Peak memory at most 12 MiB, whatever the size of the file, which includes the pages of the runtime image built into the compiler that the compile reads; the linker lets each page of the image go once it has copied it, so the image's 14 MB for x86_64 never counts in full. |
| [perf-gc-flat-heap](../scripts/perf-gc-flat-heap.md) | The long programs in `scripts/perf-gc-programs`, each run for 20 and for 80 rounds of values that nothing keeps once a round ends. | The 80-round run's peak memory at most 8 MiB above the 20-round run's, and each 80-round run at most 4 s. |

perf-parse measures the parser alone, through `jsn --parse`, so a change that slows the tokenizer or the parser shows on its own, apart from lowering, code generation and linking. Its memory target holds the parser to one top-level item at a time.

Each target is about twice what the compiler needs on a healthy 4-CPU machine, so a change that doubles a cost fails a test. A time is the middle of three compiles, and a peak memory is the largest of the three.

### Starting a program

`jsn run` starts a program at least as fast as the faster of Node.js v26 and Bun 1.4.5 does on the same machine. The time runs from starting the command to the program's first line of output, so it includes compiling. It is measured for a one-line program and for one that imports a large tree of packages, each with an empty cache and with a full one. [run.md](run.md#how-it-starts-fast) explains how jsn meets it.

## Targets in CI

Local runs leave the performance tests out, at the maintainer's word on 30 December 2026, so a local run builds jsn once, the debug build; the pre-commit hook does not run them, and they must pass in CI, whose test workflows run them on all five platforms. `scripts/test-everything.sh --only performance-tests` runs them by hand, with the ReleaseSafe build it makes first.

The targets in this doc are the ones a local run holds the compiler to. In CI, where GitHub sets `CI` to `true`, `perf_check` multiplies every time target by 20 and every memory target by 1.5. GitHub's shared runners compile several times slower than a quiet machine and vary from run to run: in the first runs, stage times reached up to 17 times their targets and peak memory up to 1.21 times. So CI still catches a compile that has become many times slower or larger, and a local run catches a smaller regression. `PERF_TIME_FACTOR` and `PERF_MEMORY_FACTOR` set either factor for any run, and each line of a test's output names the factor it applied.

CI runs every test but perf-parallel-scaling. The CI runners' 2 CPUs are two threads of one core, and two threads on one core run little faster than one, so the default count takes 0.83 to 1.00 of the one-worker time there whatever the compiler does. On a machine with 2 separate cores it takes about 0.64, and on 4 cores about 0.48. Run it locally after a change to loading:

```sh
scripts/perf-parallel-scaling.sh tmp/release-safe/bin/jsn
```

## Stage targets

The two stage tests compile with `--timings`, which prints the time of each stage of the compile, and check each stage against its target for the platform the test runs on. So a change that slows code generation, or any other single stage, fails the test even when the total still meets its target, and every platform's own code generator is held to a target on its own runner. [how-it-works.md](how-it-works.md#stage-timings) says where each stage starts and ends. A stage's time is the middle of three compiles.

The runners differ, so each platform has its own targets, set from the times CI measured on its runner. Each target is about three times the measured time, because the shared runners vary that much from run to run, and no target is below 0.05 s, because a stage that short can be stretched by the system scheduling another process. The write stage of the large program has more room on every platform: it writes an executable of 70 to 105 MiB, which takes 0.01 to 0.04 s, and a shared runner's disk can stall a write that large for longer than a small one. Its target of 0.25 s still fails a write that has gone back to one large write, which took 0.65 s on Windows and 0.36 s on Linux on x86_64.

perf-stages-statements, a million `console.log` statements, in seconds:

| Platform | load | resolve | layout | generate | free | write |
| --- | --- | --- | --- | --- | --- | --- |
| x86_64-linux | 0.50 | 0.05 | 0.05 | 0.15 | 0.05 | 0.25 |
| aarch64-linux | 0.35 | 0.05 | 0.05 | 0.12 | 0.05 | 0.25 |
| x86_64-macos | 0.50 | 0.06 | 0.05 | 0.60 | 0.05 | 0.25 |
| aarch64-macos | 0.25 | 0.05 | 0.05 | 0.10 | 0.05 | 0.25 |
| x86_64-windows | 0.55 | 0.05 | 0.05 | 0.10 | 0.05 | 0.25 |

perf-stages-calls, a million calls between modules, in seconds:

| Platform | load | resolve | layout | generate | free | write |
| --- | --- | --- | --- | --- | --- | --- |
| x86_64-linux | 0.30 | 0.12 | 0.05 | 0.05 | 0.05 | 0.10 |
| aarch64-linux | 0.20 | 0.10 | 0.05 | 0.05 | 0.05 | 0.10 |
| x86_64-macos | 0.40 | 0.18 | 0.05 | 0.08 | 0.05 | 0.10 |
| aarch64-macos | 0.20 | 0.06 | 0.05 | 0.05 | 0.05 | 0.10 |
| x86_64-windows | 0.35 | 0.12 | 0.05 | 0.05 | 0.05 | 0.10 |

The x86_64 macOS generate target is wider than the other platforms', because generating a macOS executable includes hashing every page of it for its code signature, which is slowest on the Intel runner: 0.19 s there for the large program, against 0.03 s on Apple silicon. The aarch64 macOS load targets are wider than three times the measured time, because the same compiler took from 0.67 s to 3.26 s to load the million statements on that runner in CI, with no change to the compiler between the runs. The write targets of the small executable have a floor of 0.10 s, because a disk can stall a write for longer than the scheduler stalls a stage.

## How the tests are measured

- **The `measure` command.** `src/measure.zig` builds it. `measure <output-file> <command> [<argument>...]` runs the command, waits for it and writes its wall time in seconds and its peak memory in KiB to the output file, on one line: `0.42 10240`. It exits with the command's exit code, or 1 when the command could not run or a signal ended it.
- **The same measure on every platform.** `measure` gets the peak memory from the operating system when the compile ends, the way Zig's own build runner does: the peak resident set size on Linux and macOS and the peak working set on Windows. So the memory targets mean the same on every platform, and the tests need no other tool.
- **ReleaseSafe build.** The tests time the compiler built with `-Doptimize=ReleaseSafe`, whose runtime and C libraries are ReleaseSafe too, the one build that is not debug (CLAUDE.md, "Debug builds for every test"). The targets were first set on a `ReleaseFast` build, which nothing uses any more.
- **One at a time.** `scripts/test-performance.sh` runs the tests one after another, never at once, so one test does not slow another down.
- **Each stage.** `jsn --timings` times each stage on the compiler's own monotonic clock, from the end of the stage before it, and prints the times on standard error. The stage tests read them from there. [how-it-works.md](how-it-works.md#stage-timings) says what each stage covers in the compiler's pipeline: the load stage covers parsing, scope analysis, lowering and making the machine code of every module, because the workers do all of that per module, and the resolve, layout and generate stages are the linker's.
- **The whole compile.** `measure`, which `zig build` builds beside the compiler, runs each compile and measures it from start to exit: reading the arguments, loading and parsing every file, lowering it, generating its machine code, linking it with the runtime image and writing the executable. The generated files are written before the timing starts.

## Adding a test

A new performance test is a script `scripts/perf-<name>.sh` that takes the compiler as its one argument, sources `scripts/perf-test-lib.sh` and checks each measurement with `perf_check`. `scripts/test-performance.sh` runs every `perf-*.sh` script it finds, so a new test needs no other change. Each new language feature that adds work to a compile gets a test or a bigger program in an existing test, and its target goes in the table above.
