# test-language-classes.sh

A smoke test of classes. It runs each `.js` file in `examples/language/classes` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. A file that another example imports is checked as an entry too, since node runs it as one.

The examples cover constructors, methods, fields, getters and setters, static members, inheritance with `super`, private fields and methods and how no list of own keys shows them, static blocks, `new.target`, class expressions, mixins and classes that extend built-ins.

```sh
zig build
scripts/test-language-classes.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/language/README.md](../examples/language/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
