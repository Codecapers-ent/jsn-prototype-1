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
| `perf_measure` | `<compiler> <arguments>...` | Compiles three times under the `measure` beside the compiler and sets `perf_seconds` to the middle wall time and `perf_peak_kib` to the largest peak memory. Fails the test when `measure` is missing or a compile fails. |
| `perf_check` | `<label> <measured> <target> <unit>` | Prints `MET` when the measurement is at most the target and `MISSED` otherwise. A missed target fails the test once every target has been checked. |
| `perf_test_finish` | `<summary>` | Prints `PASS` with the summary when every target was met, and prints `FAIL` and exits with code 1 otherwise. |
