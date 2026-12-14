# perf-test-lib.sh

The shared steps for the performance tests. It is not run on its own: a performance test sources it. [docs/performance.md](../docs/performance.md) lists the tests and their targets.

```sh
source "$(dirname "$0")/perf-test-lib.sh"
perf_test_start hello
perf_measure "$1" "$perf_repository_root/examples/hello.js" "$perf_work_directory/program"
perf_check "Compile time" "$perf_seconds" 0.05 s
perf_test_finish "hello.js compiled in $perf_seconds s."
```

| Function | Arguments | What it does |
| --- | --- | --- |
| `perf_test_start` | `<name>` | Makes a new temporary directory under `tmp/` for the test and sets `perf_work_directory` to it and `perf_repository_root` to the repository root. The directory is removed when the script ends. |
| `perf_generate_program` | `<directory> <modules> <functions> <lines>` | Writes a program into the directory: `main.js` imports one exported function from each of `<modules>` modules and calls each in turn. Each module has `<functions>` private functions with `<lines>` `console.log` lines each, and each calls the next. |
| `perf_generate_call_program` | `<directory> <modules> <functions> <calls>` | Writes a program into the directory: `main.js` imports the first function of each of `<modules>` modules and calls each in turn. Each module exports `<functions>` functions with `<calls>` calls each to functions it imports from the next module, and the last module calls the first. It is for compiling only, because its calls never end. |
| `perf_measure` | `<compiler> <arguments>...` | Compiles three times under the `measure` beside the compiler and sets `perf_seconds` to the middle wall time and `perf_peak_kib` to the largest peak memory. Fails the test when `measure` is missing or a compile fails. |
| `perf_measure_stages` | `<compiler> <arguments>...` | Compiles three times with `--timings` under the `measure` beside the compiler, sets `perf_seconds` and `perf_peak_kib` as `perf_measure` does, sets `perf_platform` to the platform the compiler wrote for and sets `perf_stage_seconds_<stage>` to the middle time of each stage in `perf_stage_names`. Prints the stage times. |
| `perf_check_stages` | `<table>` | Checks each stage time against the line of the table for `perf_platform`: the platform's name, then a target in seconds for each stage in the order of `perf_stage_names`. A platform with no line misses. |
| `perf_check` | `<label> <measured> <target> <unit>` | Prints `MET` when the measurement is at most the target and `MISSED` otherwise. A missed target fails the test once every target has been checked. In CI, where `CI` is `true`, a target in `s` is multiplied by `PERF_TIME_FACTOR` (20 unless set) and one in `KiB` by `PERF_MEMORY_FACTOR` (1.5 unless set); a local run uses the target as it is unless either variable is set. |
| `perf_test_finish` | `<summary>` | Prints `PASS` with the summary when every target was met, and prints `FAIL` and exits with code 1 otherwise. |
