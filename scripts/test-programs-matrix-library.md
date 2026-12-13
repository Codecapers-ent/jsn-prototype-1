# test-programs-matrix-library.sh

A smoke test of a larger program. It runs each `.js` file in `examples/programs/matrix-library` and its subfolders with node v22, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. A file that another example imports is checked as an entry too, since node runs it as one.

The examples cover a vector and matrix library with methods for the arithmetic operators, generators over rows and entries, and Gaussian elimination.

```sh
zig build
scripts/test-programs-matrix-library.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v22 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/programs/README.md](../examples/programs/README.md) covers adding an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
