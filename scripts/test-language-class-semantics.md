# test-language-class-semantics.sh

A smoke test of how classes behave at the edges. It runs each `.js` file in `examples/language/class-semantics` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. A file that another example imports is checked as an entry too, since node runs it as one.

The examples cover `super.x = value` writing to `this` rather than to the parent prototype, `super` inside arrow functions and object literal methods, `class extends null`, the `TypeError` from extending a value that is not a constructor, a heritage expression that runs once per class definition, class fields that are defined rather than assigned so an inherited setter does not run, the order of own properties that fields create, and the order in which field initializers and constructor bodies run around `super()`.

```sh
zig build
scripts/test-language-class-semantics.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/language/README.md](../examples/language/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
